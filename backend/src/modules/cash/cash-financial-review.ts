import type { CashSession, Prisma } from '@prisma/client';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';
import { hasEmployeePermission } from '../employees/employee-permissions';

export function requireFinancialReview(context: AppContext) {
  if (!['OWNER', 'ADMIN'].includes(context.membership.role) ||
      !hasEmployeePermission(context.membership.permissions, 'reports.advanced') ||
      !hasEmployeePermission(context.membership.permissions, 'employees.manage')) {
    throw new AppError('Sem permissão para conciliação financeira.', 403, 'FINANCIAL_REVIEW_FORBIDDEN');
  }
}

export async function pendingCashReconciliation(tx: Prisma.TransactionClient, session: CashSession) {
  const [receipts, refunds] = await Promise.all([
    tx.syncConflict.findMany({
      where: {companyId: session.companyId, userId: session.userId ?? '',
        entity: 'fiadoReceipt', status: 'OPEN',
        syncEvent: {payload: {path: ['cashSessionUuid'], equals: session.localUuid}}},
      select: {id: true, code: true, entityLocalId: true},
    }),
    tx.$queryRaw<Array<{id: string; code: string; entityLocalId: string}>>`
      SELECT request.id, 'REFUND_RECONCILIATION_REQUIRED' AS code, request."localUuid" AS "entityLocalId"
      FROM "FinancialEvent" request
      WHERE request."companyId" = ${session.companyId} AND request."eventType" = 'financial_refund_pending'
        AND request.metadata->>'originCashSessionId' = ${session.id}
        AND NOT EXISTS (
          SELECT 1 FROM "FinancialEvent" completed
          WHERE completed."companyId" = request."companyId"
            AND completed.metadata->>'pendingRequestEventId' = request.id
        )
      ORDER BY request."createdAt", request.id`,
  ]);
  return [...receipts, ...refunds];
}
