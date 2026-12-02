import { appendCredit, lockAccount } from '../customers/customer-credit-operations';
import { assessRefund, findRefundRequest, lockRefundSessions, preservePendingRefund, recordPhysicalRefund, refundSchema } from '../cash/financial-refund';
import type { CashSession, Prisma } from '@prisma/client';
import { z } from 'zod';
import { prisma } from '../../database/prisma';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';
import { invalidateCashWorkspaceClosure } from '../cash/cash-workspace.service';
import { hasEmployeePermission } from '../employees/employee-permissions';

export const conflictCreditDecision = z.object({
  requestId: z.string().uuid(), decision: z.literal('CREDIT_AUTHORIZED'),
  reason: z.string().trim().min(8).max(500),
  evidenceReference: z.string().trim().min(1).max(180),
  consentReference: z.string().trim().min(1).max(180),
  receivedAmountCents: z.number().int().positive().max(2147483647),
  fundsConfirmedInSourceCash: z.literal(true),
}).strict();

const issueKind = 'FIADO_CONFLICT_CREDIT';
const reversalKind = 'FIADO_CONFLICT_CREDIT_REVERSAL';
type Tx = Prisma.TransactionClient;

export function requireCreditWrite(context: AppContext) {
  if (!hasEmployeePermission(context.membership.permissions, 'customers.write')) {
    throw new AppError('Sem permissão para operar haver.', 403, 'CREDIT_WRITE_FORBIDDEN');
  }
}

async function recordCreditCash(tx: Tx, context: AppContext, session: CashSession, localUuid: string,
    type: string, cents: number, method: string, saleId: string | null, audit: Prisma.InputJsonObject) {
  const createdAt = new Date();
  const financial = await tx.financialEvent.create({data: {
    companyId: session.companyId, saleId, localUuid, eventType: type, amountCents: cents,
    paymentType: method, metadata: audit, createdAt,
  }});
  const notes = cents > 0 ? 'Recebimento destinado a haver com autorização registrada.' : 'Estorno de haver de recebimento contestado.';
  const movement = await tx.cashEvent.create({data: {
    companyId: session.companyId, cashSessionId: session.id, eventType: type, localUuid,
    amountCents: cents, paymentMethod: method, referenceType: 'financialEvent', referenceId: financial.id, notes, createdAt,
  }});
  await tx.cashPaymentLink.create({data: {companyId: session.companyId,
    financialEventId: financial.id, cashEventId: movement.id, actorUserId: context.user.id}});
  await invalidateCashWorkspaceClosure(tx, session);
  return financial;
}

export async function issueConflictCredit(tx: Tx, context: AppContext, sessionId: string, conflictId: string,
    saleId: string, customerUuid: string, cashMovementUuid: string, method: string,
    input: z.infer<typeof conflictCreditDecision>) {
  requireCreditWrite(context);
  const companyId = context.company.id;
  const session = await tx.cashSession.findFirst({where: {id: sessionId, companyId, workspaceVersion: 3, status: 'open'}});
  if (!session) {
    throw new AppError('Haver com caixa encerrado exige conferência.', 409, 'CREDIT_SOURCE_CASH_CLOSED');
  }
  const account = await lockAccount(tx, companyId, customerUuid);
  const operationId = `fiado-conflict-credit:${conflictId}`;
  const alreadyPosted = await tx.cashEvent.findUnique({where: {companyId_localUuid: {companyId, localUuid: cashMovementUuid}}});
  if (alreadyPosted) throw new AppError('Movimento de caixa já registrado.', 409, 'CREDIT_CASH_MOVEMENT_CONFLICT');
  const entry = await appendCredit(tx, context, account, operationId, issueKind, input.receivedAmountCents, input.reason);
  await recordCreditCash(tx, context, session, cashMovementUuid, 'fiado_conflict_credit',
    entry.deltaCents, method, saleId, {originalConflictId: conflictId, creditEntryId: entry.id});
  return entry.id;
}

export const conflictCreditReversalSchema = refundSchema;

export async function reverseConflictCredit(context: AppContext, conflictId: string,
    input: z.infer<typeof conflictCreditReversalSchema>) {
  requireCreditWrite(context);
  const companyId = context.company.id;
  return prisma.$transaction(async tx => {
    const source = await tx.syncConflict.findFirst({where: {id: conflictId, companyId, entity: 'fiadoReceipt', status: 'RESOLVED'},
      include: {syncEvent: true}});
    const original = await tx.customerCreditEntry.findUnique({
      where: {companyId_operationId: {companyId, operationId: `fiado-conflict-credit:${conflictId}`}},
      include: {account: true},
    });
    if (!source || original?.kind !== issueKind) throw new AppError('Haver de origem não encontrado.', 404, 'CREDIT_ENTRY_NOT_FOUND');
    const data = source.resolution as {cashSessionId: string};
    const {origin, destination} = await lockRefundSessions(tx, context, data.cashSessionId, input);
    const account = await lockAccount(tx, companyId, original.account.customerLocalUuid);
    const operationId = `fiado-conflict-credit-reversal:${conflictId}`;
    const existing = await tx.financialEvent.findUnique({where: {companyId_localUuid: {companyId, localUuid: operationId}}});
    const audit = {...input, actorUserId: context.user.id, actorDeviceId: context.device.id, originalCreditEntryId: original.id,
      originalConflictId: conflictId};
    if (existing) {
      const previous = existing.metadata as Record<string, unknown>;
      if (!Object.entries(audit).every(([key, value]) => previous[key] === value)) {
        throw new AppError('Haver já estornado com outra decisão.', 409, 'CREDIT_REVERSAL_CONFLICT');
      }
      return {id: existing.id, deltaCents: existing.amountCents};
    }
    const usage = await tx.customerCreditEntry.count({where: {companyId, accountId: account.id,
      accountRevision: {gt: original.accountRevision}, deltaCents: {lt: 0}}});
    if (usage || account.balanceCents < original.deltaCents) {
      throw new AppError('Haver com consumo posterior requer conferência de origem.', 409, 'CREDIT_POSSIBLY_CONSUMED');
    }
    if (input.refundedAmountCents != null && input.refundedAmountCents !== original.deltaCents) {
      throw new AppError('O comprovante diverge do valor do haver.', 422, 'CREDIT_REFUND_AMOUNT_MISMATCH');
    }
    const payload = source.syncEvent.payload as {paymentMethod: string};
    const request = await findRefundRequest(tx, context, operationId, input);
    const refund = assessRefund(context, input, payload.paymentMethod, origin, destination);
    if (!refund.method) return preservePendingRefund(tx, context, null, data.cashSessionId, request, refund.pendingReason);
    const entry = await appendCredit(tx, context, account, operationId, reversalKind, -original.deltaCents, input.reason);
    const financial = await tx.financialEvent.create({data: {
      companyId, localUuid: operationId, eventType: 'fiado_conflict_credit_reversal',
      amountCents: entry.deltaCents, paymentType: refund.method, createdAt: new Date(),
      metadata: {...audit, originCashSessionId: data.cashSessionId, refundCashSessionId: refund.cash?.id ?? null,
        pendingRequestEventId: request.previous?.id ?? null},
    }});
    await recordPhysicalRefund(tx, context, refund.cash, financial, 'fiado_conflict_credit_reversal',
      'Estorno de haver de recebimento contestado.');
    return {id: financial.id, deltaCents: entry.deltaCents};
  });
}
