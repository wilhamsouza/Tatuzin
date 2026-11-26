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

export async function pendingCashFiado(tx: Prisma.TransactionClient, session: CashSession) {
  return tx.syncConflict.findMany({
    where: {companyId: session.companyId, userId: session.userId ?? '',
      entity: 'fiadoReceipt', status: 'OPEN',
      syncEvent: {payload: {path: ['cashSessionUuid'], equals: session.localUuid}}},
    select: {id: true, code: true, entityLocalId: true},
  });
}
