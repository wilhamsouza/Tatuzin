import { z } from 'zod';
import type { CashSession } from '@prisma/client';
import type { SyncMaterializerInput, SyncMaterializerResult } from './materializer.types';
import { requireSyncPermission } from './sync-authorization';

const amount = z.number().int().min(-2147483647).max(-1);
const origin = z.discriminatedUnion('kind', [
  z.object({version: z.literal(1), kind: z.literal('purchase'), purchaseUuid: z.string().min(1).max(160),
    paymentUuid: z.string().min(1).max(160)}),
  z.object({version: z.literal(1), kind: z.literal('cost'), costUuid: z.string().min(1).max(160)}),
]);
const payloadSchema = z.object({
  uuid: z.string().min(1).max(160), amountCents: amount, paymentMethod: z.enum(['dinheiro', 'pix', 'cartao']),
  expenseOrigin: origin,
});

export async function materializeExpensePayment(input: SyncMaterializerInput, cash: CashSession | null): Promise<SyncMaterializerResult> {
  const denied = requireSyncPermission(input, 'reports.advanced', 'Sem permissão para registrar despesas.');
  if (denied) return denied;
  const cashDenied = requireSyncPermission(input, 'cash.withdraw', 'Sem permissão para movimentar o caixa.');
  if (cashDenied) return cashDenied;
  const {context, tx, event} = input;
  const companyId = context.company.id;
  const parsed = payloadSchema.safeParse(input.payload);
  if (!cash || cash.workspaceVersion !== 3 || cash.status !== 'open' || !parsed.success ||
      event.operation !== 'create' || parsed.data.uuid !== event.entityLocalId) {
    return {outcome: 'rejected', code: 'EXPENSE_PAYMENT_INVALID', message: 'Despesa exige origem e caixa V3 comprovados.'};
  }
  const data = parsed.data;
  const value = -data.amountCents;
  const occurredAt = new Date(event.occurredAt);
  const method = data.paymentMethod === 'dinheiro' ? 'cash' : data.paymentMethod === 'cartao' ? 'card' : 'pix';
  const existingCash = await tx.cashEvent.findUnique({where: {companyId_localUuid: {companyId, localUuid: data.uuid}}});
  if (existingCash) return {outcome: 'conflict', code: 'EXPENSE_MOVEMENT_IDENTITY_CONFLICT',
    message: 'Identidade de movimento já utilizada.'};
  let referenceType: string;
  let referenceId: string;
  if (data.expenseOrigin.kind === 'purchase') {
    const {purchaseUuid, paymentUuid} = data.expenseOrigin;
    await tx.$queryRaw`SELECT id FROM "Purchase" WHERE "companyId"=${companyId} AND "localUuid"=${purchaseUuid} FOR UPDATE`;
    const purchase = await tx.purchase.findUnique({where: {companyId_localUuid: {companyId, localUuid: purchaseUuid}}});
    if (!purchase) return {outcome: 'deferred', code: 'EXPENSE_PURCHASE_PENDING', message: 'Compra aguarda sincronização.'};
    const prior = await tx.purchasePayment.findUnique({where: {purchaseId_localUuid: {purchaseId: purchase.id, localUuid: paymentUuid}}});
    if (purchase.canceledAt || ['canceled','cancelada'].includes(purchase.status) || (prior
      ? (prior.amountCents !== value || ![method, data.paymentMethod].includes(prior.paymentMethod))
      : purchase.pendingAmountCents < value || purchase.paidAmountCents + purchase.pendingAmountCents !== purchase.finalAmountCents)) {
      return {outcome: 'conflict', code: 'EXPENSE_PURCHASE_BALANCE_CONFLICT', message: 'Saldo ou pagamento da compra exige conferência.'};
    }
    referenceType = 'purchasePayment';
    if (prior) {
      referenceId = prior.id;
      const linked = await tx.cashEvent.findFirst({where: {companyId, referenceType, referenceId}});
      if (linked) return {outcome: 'conflict', code: 'EXPENSE_PAYMENT_ALREADY_LINKED', message: 'Pagamento já tem movimento de caixa.'};
    } else {
      const pending = purchase.pendingAmountCents - value;
      const payment = await tx.purchasePayment.create({data: {purchaseId: purchase.id, localUuid: paymentUuid,
        amountCents: value, paymentMethod: data.paymentMethod, paidAt: occurredAt}});
      referenceId = payment.id;
      await tx.purchase.update({where: {id: purchase.id}, data: {
        pendingAmountCents: pending, paidAmountCents: {increment: value},
        status: pending === 0 ? 'paga' : purchase.dueDate && purchase.dueDate <= occurredAt ? 'vencida' : 'parcialmente_paga',
      }});
    }
  } else {
    const {costUuid} = data.expenseOrigin;
    await tx.$queryRaw`SELECT id FROM "Cost" WHERE "companyId"=${companyId} AND "localUuid"=${costUuid} FOR UPDATE`;
    const cost = await tx.cost.findUnique({where: {companyId_localUuid: {companyId, localUuid: costUuid}}});
    if (!cost) return {outcome: 'deferred', code: 'EXPENSE_COST_PENDING', message: 'Custo aguarda sincronização.'};
    if (cost.status !== 'pending' || cost.amountCents !== value) {
      return {outcome: 'conflict', code: 'EXPENSE_COST_BALANCE_CONFLICT', message: 'Situação ou valor do custo exige conferência.'};
    }
    referenceType = 'custo';
    referenceId = cost.id;
    await tx.cost.update({where: {id: cost.id}, data: {status: 'paid', paidAt: occurredAt, paymentMethod: method}});
  }
  const movement = await tx.cashEvent.create({data: {companyId, cashSessionId: cash.id, localUuid: data.uuid,
    eventType: 'sangria', amountCents: data.amountCents, paymentMethod: data.paymentMethod,
    referenceType, referenceId, createdAt: occurredAt}});
  return {outcome: 'accepted', entityServerId: movement.id, materializedAt: movement.updatedAt};
}
