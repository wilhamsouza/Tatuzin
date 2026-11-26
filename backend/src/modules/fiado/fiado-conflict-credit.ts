import type { CashSession, Prisma } from '@prisma/client';
import { z } from 'zod';
import { prisma } from '../../database/prisma';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';
import { invalidateCashWorkspaceClosure, lockCashWorkspaceSession } from '../cash/cash-workspace.service';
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

async function lockAccount(tx: Tx, companyId: string, customerUuid: string) {
  await tx.$queryRaw`SELECT id FROM "CustomerCreditAccount"
    WHERE "companyId" = ${companyId} AND "customerLocalUuid" = ${customerUuid} FOR UPDATE`;
  const account = await tx.customerCreditAccount.findUnique({
    where: {companyId_customerLocalUuid: {companyId, customerLocalUuid: customerUuid}},
  });
  if (!account || account.state !== 'ACTIVE' || !account.initializedAt) {
    throw new AppError('Haver exige abertura central conferida.', 409, 'CREDIT_ACCOUNT_UNVERIFIED');
  }
  return account;
}

async function appendCredit(tx: Tx, context: AppContext, account: Awaited<ReturnType<typeof lockAccount>>,
    operationId: string, kind: string, cents: number, reason: string) {
  const balance = account.balanceCents + cents;
  if (balance < 0 || balance > 2147483647) {
    throw new AppError('Saldo de haver exige conferência.', 409, 'CREDIT_BALANCE_CONFLICT');
  }
  const entry = await tx.customerCreditEntry.create({data: {
    companyId: account.companyId, accountId: account.id, operationId, kind, deltaCents: cents,
    balanceBeforeCents: account.balanceCents, balanceAfterCents: balance, accountRevision: account.revision + 1,
    actorUserId: context.user.id, deviceId: context.device.id, reason,
  }});
  await tx.customerCreditAccount.update({where: {id: account.id}, data: {balanceCents: balance, revision: entry.accountRevision}});
  return entry;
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

export const conflictCreditReversalSchema = z.object({
  requestId: z.string().uuid(), reason: z.string().trim().min(8).max(500),
  refundReference: z.string().trim().min(1).max(180), refundConfirmed: z.literal(true),
}).strict();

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
    const session = await lockCashWorkspaceSession(tx, data.cashSessionId, companyId);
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
    if (!session || session.status !== 'open') {
      throw new AppError('Caixa de origem encerrado. O destino do estorno exige conferência.', 409, 'CREDIT_SOURCE_CASH_CLOSED');
    }
    const usage = await tx.customerCreditEntry.count({where: {companyId, accountId: account.id,
      accountRevision: {gt: original.accountRevision}, deltaCents: {lt: 0}}});
    if (usage || account.balanceCents < original.deltaCents) {
      throw new AppError('Haver com consumo posterior requer conferência de origem.', 409, 'CREDIT_POSSIBLY_CONSUMED');
    }
    const payload = source.syncEvent.payload as {paymentMethod: string};
    const entry = await appendCredit(tx, context, account, operationId, reversalKind, -original.deltaCents, input.reason);
    const financial = await recordCreditCash(tx, context, session, operationId, 'fiado_conflict_credit_reversal',
      entry.deltaCents, payload.paymentMethod, null, audit);
    return {id: financial.id, deltaCents: entry.deltaCents};
  });
}
