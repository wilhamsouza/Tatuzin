import { assessRefund, findRefundRequest, lockRefundSessions, preservePendingRefund, recordPhysicalRefund, refundSchema } from '../cash/financial-refund';
import { isDeepStrictEqual } from 'node:util';
import { z } from 'zod';
import { prisma } from '../../database/prisma';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';
import { invalidateCashWorkspaceClosure, lockCashWorkspaceSession } from '../cash/cash-workspace.service';
import { SyncVersionService } from '../sync/sync-version.service';
import { confirmedFiadoBalance, confirmedFiadoSnapshot } from './confirmed-fiado-balance';
import { requireFinancialReview } from '../cash/cash-financial-review';

export const fiadoReversalSchema = refundSchema;
export const fiadoCancellationSchema = z.object({
  requestId: z.string().uuid(), reason: z.string().trim().min(8).max(500),
}).strict();

export class FiadoReversalService {
  async cancelUnpaidSale(context: AppContext, saleUuid: string, input: z.infer<typeof fiadoCancellationSchema>) {
    requireFinancialReview(context);
    const companyId = context.company.id;
    return prisma.$transaction(async tx => {
      const note = await tx.fiadoNote.findUnique({where: {companyId_saleUuid: {companyId, saleUuid}},
        include: {sale: true}});
      if (!note) throw new AppError('Nota de fiado não encontrada.', 404, 'FIADO_NOTE_NOT_FOUND');
      const session = note.sale.cashSessionId
        ? await lockCashWorkspaceSession(tx, note.sale.cashSessionId, companyId) : null;
      await tx.$queryRaw`SELECT id FROM "Sale" WHERE "companyId" = ${companyId} AND id = ${note.saleId} FOR UPDATE`;
      const localUuid = `fiado-cancel:${note.saleId}`;
      const audit = {...input, actorUserId: context.user.id, actorDeviceId: context.device.id,
        cashSessionId: session?.id ?? null};
      const existing = await tx.financialEvent.findUnique({where: {companyId_localUuid: {companyId, localUuid}}});
      if (existing) {
        if (!isDeepStrictEqual(existing.metadata, audit)) {
          throw new AppError('A venda já tem outro cancelamento registrado.', 409, 'FIADO_CANCELLATION_REPLAY_MISMATCH');
        }
        return {id: existing.id, saleUuid, status: 'canceled'};
      }
      const sale = await tx.sale.findFirstOrThrow({where: {id: note.saleId, companyId},
        include: {_count: {select: {items: true}}}});
      if (sale.status !== 'active' || sale.paymentType !== 'fiado' || sale.totalAmountCents !== note.originalCents ||
          (sale.cashSessionId && (session?.status !== 'open' || session.workspaceVersion !== 3))) {
        throw new AppError('Venda ou caixa de origem exige conferência.', 409, 'FIADO_CANCELLATION_REVIEW_REQUIRED');
      }
      const verified = await confirmedFiadoSnapshot(tx, companyId, sale.id, note.originalCents);
      if (verified.confirmedLedgerRevision !== 0 || verified.confirmedOpenCents !== note.originalCents ||
          await tx.financialEvent.count({where: {companyId, saleId: sale.id}}) ||
          sale._count.items !== 0 || await tx.syncEvent.count({where: {companyId, entity: 'stockDeduction',
            status: 'ACCEPTED', payload: {path: ['saleUuid'], equals: saleUuid}}})) {
        throw new AppError('Venda com pagamentos, outros efeitos ou itens exige conciliação específica.',
          409, 'FIADO_CANCELLATION_REVIEW_REQUIRED');
      }
      const now = new Date();
      const event = await tx.financialEvent.create({data: {companyId, saleId: sale.id, fiadoId: note.localUuid,
        eventType: 'fiado_sale_cancellation', localUuid, amountCents: -note.originalCents,
        paymentType: 'fiado', metadata: audit, createdAt: now}});
      await tx.sale.update({where: {id: sale.id}, data: {status: 'canceled', canceledAt: now}});
      if (session) await invalidateCashWorkspaceClosure(tx, session);
      const serverVersion = await new SyncVersionService().nextCompanyVersion(tx, companyId);
      await tx.syncEvent.create({data: {companyId, deviceId: context.device.id, userId: context.user.id,
        originSessionId: context.originSessionId, eventId: event.id, entityLocalId: saleUuid, entityServerId: sale.id,
        feature: 'pdv', entity: 'fiadoSaleCancellation', operation: 'append', occurredAt: now, materializedAt: now,
        payload: {}, status: 'ACCEPTED', serverVersion}});
      return {id: event.id, saleUuid, status: 'canceled'};
    });
  }

