import { isDeepStrictEqual } from 'node:util';
import { z } from 'zod';
import { prisma } from '../../database/prisma';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';
import { hasEmployeePermission } from '../employees/employee-permissions';
import { appendCredit, lockAccount } from '../customers/customer-credit-operations';
import { confirmedFiadoSnapshot } from '../fiado/confirmed-fiado-balance';
import { SyncVersionService } from '../sync/sync-version.service';
import { invalidateCashWorkspaceClosure, lockCashWorkspaceSession } from './cash-workspace.service';

export const financialAdjustmentSchema = z.object({
  requestId: z.string().uuid(),
  kind: z.enum(['cash', 'debt', 'credit']),
  targetUuid: z.string().trim().min(1).max(160),
  deltaCents: z.number().int().min(-2147483647).max(2147483647).refine(value => value !== 0),
  reason: z.string().trim().min(8).max(500),
  evidenceReference: z.string().trim().min(1).max(180),
}).strict();

type Adjustment = z.infer<typeof financialAdjustmentSchema>;

export class FinancialAdjustmentsService {
  async append(context: AppContext, input: Adjustment) {
    const key = `financial.${input.kind}.adjust` as const;
    if (!hasEmployeePermission(context.membership.permissions, key)) {
      throw new AppError('Ajuste exige autorização financeira específica.', 403, 'FINANCIAL_ADJUSTMENT_FORBIDDEN');
    }
    const companyId = context.company.id;
    const localUuid = `financial-adjustment:${input.requestId}`;
    const audit = {...input, actorUserId: context.user.id, actorDeviceId: context.device.id};
    return prisma.$transaction(async tx => {
      await tx.$queryRaw`SELECT pg_advisory_xact_lock(hashtextextended(${companyId + ':' + localUuid}, 0))::text`;
      const prior = await tx.financialEvent.findUnique({where: {companyId_localUuid: {companyId, localUuid}}});
      if (prior) {
        if (!isDeepStrictEqual(prior.metadata, audit)) {
          throw new AppError('Identidade de ajuste reutilizada.', 409, 'FINANCIAL_ADJUSTMENT_CONFLICT');
        }
        return {id: prior.id, kind: input.kind, deltaCents: prior.amountCents};
      }

      let saleId: string | undefined;
      let noteUuid: string | undefined;
      if (input.kind === 'cash') {
        const found = await tx.cashSession.findUnique({where: {companyId_localUuid: {companyId, localUuid: input.targetUuid}}});
        const cash = found && await lockCashWorkspaceSession(tx, found.id, companyId);
        if (!cash || cash.status !== 'open' || cash.workspaceVersion !== 3) {
          throw new AppError('Ajuste físico exige um caixa V3 aberto da empresa.', 409, 'CASH_ADJUSTMENT_OPEN_SESSION_REQUIRED');
        }
        await tx.cashEvent.create({data: {
          companyId, localUuid, cashSessionId: cash.id, eventType: 'audited_cash_adjustment',
          amountCents: input.deltaCents, paymentMethod: 'dinheiro', referenceType: 'cashSession',
          referenceId: cash.id, createdAt: new Date(), notes: input.reason,
        }});
        await invalidateCashWorkspaceClosure(tx, cash);
      } else if (input.kind === 'credit') {
        const account = await lockAccount(tx, companyId, input.targetUuid);
        await appendCredit(tx, context, account, localUuid, 'ADMIN_CREDIT_ADJUSTMENT', input.deltaCents, input.reason);
      } else {
        const note = await tx.fiadoNote.findUnique({where: {companyId_localUuid: {companyId, localUuid: input.targetUuid}}});
        if (!note) throw new AppError('Nota não encontrada.', 404, 'FIADO_NOTE_NOT_FOUND');
        await tx.$queryRaw`SELECT id FROM "Sale" WHERE id = ${note.saleId} AND "companyId" = ${companyId} FOR UPDATE`;
        const active = await tx.sale.findFirst({where: {companyId, id: note.saleId, status: 'active', paymentType: 'fiado'}});
        const balance = (await confirmedFiadoSnapshot(tx, companyId, note.saleId, note.originalCents)).confirmedOpenCents;
        if (!active || balance === null || balance + input.deltaCents < 0 || balance + input.deltaCents > note.originalCents) {
          throw new AppError('Ajuste incompatível com a dívida comprovada.', 409, 'FIADO_DEBT_ADJUSTMENT_CONFLICT');
        }
        saleId = note.saleId;
        noteUuid = note.localUuid;
      }

      const event = await tx.financialEvent.create({data: {
        companyId, localUuid, saleId, fiadoId: noteUuid, eventType: `audited_${input.kind}_adjustment`,
        amountCents: input.deltaCents, metadata: audit, createdAt: new Date(),
      }});
      if (input.kind === 'debt') {
        await tx.syncEvent.create({data: {
          companyId, deviceId: context.device.id, userId: context.user.id, eventId: event.id,
          originSessionId: context.originSessionId, entityLocalId: event.localUuid, entityServerId: event.id,
          feature: 'pdv', entity: 'fiadoDebtAdjustment', operation: 'append', occurredAt: event.createdAt,
          materializedAt: event.createdAt, payload: {}, status: 'ACCEPTED',
          serverVersion: await new SyncVersionService().nextCompanyVersion(tx, companyId),
        }});
      }
      return {id: event.id, kind: input.kind, deltaCents: event.amountCents};
    });
  }
}
