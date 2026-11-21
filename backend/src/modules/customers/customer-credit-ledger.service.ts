import { randomUUID } from 'node:crypto';
import { Prisma } from '@prisma/client';
import { prisma } from '../../database/prisma';
import { AppError } from '../../shared/http/app-error';
import type { AppContext } from '../app/app-context.types';
import { hasEmployeePermission } from '../employees/employee-permissions';

type AccountRow = { id: string; state: string; balanceCents: number; revision: number };
type OpeningRow = { customerLocalUuid: string; kind: string; deltaCents: number; actorUserId: string; deviceId: string; reason: string | null; accountId: string };
export type CreditOpeningInput = { customerLocalUuid: string; operationId: string; openingBalanceCents: number; reason: string };

/** Internal primitive. It is deliberately not exposed by HTTP or called by sync:
 * historic balances must be reviewed before any account is initialized. */
export class CustomerCreditLedgerService {
  async initialize(context: AppContext, input: CreditOpeningInput): Promise<AccountRow> {
    if (!['OWNER', 'ADMIN'].includes(context.membership.role) ||
        !hasEmployeePermission(context.membership.permissions, 'customers.write') ||
        context.device.status !== 'ACTIVE') {
      throw new AppError('Sem permissao para inicializar haver.', 403, 'CREDIT_OPEN_FORBIDDEN');
    }
    const customerUuid = input.customerLocalUuid.trim();
    const operationId = input.operationId.trim();
    const reason = input.reason.trim();
    if (!customerUuid || !operationId || operationId.length > 160 || reason.length < 8 || reason.length > 500 ||
        !Number.isSafeInteger(input.openingBalanceCents) || input.openingBalanceCents < 0 || input.openingBalanceCents > 2147483647) {
      throw new AppError('Dados de abertura de haver invalidos.', 422, 'CREDIT_OPEN_INVALID');
    }
    try {
      return await prisma.$transaction(async (tx) => {
        const customer = await tx.customer.findUnique({
          where: { companyId_localUuid: { companyId: context.company.id, localUuid: customerUuid } },
          select: { id: true, isActive: true, deletedAt: true },
        });
        if (!customer || !customer.isActive || customer.deletedAt != null) {
          throw new AppError('Cliente nao encontrado nesta empresa.', 404, 'CREDIT_CUSTOMER_NOT_FOUND');
        }
        const accountId = randomUUID();
        await tx.$executeRaw`INSERT INTO "CustomerCreditAccount" ("id","companyId","customerLocalUuid","updatedAt") VALUES (${accountId},${context.company.id},${customerUuid},CURRENT_TIMESTAMP) ON CONFLICT ("companyId","customerLocalUuid") DO NOTHING`;
        const rows = await tx.$queryRaw<AccountRow[]>`SELECT "id","state","balanceCents","revision" FROM "CustomerCreditAccount" WHERE "companyId"=${context.company.id} AND "customerLocalUuid"=${customerUuid} FOR UPDATE`;
        const account = rows[0];
        if (!account) throw new AppError('Conta de haver indisponivel.', 409, 'CREDIT_ACCOUNT_CONFLICT');
        const openings = await tx.$queryRaw<OpeningRow[]>`SELECT a."customerLocalUuid",e."kind",e."deltaCents",e."actorUserId",e."deviceId",e."reason",e."accountId" FROM "CustomerCreditEntry" e JOIN "CustomerCreditAccount" a ON a."id"=e."accountId" AND a."companyId"=e."companyId" WHERE e."companyId"=${context.company.id} AND e."operationId"=${operationId}`;
        const prior = openings[0];
        if (prior) {
          if (prior.accountId !== account.id || prior.kind !== 'OPENING' || prior.deltaCents !== input.openingBalanceCents ||
              prior.actorUserId !== context.user.id || prior.deviceId !== context.device.id || prior.reason !== reason) {
            throw new AppError('Identidade de abertura reutilizada com dados diferentes.', 409, 'CREDIT_OPERATION_CONFLICT');
          }
          return account;
        }
        if (account.state !== 'UNINITIALIZED' || account.revision !== 0) {
          throw new AppError('Haver ja possui abertura registrada.', 409, 'CREDIT_ALREADY_INITIALIZED');
        }
        await tx.$executeRaw`INSERT INTO "CustomerCreditEntry" ("id","companyId","accountId","operationId","kind","deltaCents","balanceBeforeCents","balanceAfterCents","accountRevision","actorUserId","deviceId","reason") VALUES (${randomUUID()},${context.company.id},${account.id},${operationId},${'OPENING'},${input.openingBalanceCents},${0},${input.openingBalanceCents},${1},${context.user.id},${context.device.id},${reason})`;
        await tx.$executeRaw`UPDATE "CustomerCreditAccount" SET "state"='ACTIVE',"balanceCents"=${input.openingBalanceCents},"revision"=1,"initializedAt"=CURRENT_TIMESTAMP,"updatedAt"=CURRENT_TIMESTAMP WHERE "companyId"=${context.company.id} AND "id"=${account.id}`;
        return { id: account.id, state: 'ACTIVE', balanceCents: input.openingBalanceCents, revision: 1 };
      });
    } catch (error) {
      if (error instanceof Prisma.PrismaClientKnownRequestError &&
          (error.code === 'P2002' || (error.code === 'P2010' && error.meta?.code === '23505'))) {
        throw new AppError('Conflito ao registrar abertura de haver.', 409, 'CREDIT_OPERATION_CONFLICT');
      }
      throw error;
    }
  }
}
