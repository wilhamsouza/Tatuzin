import { appendCredit, findLockedAccount } from '../customers/customer-credit-operations';
import { isDeepStrictEqual } from 'node:util';
import { z } from 'zod';
import { prisma } from '../../database/prisma';
import type { Prisma } from '@prisma/client';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';
import { hasEmployeePermission } from '../employees/employee-permissions';
import { requireFinancialReview } from '../cash/cash-financial-review';
import { assessRefund, findRefundRequest, lockRefundSessions, preservePendingRefund, recordPhysicalRefund, refundSchema } from '../cash/financial-refund';
import { confirmedFiadoSnapshot } from '../fiado/confirmed-fiado-balance';
import { setInventoryContext } from '../inventory/inventory-context';
import { SyncVersionService } from '../sync/sync-version.service';

export const managedSaleCancellationSchema = z.object({
  disposition: z.discriminatedUnion('kind', [
    z.object({kind: z.literal('NO_STOCK_RETURN'), evidenceReference: z.string().trim().min(1).max(180)}).strict(),
    z.object({kind: z.literal('RETURNED'), evidenceReference: z.string().trim().min(1).max(180),
      items: z.array(z.object({deductionId: z.string().uuid(),
        quantityMil: z.number().int().positive().max(2147483647)}).strict()).min(1).max(100)}).strict(),
  ]),
  refund: refundSchema,
}).strict();

type Input = z.infer<typeof managedSaleCancellationSchema>;
type Tx = Prisma.TransactionClient;

export class ManagedSaleCancellationService {
  async preview(context: AppContext, identity: string) {
    requireFinancialReview(context);
    if (!hasEmployeePermission(context.membership.permissions, 'sales.cancel')) {
      throw new AppError('Sem permissão para cancelar a venda.', 403, 'SALE_CANCELLATION_FORBIDDEN');
    }
    const companyId = context.company.id;
    const sale = await prisma.sale.findFirst({where: {companyId,
      OR: [{id: identity}, {localUuid: identity}, {fiadoNotes: {some: {companyId, saleUuid: identity}}}]},
      include: {fiadoNotes: true}});
    if (!sale) throw new AppError('Venda não encontrada.', 404, 'SALE_NOT_FOUND');
    const note = sale.fiadoNotes[0];
    const operation = note ? `fiado-cancel:${sale.id}` : `sale-cancel:${sale.id}`;
    const [pending, deductions, destinations, refundableAmountCents] = await Promise.all([
      prisma.financialEvent.findUnique({where: {companyId_localUuid: {companyId, localUuid: `${operation}:request`}},
        select: {metadata: true}}),
      prisma.stockDeduction.findMany({where: {companyId, saleId: sale.id, productId: {not: null}},
        select: {id: true, quantityMil: true, product: {select: {name: true}}, productVariant: {select: {sku: true}}}}),
      prisma.cashSession.findMany({where: {companyId, status: 'open', workspaceVersion: 3},
        select: {id: true, localUuid: true, user: {select: {name: true}}}}),
      this.refundableAmount(prisma, companyId, sale, note?.originalCents, sale.cashSessionId ?? undefined),
    ]);
    return {saleStatus: sale.status, refundAmountCents: refundableAmountCents,
      items: deductions, destinations, request: pending?.metadata ?? null};
  }

