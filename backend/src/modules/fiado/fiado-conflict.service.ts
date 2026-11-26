import { SyncVersionService } from '../sync/sync-version.service';
import { conflictCreditDecision, issueConflictCredit, requireCreditWrite } from './fiado-conflict-credit';
import { isDeepStrictEqual } from 'node:util';
import type { CashSession, Prisma } from '@prisma/client';
import { z } from 'zod';
import { prisma } from '../../database/prisma';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';
import { hasEmployeePermission } from '../employees/employee-permissions';
import { asRecord, firstString } from '../sync/materializers/payload-utils';
import { confirmedFiadoBalance } from './confirmed-fiado-balance';

const evidenceText = z.string().trim().min(8).max(500);
const evidenceReference = z.string().trim().min(1).max(180);
export const fiadoConflictResolutionSchema = z.discriminatedUnion('decision', [
  z.object({
    requestId: z.string().uuid(), decision: z.literal('NOT_RECEIVED'),
    reason: evidenceText, evidenceReference,
  }).strict(),
  z.object({
    requestId: z.string().uuid(), decision: z.literal('REFUNDED_EXTERNALLY'),
    reason: evidenceText, evidenceReference, refundReference: evidenceReference,
    refundedAmountCents: z.number().int().positive().max(2147483647),
    refundOutsideCashSession: z.literal(true),
  }).strict(),
  conflictCreditDecision,
]);
export const fiadoConflictQuerySchema = z.object({
  status: z.enum(['OPEN', 'RESOLVED']).default('OPEN'),
  cashSessionUuid: z.string().trim().min(1).max(180).optional(),
  limit: z.coerce.number().int().min(1).max(100).default(50),
});

export function requireFinancialReview(context: AppContext) {
  if (!['OWNER', 'ADMIN'].includes(context.membership.role) ||
      !hasEmployeePermission(context.membership.permissions, 'reports.advanced') ||
      !hasEmployeePermission(context.membership.permissions, 'employees.manage')) {
    throw new AppError('Sem permissão para conciliação financeira.', 403, 'FINANCIAL_REVIEW_FORBIDDEN');
  }
}

const whereFiado = {entity: 'fiadoReceipt', code: {in: [
  'FIADO_PAYMENT_EXCEEDS_BALANCE', 'CASH_WORKSPACE_CLOSED', 'FIADO_SALE_INVALID',
]}};
const include = {
  syncEvent: true, user: {select: {id: true, name: true}},
  device: {select: {id: true, deviceLabel: true}},
} satisfies Prisma.SyncConflictInclude;
type Conflict = Prisma.SyncConflictGetPayload<{include: typeof include}>;

export async function pendingCashFiado(tx: Prisma.TransactionClient, session: CashSession) {
  return tx.syncConflict.findMany({
    where: {companyId: session.companyId, userId: session.userId ?? '',
      entity: 'fiadoReceipt', status: 'OPEN',
      syncEvent: {payload: {path: ['cashSessionUuid'], equals: session.localUuid}}},
    select: {id: true, code: true, entityLocalId: true},
  });
}

export class FiadoConflictService {
  async list(context: AppContext, input: z.infer<typeof fiadoConflictQuerySchema>) {
    requireFinancialReview(context);
    const companyId = context.company.id;
    const rows = await prisma.syncConflict.findMany({
      where: {companyId, ...whereFiado, status: input.status,
        ...(input.cashSessionUuid ? {syncEvent: {payload: {path: ['cashSessionUuid'], equals: input.cashSessionUuid}}} : {})},
      orderBy: [{createdAt: 'desc'}, {id: 'desc'}], take: input.limit, include,
    });
    return {items: await Promise.all(rows.map(row => this.details(prisma, row)))};
  }

