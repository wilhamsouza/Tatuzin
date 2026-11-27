import type { CashSession, Prisma } from '@prisma/client';
import { z } from 'zod';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';
import { hasEmployeePermission } from '../employees/employee-permissions';
import { asRecord } from '../sync/materializers/payload-utils';
import { invalidateCashWorkspaceClosure, lockCashWorkspaceSession } from './cash-workspace.service';

export const refundSchema = z.object({
  requestId: z.string().uuid(),
  reason: z.string().trim().min(8).max(500),
  refundReference: z.string().trim().min(1).max(180).optional(),
  refundConfirmed: z.boolean(),
  refundedAmountCents: z.number().int().positive().max(2147483647).optional(),
  refundMethod: z.enum(['dinheiro', 'pix', 'cartao']).optional(),
  refundCashSessionUuid: z.string().uuid().optional(),
}).strict().superRefine((input, ctx) => {
  if (input.refundConfirmed && !input.refundReference) {
    ctx.addIssue({code: 'custom', path: ['refundReference'], message: 'Comprovante obrigatório.'});
  }
  if (input.refundCashSessionUuid && input.refundMethod !== 'dinheiro') {
    ctx.addIssue({code: 'custom', path: ['refundCashSessionUuid'], message: 'Informe o caixa somente para devolução em dinheiro.'});
  }
});
export type RefundInput = z.infer<typeof refundSchema>;
type Tx = Prisma.TransactionClient;

export async function lockRefundSessions(tx: Tx, context: AppContext, originId: string | null, input: RefundInput) {
  const companyId = context.company.id;
  const requested = input.refundCashSessionUuid
    ? await tx.cashSession.findUnique({where: {companyId_localUuid: {companyId, localUuid: input.refundCashSessionUuid}}})
    : null;
  const sessions = new Map<string, CashSession>();
  const ids = [...new Set([originId, requested?.id].filter((id): id is string => id != null))].sort();
  for (const id of ids) {
    const session = await lockCashWorkspaceSession(tx, id, companyId);
    if (session) sessions.set(id, session);
  }
  const origin = originId ? sessions.get(originId) : undefined;
  const destination = input.refundCashSessionUuid ? sessions.get(requested?.id ?? '') : origin;
  return {origin, destination};
}

export function assessRefund(context: AppContext, input: RefundInput, originalMethod: string | null,
    origin: CashSession | undefined, destination: CashSession | undefined) {
  if (!input.refundConfirmed) return {pendingReason: 'REFUND_CONFIRMATION_REQUIRED'} as const;
  // Old clients supplied proof and used the original method in the open source cash.
  const method = input.refundMethod ?? (origin?.status === 'open' ? originalMethod : null);
  if (method === 'pix' || method === 'cartao') return {method, cash: undefined} as const;
  if (method !== 'dinheiro') return {pendingReason: 'REFUND_METHOD_REQUIRED'} as const;
  if (!hasEmployeePermission(context.membership.permissions, 'cash.withdraw')) {
    throw new AppError('Sem permissão para registrar saída de caixa.', 403, 'REFUND_CASH_FORBIDDEN');
  }
  if (!destination || destination.status !== 'open' || destination.workspaceVersion !== 3 ||
      ((input.refundMethod === 'dinheiro' || origin?.status !== 'open') && !input.refundCashSessionUuid)) {
    return {pendingReason: 'REFUND_OPEN_CASH_REQUIRED'} as const;
  }
  return {method, cash: destination} as const;
}

export async function findRefundRequest(tx: Tx, context: AppContext, operationUuid: string, input: RefundInput) {
  const companyId = context.company.id;
  const localUuid = `${operationUuid}:request`;
  const previous = await tx.financialEvent.findUnique({where: {companyId_localUuid: {companyId, localUuid}}});
  const identity = {requestId: input.requestId, reason: input.reason};
  if (previous && (asRecord(previous.metadata).requestId !== identity.requestId ||
      asRecord(previous.metadata).reason !== identity.reason)) {
    throw new AppError('A solicitação já possui outra identidade ou justificativa.', 409, 'REFUND_REQUEST_CONFLICT');
  }
  return {previous, localUuid, identity};
}

export async function preservePendingRefund(tx: Tx, context: AppContext, saleId: string | null,
    originCashSessionId: string | null, request: Awaited<ReturnType<typeof findRefundRequest>>, pendingReason: string) {
  const record = request.previous ?? await tx.financialEvent.create({data: {
    companyId: context.company.id, saleId, localUuid: request.localUuid, eventType: 'financial_refund_pending',
    amountCents: 0, createdAt: new Date(), metadata: {...request.identity,
      originCashSessionId, pendingReason, actorUserId: context.user.id, actorDeviceId: context.device.id,
      actorSessionId: context.originSessionId ?? null},
  }});
  return {id: record.id, status: 'PENDING', pendingReason};
}

export async function recordPhysicalRefund(tx: Tx, context: AppContext, cash: CashSession | undefined,
    event: {id: string; localUuid: string; amountCents: number; createdAt: Date}, eventType: string, notes: string) {
  if (!cash) return;
  const movement = await tx.cashEvent.create({data: {
    companyId: cash.companyId, cashSessionId: cash.id, localUuid: event.localUuid,
    eventType, amountCents: event.amountCents, paymentMethod: 'dinheiro',
    referenceType: 'financialEvent', referenceId: event.id, notes, createdAt: event.createdAt,
  }});
  await tx.cashPaymentLink.create({data: {companyId: cash.companyId, financialEventId: event.id,
    cashEventId: movement.id, actorUserId: context.user.id}});
  await invalidateCashWorkspaceClosure(tx, cash);
}
