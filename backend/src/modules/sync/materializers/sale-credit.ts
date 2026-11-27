import { z } from 'zod';
import type { Prisma } from '@prisma/client';
import { invalidateCashWorkspaceClosure, lockCashWorkspaceSession } from '../../cash/cash-workspace.service';
import { appendCredit, findLockedAccount } from '../../customers/customer-credit-operations';
import type { SyncMaterializerInput, SyncMaterializerResult } from './materializer.types';

const protocol = z.object({
  version: z.literal(1),
  generationAuthorized: z.boolean(),
  paymentUuid: z.string().trim().min(1).max(160).optional(),
}).strict();

export async function prepareSaleCredit(input: SyncMaterializerInput, sale: {
  customerId: string | null; saleType: string; status: string; totalCents: number;
  creditUsed: number; creditGenerated: number; cash: {id: string} | null; paymentMethod: string;
}): Promise<{result?: SyncMaterializerResult; apply?: (saleId: string, saleUuid: string) => Promise<void>}> {
  if (sale.creditUsed === 0 && sale.creditGenerated === 0) return {};
  const data = protocol.safeParse(input.payload.creditLedger);
  if (!data.success) return {result: {outcome: 'conflict', code: 'SALE_CREDIT_EVIDENCE_REQUIRED',
    message: 'Venda com haver exige o contrato de conciliação da origem.'}};
  const immediate = sale.totalCents - sale.creditUsed + sale.creditGenerated;
  const paymentUuid = data.data.paymentUuid;
  if (!sale.customerId || sale.status !== 'active' || sale.saleType !== 'vista' ||
      sale.creditUsed > sale.totalCents || input.payload.creditUsedCents !== sale.creditUsed ||
      input.payload.creditGeneratedCents !== sale.creditGenerated ||
      input.payload.immediateReceivedCents !== immediate || immediate > 2147483647 ||
      (sale.creditGenerated > 0 && (!data.data.generationAuthorized || sale.paymentMethod !== 'dinheiro')) ||
      (immediate > 0 && (!sale.cash || !paymentUuid || !['dinheiro','pix','cartao'].includes(sale.paymentMethod))) ||
      (immediate === 0 && paymentUuid !== undefined)) {
    return {result: {outcome: 'conflict', code: 'SALE_CREDIT_EVIDENCE_REQUIRED',
      message: 'Haver, pagamento imediato ou autorização divergem do checkout.'}};
  }
  const {context, tx, event} = input;
  const companyId = context.company.id;
  const createdAt = new Date(event.occurredAt);
  const cash = immediate > 0 && sale.cash ? await lockCashWorkspaceSession(tx, sale.cash.id, companyId) : null;
  const participant = cash && await tx.cashWorkspaceParticipant.findUnique({where: {
    sessionId_deviceId: {sessionId: cash.id, deviceId: input.sourceDeviceId ?? context.device.id},
  }});
  if (immediate > 0 && (!cash || cash.status !== 'open' || cash.workspaceVersion !== 3 ||
      cash.userId !== context.user.id || !cash.openedAt || createdAt < cash.openedAt ||
      participant?.companyId !== companyId || participant.userId !== context.user.id)) {
    return {result: {outcome: 'conflict', code: 'SALE_CREDIT_CASH_REQUIRED', message: 'Confira o caixa do pagamento imediato.'}};
  }
  const customer = await tx.customer.findFirst({where: {id: sale.customerId, companyId, isActive: true, deletedAt: null}});
  const account = customer && await findLockedAccount(tx, companyId, customer.localUuid);
  if (!account || account.balanceCents < sale.creditUsed ||
      account.balanceCents - sale.creditUsed + sale.creditGenerated > 2147483647) {
    return {result: {outcome: 'conflict', code: 'SALE_CREDIT_BALANCE_UNAVAILABLE',
      message: 'Saldo central de haver insuficiente ou sem abertura comprovada.'}};
  }
  if (paymentUuid) {
    const identity = {companyId_localUuid: {companyId, localUuid: paymentUuid}};
    if (await tx.financialEvent.findUnique({where: identity}) || await tx.cashEvent.findUnique({where: identity})) {
      return {result: {outcome: 'conflict', code: 'SALE_CREDIT_PAYMENT_IDENTITY_CONFLICT',
        message: 'Identidade do recebimento já utilizada.'}};
    }
  }
  return {apply: async (saleId, saleUuid) => {
    const operationId = `sale-credit:${saleUuid}`;
    let current = account;
    if (sale.creditUsed > 0) {
      const entry = await appendCredit(tx, context, current, `${operationId}:consume`, 'SALE_CONSUMPTION',
        -sale.creditUsed, 'Utilização de haver no checkout.');
      current = {...account, balanceCents: entry.balanceAfterCents, revision: entry.accountRevision};
    }
    if (sale.creditGenerated > 0) {
      await appendCredit(tx, context, current, `${operationId}:generate`, 'SALE_CHANGE_CREDIT',
        sale.creditGenerated, 'Troco mantido como haver com autorização no checkout.');
    }
    if (!cash || !paymentUuid) return;
    const metadata = {source: 'sale_credit_checkout', creditLedgerVersion: 1, actorUserId: context.user.id,
      actorDeviceId: input.sourceDeviceId ?? context.device.id, cashSessionId: cash.id, eventId: event.eventId} satisfies Prisma.InputJsonObject;
    const payment = await tx.financialEvent.create({data: {
      companyId, saleId, localUuid: paymentUuid, eventType: 'sale_payment', amountCents: immediate,
      paymentType: sale.paymentMethod, metadata, createdAt,
    }});
    const movement = await tx.cashEvent.create({data: {
      companyId, cashSessionId: cash.id, localUuid: paymentUuid, eventType: 'venda', amountCents: immediate,
      paymentMethod: sale.paymentMethod, referenceType: 'financialEvent', referenceId: payment.id, createdAt,
    }});
    await tx.cashPaymentLink.create({data: {companyId, financialEventId: payment.id, cashEventId: movement.id,
      actorUserId: context.user.id}});
    await invalidateCashWorkspaceClosure(tx, cash);
  }};
}