  async resolve(context: AppContext, id: string, input: z.infer<typeof fiadoConflictResolutionSchema>) {
    requireFinancialReview(context);
    if (input.decision === 'CREDIT_AUTHORIZED') requireCreditWrite(context);
    return prisma.$transaction(async tx => {
      const companyId = context.company.id;
      const lookup = await tx.syncConflict.findFirst({where: {id, companyId, ...whereFiado}, include});
      if (!lookup) throw new AppError('Pagamento contestado não encontrado.', 404, 'FIADO_CONFLICT_NOT_FOUND');
      const payload = asRecord(lookup.syncEvent.payload);
      const sessionUuid = firstString(payload, ['cashSessionUuid']);
      // Lock in the same order as receipt materialization and final closure.
      const [cash] = await tx.$queryRaw<Array<{id: string}>>`
        SELECT s.id FROM "CashSession" s JOIN "CashWorkspaceParticipant" p ON p."sessionId" = s.id
        WHERE s."companyId" = ${companyId} AND s."localUuid" = ${sessionUuid}
          AND s."userId" = ${lookup.userId} AND s."workspaceVersion" = 3
          AND p."companyId" = s."companyId" AND p."userId" = s."userId" AND p."deviceId" = ${lookup.deviceId}
        FOR UPDATE OF s`;
      if (!cash) throw new AppError('Vínculo com o caixa requer conferência.', 409, 'FIADO_CASH_UNVERIFIED');
      await tx.$queryRaw`SELECT pg_advisory_xact_lock(hashtextextended(${companyId + ':fiado-payment:' + lookup.entityLocalId}, 0))::text`;
      await tx.$queryRaw`SELECT id FROM "SyncConflict" WHERE "companyId" = ${companyId} AND id = ${id} FOR UPDATE`;
      const row = await tx.syncConflict.findUniqueOrThrow({where: {id}, include});
      const audit = {version: 1, ...input, actorUserId: context.user.id,
        actorSessionId: context.originSessionId ?? null,
        actorDeviceId: context.device.id, cashSessionId: cash.id};
      if (row.status !== 'OPEN') {
        if (row.status !== 'RESOLVED' || !isDeepStrictEqual(row.resolution, {
          ...audit, actorSessionId: asRecord(row.resolution).actorSessionId ?? null,
        })) {
          throw new AppError('O pagamento já tem outra decisão registrada.', 409, 'FIADO_CONFLICT_ALREADY_REVIEWED');
        }
        return this.details(tx, row);
      }
      if (input.decision === 'REFUNDED_EXTERNALLY' && input.refundedAmountCents !== payload.amountCents) {
        throw new AppError('O comprovante deve corresponder ao valor integral recebido.', 422, 'FIADO_REFUND_AMOUNT_MISMATCH');
      }
      if (!row.entityLocalId || row.entityLocalId !== payload.paymentUuid ||
          !Number.isSafeInteger(payload.amountCents) || Number(payload.amountCents) <= 0) {
        throw new AppError('Lançamento de origem sem identidade ou valor comprovável.', 409, 'FIADO_CONFLICT_UNVERIFIED');
      }
      const alreadyPosted = await tx.fiadoPayment.findUnique({
        where: {companyId_localUuid: {companyId, localUuid: row.entityLocalId ?? ''}},
      });
      if (alreadyPosted) throw new AppError('Pagamento já materializado exige estorno próprio.', 409, 'FIADO_ALREADY_POSTED');
      if (input.decision === 'CREDIT_AUTHORIZED') {
        const details = await this.details(tx, row);
        const sale = details.sale && await tx.sale.findFirst({where: {companyId, id: details.sale.id, status: 'active'},
          include: {fiadoNotes: true}});
        const note = sale?.fiadoNotes[0];
        const movementUuid = firstString(payload, ['cashMovementUuid']);
        const method = firstString(payload, ['paymentMethod']);
        if (row.code !== 'FIADO_PAYMENT_EXCEEDS_BALANCE' || !note || !movementUuid || !method ||
            !['dinheiro','pix','cartao'].includes(method) || input.receivedAmountCents !== payload.amountCents ||
            payload.creditGeneratedCents !== 0) {
          throw new AppError('Haver exige valor integral, nota ativa e movimento comprovado.', 409, 'CREDIT_FIADO_UNVERIFIED');
        }
        await tx.$queryRaw`SELECT id FROM "Sale" WHERE "companyId" = ${companyId} AND id = ${note.saleId} FOR UPDATE`;
        const active = await tx.sale.findFirst({where: {companyId, id: note.saleId, status: 'active'}});
        if (!active) throw new AppError('Venda mudou. Confirme a destinação do valor.', 409, 'FIADO_SALE_INVALID');
        await issueConflictCredit(tx, context, cash.id, id, note.saleId, note.customerUuid, movementUuid, method, input);
      }
      const reviewed = await tx.syncConflict.update({where: {id}, include,
        data: {status: 'RESOLVED', resolution: audit, resolvedAt: new Date(), resolvedByUserId: context.user.id}});
      const serverVersion = await new SyncVersionService().nextCompanyVersion(tx, companyId);
      await tx.syncEvent.create({data: {
        companyId, deviceId: context.device.id, userId: context.user.id, originSessionId: context.originSessionId,
        eventId: reviewed.id, entityLocalId: reviewed.entityLocalId, entityServerId: reviewed.id,
        feature: 'pdv', entity: 'fiadoConflictReview', operation: 'append',
        occurredAt: reviewed.resolvedAt!, materializedAt: reviewed.resolvedAt!, status: 'ACCEPTED', serverVersion,
        payload: {sourceDeviceId: reviewed.deviceId, sourceUserId: reviewed.userId},
      }});
      return this.details(tx, reviewed);
    });
  }

