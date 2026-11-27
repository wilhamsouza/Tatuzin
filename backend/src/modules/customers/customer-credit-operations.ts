import type { Prisma } from '@prisma/client';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';

type Tx = Prisma.TransactionClient;

export async function findLockedAccount(tx: Tx, companyId: string, customerUuid: string) {
  await tx.$queryRaw`SELECT id FROM "CustomerCreditAccount"
    WHERE "companyId" = ${companyId} AND "customerLocalUuid" = ${customerUuid} FOR UPDATE`;
  const account = await tx.customerCreditAccount.findUnique({
    where: {companyId_customerLocalUuid: {companyId, customerLocalUuid: customerUuid}},
  });
  return account?.state === 'ACTIVE' && account.initializedAt ? account : null;
}

export async function lockAccount(tx: Tx, companyId: string, customerUuid: string) {
  const account = await findLockedAccount(tx, companyId, customerUuid);
  if (!account) {
    throw new AppError('Haver exige abertura central conferida.', 409, 'CREDIT_ACCOUNT_UNVERIFIED');
  }
  return account;
}

export async function appendCredit(tx: Tx, context: AppContext, account: Awaited<ReturnType<typeof lockAccount>>,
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
