import { isDeepStrictEqual } from 'node:util';
import { z } from 'zod';
import { prisma } from '../../database/prisma';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';
import { asRecord } from '../sync/materializers/payload-utils';
import { requireFinancialReview } from './cash-financial-review';
import { lockCashWorkspaceSession } from './cash-workspace.service';

const evidence = {
  requestId: z.string().uuid(),
  reason: z.string().trim().min(8).max(500),
  evidenceReference: z.string().trim().min(1).max(180),
};
export const legacyCashReviewSchema = z.discriminatedUnion('decision', [
  z.object({...evidence, decision: z.literal('REVIEWED')}).strict(),
  z.object({...evidence, decision: z.literal('CLOSED_WITH_PENDING_RECONCILIATION'),
    countedBalanceCents: z.number().int().min(0).max(2147483647)}).strict(),
]);

export class LegacyCashRecoveryService {
  async review(context: AppContext, uuid: string, input: z.infer<typeof legacyCashReviewSchema>) {
    requireFinancialReview(context);
    const companyId = context.company.id;
    return prisma.$transaction(async tx => {
      const found = await tx.cashSession.findUnique({where: {companyId_localUuid: {companyId, localUuid: uuid}}});
      const session = found && await lockCashWorkspaceSession(tx, found.id, companyId);
      if (!session || session.workspaceVersion === 3) {
        throw new AppError('Caixa legado não encontrado.', 404, 'LEGACY_CASH_NOT_FOUND');
      }
      const operationUuid = `legacy-cash-review:${uuid}:${input.requestId}`;
      const identities = {input, cashSessionId: session.id, reviewerUserId: context.user.id, reviewerDeviceId: context.device.id};
      const existing = await tx.financialEvent.findUnique({where: {companyId_localUuid: {companyId, localUuid: operationUuid}}});
      if (existing) {
        const audit = asRecord(existing.metadata);
        if (!Object.entries(identities).every(([key, value]) => isDeepStrictEqual(audit[key], value))) {
          throw new AppError('Conferência já registrada com outros dados.', 409, 'LEGACY_CASH_REVIEW_CONFLICT');
        }
        return {id: existing.id, audit};
      }
      if (input.decision === 'CLOSED_WITH_PENDING_RECONCILIATION' &&
          (session.status !== 'open' || session.closedAt != null || session.closingBalanceCents != null)) {
        throw new AppError('Existe fechamento anterior que precisa ser preservado.', 409, 'LEGACY_CASH_ALREADY_CLOSED');
      }
      const [origin] = await tx.$queryRaw<Array<{userId: string; deviceId: string}>>`
        SELECT e."userId", e."deviceId" FROM "SyncEvent" e
        JOIN "DeviceSession" a ON a.id=e."originSessionId" AND a."companyId"=e."companyId" AND a."userId"=e."userId"
        JOIN "CompanyDevice" d ON d.id=e."deviceId" AND d."companyId"=e."companyId" AND d."clientInstanceId"=a."clientInstanceId"
        WHERE e."companyId"=${companyId} AND e."entityServerId"=${session.id}
          AND e.entity='cashSession' AND e.operation='create' AND e.status='ACCEPTED'
          AND lower(COALESCE(e.payload->>'status',e.payload->>'state','open')) IN ('open','aberto')
          AND e."userId"=${session.userId} AND e."deviceId"=${session.deviceId}
          AND a."createdAt" <= ${session.openedAt} AND d."createdAt" <= ${session.openedAt}
        ORDER BY e."createdAt" LIMIT 1`;
      const audit = {...identities, originalUserId: origin?.userId ?? null, originalDeviceId: origin?.deviceId ?? null,
        originalStatus: session.status, originalOpenedAt: session.openedAt?.toISOString() ?? null,
        originalClosedAt: session.closedAt?.toISOString() ?? null, originalExpectedBalanceCents: session.expectedBalanceCents,
        originalClosingBalanceCents: session.closingBalanceCents};
      const record = await tx.financialEvent.create({data: {
        companyId, localUuid: operationUuid, eventType: 'legacy_cash_recovery_review',
        amountCents: 0, metadata: audit, createdAt: new Date(),
      }});
      if (input.decision === 'CLOSED_WITH_PENDING_RECONCILIATION') {
        await tx.cashSession.update({where: {id: session.id}, data: {
          status: 'closed', closedAt: record.createdAt,
          payload: {...asRecord(session.payload), legacyExceptionalClosure: {...audit, reviewEventId: record.id}},
        }});
      }
      return {id: record.id, audit};
    });
  }
}