  async cancel(context: AppContext, saleUuid: string, input: Input) {
    requireFinancialReview(context);
    if (!hasEmployeePermission(context.membership.permissions, 'sales.cancel') ||
        (input.disposition.kind === 'RETURNED' && !hasEmployeePermission(context.membership.permissions, 'stock.adjust'))) {
      throw new AppError('Sem permissão para cancelar a venda ou devolver ao estoque.', 403, 'SALE_CANCELLATION_FORBIDDEN');
    }
    return prisma.$transaction(async tx => {
      const companyId = context.company.id;
      const candidate = await tx.sale.findFirst({where: {companyId,
        OR: [{id: saleUuid}, {localUuid: saleUuid}, {fiadoNotes: {some: {companyId, saleUuid}}}]}});
      if (!candidate) throw new AppError('Venda não encontrada.', 404, 'SALE_NOT_FOUND');
      const {origin, destination} = await lockRefundSessions(tx, context, candidate.cashSessionId, input.refund);
      await tx.$queryRaw`SELECT id FROM "Sale" WHERE "companyId" = ${companyId} AND id = ${candidate.id} FOR UPDATE`;
      const sale = await tx.sale.findFirstOrThrow({where: {companyId, id: candidate.id}, include: {fiadoNotes: true}});
      const note = sale.fiadoNotes[0];
      const localUuid = note ? `fiado-cancel:${sale.id}` : `sale-cancel:${sale.id}`;
      const actor = {actorUserId: context.user.id, actorDeviceId: context.device.id};
      const prior = await tx.financialEvent.findUnique({where: {companyId_localUuid: {companyId, localUuid}}});
      if (prior) {
        const audit = prior.metadata as {input?: Input; actorUserId?: string};
        if (!isDeepStrictEqual(audit.input, input) || audit.actorUserId !== context.user.id) {
          throw new AppError('A venda já possui outro cancelamento.', 409, 'SALE_CANCELLATION_CONFLICT');
        }
        return {id: prior.id, saleUuid, status: 'canceled'};
      }
      if (sale.status !== 'active' || sale.cashSessionId !== candidate.cashSessionId) {
        throw new AppError('A venda mudou e precisa de revisão.', 409, 'SALE_CANCELLATION_REVIEW_REQUIRED');
      }
      const request = await findRefundRequest(tx, context, localUuid, input.refund);
      const pending = (reason: string) => preservePendingRefund(tx, context, sale.id, sale.cashSessionId, request, reason);
      const credit = await this.creditReversal(tx, context, sale, input.refund.reason);
      if (!credit) return pending('SALE_CREDIT_CANCELLATION_REVIEW_REQUIRED');
      const previousSaleActions = await tx.financialEvent.count({where: {companyId, saleId: sale.id,
        eventType: {in: ['sale_return_admin', 'sale_canceled_admin', 'sale_refund']}}});
      if (previousSaleActions) return pending('SALE_PREVIOUS_COMPENSATION_REVIEW_REQUIRED');
      const amount = await this.refundableAmount(tx, companyId, sale, note?.originalCents, origin?.id);
      if (amount === null) return pending('SALE_PAYMENTS_REVIEW_REQUIRED');
      const refund = amount > 0 ? assessRefund(context, input.refund, sale.paymentMethod, origin, destination) : null;
      if (refund && !refund.method) return pending(refund.pendingReason);
      if (amount > 0 && input.refund.refundedAmountCents !== amount) {
        throw new AppError('Informe no comprovante o valor integral devolvido.', 422, 'SALE_REFUND_AMOUNT_MISMATCH');
      }
      const items = await this.confirmedStockReturns(tx, companyId, sale.id, input.disposition);
      for (const item of items) {
        await setInventoryContext(tx, {...actor, actorName: context.user.name, type: 'SALE_RETURN',
          origin: 'managed_sale_cancellation', referenceId: sale.id,
          operationId: `${localUuid}:${item.deductionId}`, reason: input.refund.reason, notes: input.disposition.evidenceReference});
        const changed = item.productVariantId
          ? await tx.productVariant.updateMany({where: {id: item.productVariantId, product: {companyId}},
              data: {stockMil: {increment: item.quantityMil}}})
          : await tx.product.updateMany({where: {id: item.productId!, companyId},
              data: {stockMil: {increment: item.quantityMil}}});
        if (changed.count !== 1) throw new AppError('Produto do lançamento não encontrado.', 409, 'SALE_RETURN_STOCK_UNVERIFIED');
      }
      await credit.apply();
      const now = new Date();
      const metadata = {...actor, actorSessionId: context.originSessionId ?? null, input,
        originCashSessionId: sale.cashSessionId, pendingRequestEventId: request.previous?.id ?? null};
      if (refund?.method) {
        const payment = await tx.financialEvent.create({data: {
          companyId, saleId: sale.id, localUuid: `${localUuid}:refund`, eventType: 'sale_refund',
          amountCents: -amount, paymentType: refund.method, createdAt: now,
          metadata: {...metadata, cashSessionId: refund.cash?.id ?? null},
        }});
        await recordPhysicalRefund(tx, context, refund.cash, payment, 'sale_refund', 'Devolução em dinheiro vinculada ao cancelamento.');
      }
      const cancellation = await tx.financialEvent.create({data: {
        companyId, saleId: sale.id, fiadoId: note?.localUuid, localUuid,
        eventType: note ? 'fiado_sale_cancellation' : 'sale_cancellation',
        amountCents: -sale.totalAmountCents, paymentType: sale.paymentType, createdAt: now, metadata,
      }});
      await tx.sale.update({where: {id: sale.id}, data: {status: 'canceled', canceledAt: now}});
      await tx.syncEvent.create({data: {
        companyId, deviceId: context.device.id, userId: context.user.id, eventId: cancellation.id,
        originSessionId: context.originSessionId, entityLocalId: note?.saleUuid ?? sale.localUuid, entityServerId: sale.id,
        feature: 'pdv', entity: note ? 'fiadoSaleCancellation' : 'sale', operation: 'append',
        occurredAt: now, materializedAt: now, payload: {}, status: 'ACCEPTED',
        serverVersion: await new SyncVersionService().nextCompanyVersion(tx, companyId),
      }});
      return {id: cancellation.id, saleUuid, status: 'canceled'};
    });
  }