  async reverse(context: AppContext, paymentUuid: string, input: z.infer<typeof fiadoReversalSchema>) {
    requireFinancialReview(context);
    const companyId = context.company.id;
    return prisma.$transaction(async tx => {
      const payment = await tx.fiadoPayment.findUnique({where: {companyId_localUuid: {companyId, localUuid: paymentUuid}}});
      const financial = await tx.financialEvent.findUnique({
        where: {companyId_localUuid: {companyId, localUuid: paymentUuid}},
        include: {cashPaymentLink: {include: {cashEvent: true}}},
      });
      const movement = financial?.cashPaymentLink?.cashEvent;
      if (!payment || !financial || !movement?.cashSessionId) {
        throw new AppError('Recebimento vinculado não encontrado.', 404, 'FIADO_POSTED_PAYMENT_NOT_FOUND');
      }
      const {origin, destination} = await lockRefundSessions(tx, context, movement.cashSessionId, input);
      await tx.$queryRaw`SELECT id FROM "Sale" WHERE "companyId" = ${companyId} AND id = ${payment.saleId} FOR UPDATE`;
      const localUuid = `fiado-reversal:${payment.id}`;
      const where = {companyId_localUuid: {companyId, localUuid}};
      const request = await findRefundRequest(tx, context, localUuid, input);
      const audit = {...input, actorUserId: context.user.id, actorDeviceId: context.device.id,
        cashSessionId: movement.cashSessionId, originalPaymentUuid: paymentUuid,
        originalFinancialEventId: financial.id, originalCashEventId: movement.id};
      const existing = await tx.financialEvent.findUnique({where});
      if (existing) {
        const prior = existing.metadata as Record<string, unknown>;
        if (!Object.entries(audit).every(([key, value]) => prior[key] === value)) {
          throw new AppError('O recebimento já tem um estorno registrado.', 409, 'FIADO_REVERSAL_CONFLICT');
        }
        return {id: existing.id, paymentUuid, amountCents: existing.amountCents};
      }
      const sale = await tx.sale.findFirst({where: {id: payment.saleId, companyId, status: 'active', paymentType: 'fiado'},
        include: {fiadoNotes: true}});
      if (!sale?.fiadoNotes[0] || financial.saleId !== sale.id || financial.eventType !== 'fiado_payment' ||
          financial.amountCents !== payment.amountCents || movement.amountCents !== payment.amountCents ||
          movement.eventType !== 'recebimento_fiado' || movement.paymentMethod !== payment.paymentMethod ||
          await confirmedFiadoBalance(tx, companyId, sale.id, sale.totalAmountCents) === null) {
        throw new AppError('Estorno exige um recebimento integralmente vinculado.', 409, 'FIADO_REVERSAL_REVIEW_REQUIRED');
      }
      if (input.refundedAmountCents != null && input.refundedAmountCents !== payment.amountCents) {
        throw new AppError('O comprovante diverge do valor do recebimento.', 422, 'FIADO_REFUND_AMOUNT_MISMATCH');
      }
      const refund = assessRefund(context, input, payment.paymentMethod, origin, destination);
      if (!refund.method) {
        return preservePendingRefund(tx, context, sale.id, movement.cashSessionId, request, refund.pendingReason);
      }
      const metadata = {...audit, originalPaymentMethod: payment.paymentMethod,
        refundMethod: refund.method, refundCashSessionId: refund.cash?.id ?? null,
        pendingRequestEventId: request.previous?.id ?? null};
      const now = new Date();
      const reversal = await tx.financialEvent.create({data: {companyId, saleId: sale.id,
        localUuid, eventType: 'fiado_payment_reversal', amountCents: -payment.amountCents, paymentType: refund.method,
        metadata, createdAt: now}});
      await recordPhysicalRefund(tx, context, refund.cash, reversal,
        'estorno_recebimento_fiado', 'Estorno integral de recebimento de fiado.');
      const serverVersion = await new SyncVersionService().nextCompanyVersion(tx, companyId);
      await tx.syncEvent.create({data: {companyId, deviceId: context.device.id, userId: context.user.id,
        originSessionId: context.originSessionId, eventId: reversal.id, entityLocalId: localUuid, entityServerId: reversal.id,
        feature: 'pdv', entity: 'fiadoReceiptReversal', operation: 'append', occurredAt: now, materializedAt: now,
        payload: {}, status: 'ACCEPTED', serverVersion}});
      return {id: reversal.id, paymentUuid, amountCents: reversal.amountCents};
    });
  }
}