  private async details(tx: Prisma.TransactionClient, row: Conflict) {
    const companyId = row.companyId;
    const payload = asRecord(row.syncEvent.payload);
    const saleUuid = firstString(payload, ['saleUuid']) ?? '';
    const sessionUuid = firstString(payload, ['cashSessionUuid']) ?? '';
    const [sale, cash] = await Promise.all([
      tx.sale.findFirst({where: {companyId, OR: [{localUuid: saleUuid}, {fiadoNotes: {some: {companyId, saleUuid}}}]},
        include: {customer: {select: {id: true, companyId: true, name: true}}, fiadoNotes: true}}),
      tx.cashSession.findFirst({where: {companyId, localUuid: sessionUuid, userId: row.userId},
        select: {id: true, localUuid: true, status: true}}),
    ]);
    const confirmedOpenCents = sale?.status === 'active'
      ? await confirmedFiadoBalance(tx, companyId, sale.id, sale.totalAmountCents) : null;
    const decision = asRecord(row.resolution).decision;
    return {
      id: row.id, code: row.code, status: row.status, employee: row.user, device: row.device, cash,
      customer: sale?.customer?.companyId === companyId ? {id: sale.customer.id, name: sale.customer.name} : null,
      sale: sale ? {id: sale.id, uuid: saleUuid, noteUuid: sale.fiadoNotes[0]?.localUuid ?? null,
        originalCents: sale.totalAmountCents, confirmedOpenCents} : null,
      localReceipt: {eventId: row.syncEvent.eventId, occurredAt: row.syncEvent.occurredAt,
        amountCents: payload.amountCents, appliedCents: payload.appliedCents, paymentMethod: payload.paymentMethod},
      funds: decision === 'NOT_RECEIVED' ? 'NOT_RECEIVED'
        : decision === 'REFUNDED_EXTERNALLY' ? 'RECEIVED_AND_REFUNDED_EXTERNALLY'
          : decision === 'CREDIT_AUTHORIZED' ? 'RECEIVED_AS_AUTHORIZED_CREDIT' : 'UNVERIFIED',
      resolution: row.resolution, resolvedAt: row.resolvedAt, resolvedByUserId: row.resolvedByUserId,
    };
  }
}