  private async refundableAmount(tx: Tx, companyId: string, sale: {id: string; paymentType: string; totalAmountCents: number; creditUsedCents: number; creditGeneratedCents: number},
      originalFiadoCents: number | undefined, originId: string | undefined) {
    if (sale.paymentType === 'fiado') {
      if (originalFiadoCents !== sale.totalAmountCents) return null;
      const balance = await confirmedFiadoSnapshot(tx, companyId, sale.id, originalFiadoCents);
      return balance.confirmedOpenCents === originalFiadoCents ? 0 : null;
    }
    const payments = await tx.financialEvent.findMany({where: {companyId, saleId: sale.id, eventType: 'sale_payment'},
      include: {cashPaymentLink: {include: {cashEvent: true}}}});
    const verified = payments.every(p => {
      const cash = p.cashPaymentLink?.cashEvent;
      return p.amountCents > 0 && cash?.companyId === companyId && cash.cashSessionId === originId &&
        cash.eventType === 'venda' && cash.amountCents === p.amountCents && cash.paymentMethod === p.paymentType;
    });
    const total = payments.reduce((sum, payment) => sum + payment.amountCents, 0);
    const expected = sale.totalAmountCents - sale.creditUsedCents + sale.creditGeneratedCents;
    return verified && total === expected ? total : null;
  }

  private async creditReversal(tx: Tx, context: AppContext, sale: {
    localUuid: string; customerId: string | null; creditUsedCents: number; creditGeneratedCents: number;
  }, reason: string) {
    if (!sale.creditUsedCents && !sale.creditGeneratedCents) return {apply: async () => {}};
    const companyId = context.company.id;
    const customer = await tx.customer.findFirst({where: {companyId, id: sale.customerId ?? ''}});
    const account = customer && await findLockedAccount(tx, companyId, customer.localUuid);
    if (!account) return null;
    const identity = `sale-credit:${sale.localUuid}`;
    const entries = await tx.customerCreditEntry.findMany({where: {
      companyId, accountId: account.id, operationId: {in: [`${identity}:consume`, `${identity}:generate`]},
    }});
    const used = entries.find(entry => entry.operationId === `${identity}:consume` && entry.kind === 'SALE_CONSUMPTION');
    const generated = entries.find(entry => entry.operationId === `${identity}:generate` && entry.kind === 'SALE_CHANGE_CREDIT');
    if ((used?.deltaCents ?? 0) !== -sale.creditUsedCents || (generated?.deltaCents ?? 0) !== sale.creditGeneratedCents ||
        account.balanceCents < sale.creditGeneratedCents ||
        account.balanceCents - sale.creditGeneratedCents + sale.creditUsedCents > 2147483647) return null;
    if (generated && await tx.customerCreditEntry.count({where: {
      companyId, accountId: account.id, accountRevision: {gt: generated.accountRevision}, deltaCents: {lt: 0},
    }})) return null;
    return {apply: async () => {
      let current = account;
      if (generated) {
        const entry = await appendCredit(tx, context, account, `${identity}:reverse-generated`, 'SALE_CHANGE_REVERSAL',
          -generated.deltaCents, reason);
        current = {...account, revision: entry.accountRevision, balanceCents: entry.balanceAfterCents};
      }
      if (used) {
        await appendCredit(tx, context, current, `${identity}:restore-used`, 'SALE_CONSUMPTION_REVERSAL',
          -used.deltaCents, reason);
      }
    }};
  }

  private async confirmedStockReturns(tx: Tx, companyId: string, saleId: string, disposition: Input['disposition']) {
    if (disposition.kind === 'NO_STOCK_RETURN') return [];
    const ids = disposition.items.map(item => item.deductionId);
    const original = await tx.stockDeduction.findMany({where: {companyId, saleId, id: {in: ids}}});
    if (original.length !== ids.length) {
      throw new AppError('Uma baixa não foi comprovada para esta venda.', 409, 'SALE_RETURN_STOCK_UNVERIFIED');
    }
    return disposition.items.map(item => {
      const match = original.find(row => row.id === item.deductionId)!;
      if (item.quantityMil > match.quantityMil || !match.productId) {
        throw new AppError('A quantidade excede a baixa comprovada.', 409, 'SALE_RETURN_STOCK_UNVERIFIED');
      }
      return {...item, productId: match.productId, productVariantId: match.productVariantId};
    }).sort((left, right) => left.productId.localeCompare(right.productId) ||
      (left.productVariantId ?? '').localeCompare(right.productVariantId ?? ''));
  }
}
