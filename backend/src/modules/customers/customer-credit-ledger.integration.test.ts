import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, test } from 'node:test';
import { prisma } from '../../database/prisma';
import type { AppContext } from '../app/app-context.types';
import { CustomerCreditLedgerService } from './customer-credit-ledger.service';

const target = new URL(process.env.DATABASE_URL ?? 'postgresql://invalid/invalid');
if (target.hostname !== '127.0.0.1' || target.port !== '55442' || target.pathname !== '/tatuzin_cash_test') {
  throw new Error('Credit ledger tests require the disposable PostgreSQL on 127.0.0.1:55442/tatuzin_cash_test');
}
const marker = randomUUID();
const companyIds: string[] = [];
const customerUuids: string[] = [];
const users: string[] = [];
let owner: AppContext;
const service = new CustomerCreditLedgerService();

before(async () => {
  for (let i = 0; i < 2; i++) {
    const company = await prisma.company.create({data:{name:'Credit test',legalName:'Credit test',slug:`credit-${marker}-${i}`}});
    companyIds.push(company.id);
    const localUuid = randomUUID();
    await prisma.customer.create({data:{companyId:company.id,localUuid,name:'Test customer'}});
    customerUuids.push(localUuid);
  }
  const user = await prisma.user.create({data:{email:`credit-${marker}@test.invalid`,name:'Owner',passwordHash:'test-only'}});
  users.push(user.id);
  const membership = await prisma.membership.create({data:{companyId:companyIds[0],userId:user.id,role:'OWNER'}});
  const device = await prisma.companyDevice.create({data:{companyId:companyIds[0],userId:user.id,clientInstanceId:`credit-${marker}`,status:'ACTIVE',deviceLabel:'Test'}});
  owner = {company:{id:companyIds[0]},user:{id:user.id,name:user.name},membership:{id:membership.id,role:'OWNER',permissions:['customers.write']},device:{id:device.id,status:'ACTIVE'}} as AppContext;
});
after(async () => {
  await prisma.company.deleteMany({where:{id:{in:companyIds}}});
  await prisma.user.deleteMany({where:{id:{in:users}}});
  await prisma.$disconnect();
});

test('explicit opening is audited and an identical replay is idempotent', async () => {
  const input={customerLocalUuid:customerUuids[0],operationId:randomUUID(),openingBalanceCents:250,reason:'Saldo inicial conferido'};
  const [first, replay]=await Promise.all([service.initialize(owner,input),service.initialize(owner,input)]);
  assert.equal(first.id,replay.id);
  assert.equal(first.balanceCents,250);
  assert.equal(replay.revision,1);
  const rows=await prisma.$queryRaw<Array<{count:bigint}>>`SELECT count(*) FROM "CustomerCreditEntry" WHERE "companyId"=${owner.company.id} AND "accountId"=${first.id}`;
  assert.equal(rows[0].count,1n);
  await assert.rejects(service.initialize(owner,{...input,openingBalanceCents:251}),{code:'CREDIT_OPERATION_CONFLICT'});
  await assert.rejects(service.initialize(owner,{...input,operationId:randomUUID()}),{code:'CREDIT_ALREADY_INITIALIZED'});
});

test('opening requires role, permission, active device and company-scoped customer', async () => {
  const input={customerLocalUuid:customerUuids[0],operationId:randomUUID(),openingBalanceCents:0,reason:'Saldo conferido'};
  await assert.rejects(service.initialize({...owner,membership:{...owner.membership,role:'OPERATOR'}},input),{code:'CREDIT_OPEN_FORBIDDEN'});
  await assert.rejects(service.initialize({...owner,membership:{...owner.membership,permissions:[]}},input),{code:'CREDIT_OPEN_FORBIDDEN'});
  await assert.rejects(service.initialize({...owner,device:{...owner.device,status:'REVOKED'}},input),{code:'CREDIT_OPEN_FORBIDDEN'});
  await assert.rejects(service.initialize(owner,{...input,customerLocalUuid:customerUuids[1]}),{code:'CREDIT_CUSTOMER_NOT_FOUND'});
});

test('database rejects negative or inconsistent balance entries', async () => {
  const customer = await prisma.customer.create({data:{companyId:owner.company.id,localUuid:randomUUID(),name:'Integrity test'}});
  const opened = await service.initialize(owner,{customerLocalUuid:customer.localUuid,operationId:randomUUID(),openingBalanceCents:100,reason:'Saldo conferido'});
  await assert.rejects(prisma.$executeRaw`INSERT INTO "CustomerCreditEntry" ("id","companyId","accountId","operationId","kind","deltaCents","balanceBeforeCents","balanceAfterCents","accountRevision","actorUserId","deviceId") VALUES (${randomUUID()},${owner.company.id},${opened.id},${randomUUID()},${'TEST'},${-101},${100},${-1},${2},${owner.user.id},${owner.device.id})`);
  await assert.rejects(prisma.$executeRaw`INSERT INTO "CustomerCreditEntry" ("id","companyId","accountId","operationId","kind","deltaCents","balanceBeforeCents","balanceAfterCents","accountRevision","actorUserId","deviceId") VALUES (${randomUUID()},${owner.company.id},${opened.id},${randomUUID()},${'TEST'},${-50},${100},${99},${2},${owner.user.id},${owner.device.id})`);
});

test('competing openings yield one balance and preserve one audit entry', async () => {
  const customer = await prisma.customer.create({data:{companyId:owner.company.id,localUuid:randomUUID(),name:'Concurrent opening'}});
  const base={customerLocalUuid:customer.localUuid,reason:'Saldo verificado por conferencia'};
  const results=await Promise.allSettled([
    service.initialize(owner,{...base,operationId:randomUUID(),openingBalanceCents:100}),
    service.initialize(owner,{...base,operationId:randomUUID(),openingBalanceCents:200}),
  ]);
  assert.equal(results.filter(result=>result.status==='fulfilled').length,1);
  assert.equal(results.filter(result=>result.status==='rejected').length,1);
  const rows=await prisma.$queryRaw<Array<{balanceCents:number; count:bigint}>>`SELECT a."balanceCents", count(e."id") FROM "CustomerCreditAccount" a JOIN "CustomerCreditEntry" e ON e."accountId"=a."id" AND e."companyId"=a."companyId" WHERE a."companyId"=${owner.company.id} AND a."customerLocalUuid"=${customer.localUuid} GROUP BY a."balanceCents"`;
  assert.equal(rows[0].count,1n);
  assert.ok([100,200].includes(rows[0].balanceCents));
});

test('reusing an operation for another customer rolls back the new account', async () => {
  const customers=await Promise.all([0,1].map(i=>prisma.customer.create({data:{companyId:owner.company.id,localUuid:randomUUID(),name:`Rollback ${i}`}})));
  const operationId=randomUUID();
  const common={operationId,openingBalanceCents:50,reason:'Saldo inicial revisado'};
  await service.initialize(owner,{...common,customerLocalUuid:customers[0].localUuid});
  await assert.rejects(service.initialize(owner,{...common,customerLocalUuid:customers[1].localUuid}),{code:'CREDIT_OPERATION_CONFLICT'});
  const rows=await prisma.$queryRaw<Array<{count:bigint}>>`SELECT count(*) FROM "CustomerCreditAccount" WHERE "companyId"=${owner.company.id} AND "customerLocalUuid"=${customers[1].localUuid}`;
  assert.equal(rows[0].count,0n);
});
