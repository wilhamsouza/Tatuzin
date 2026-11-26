import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { spawn } from 'node:child_process';
import { resolve } from 'node:path';
import { before, after, test } from 'node:test';
import type { AddressInfo } from 'node:net';
import type { Server } from 'node:http';
import jwt from 'jsonwebtoken';
import { AuthSessionService } from '../auth/auth-session.service';
import { SalesService } from '../sales/sales.service';
import { createApp } from '../../app';
import { env } from '../../config/env';
import { prisma } from '../../database/prisma';

const target = new URL(process.env.DATABASE_URL ?? 'postgresql://invalid/invalid');
if (target.hostname !== '127.0.0.1' || target.port !== '55442' || target.pathname !== '/tatuzin_cash_test') {
  throw new Error('Cash HTTP test requires disposable DB 127.0.0.1:55442/tatuzin_cash_test');
}
const run = `cash-http-${randomUUID()}`;
let server: Server;
let base: string;
const companies: string[] = [];
const users: string[] = [];
type Actor = { userId: string; companyId: string; token: string; client: string };
async function actor(companyId?: string, role: 'OWNER' | 'CASHIER' | 'SELLER' = 'OWNER'): Promise<Actor> {
  if (!companyId) {
    const company = await prisma.company.create({data:{name:run,legalName:run,slug:`${run}-${companies.length}`}});
    companyId = company.id;
    companies.push(companyId);
    await prisma.license.create({data:{companyId,plan:'pro',status:'ACTIVE',startsAt:new Date(),maxDevices:10,syncEnabled:true}});
  }
  const user = await prisma.user.create({data:{email:`${run}-${users.length}@test.invalid`,name:`Funcionário ${users.length}`,passwordHash:'test-only'}});
  users.push(user.id);
  const membership = await prisma.membership.create({data:{companyId,userId:user.id,role:role === 'OWNER' ? 'OWNER' : 'OPERATOR',isDefault:true}});
  await prisma.employeeProfile.create({data:{companyId,userId:user.id,membershipId:membership.id,name:user.name,email:user.email,emailNormalized:user.email,role,status:'ACTIVE'}});
  const client = randomUUID();
  await prisma.companyDevice.create({data:{companyId,userId:user.id,clientInstanceId:client,deviceLabel:'Aparelho de teste',platform:'node-test',status:'ACTIVE'}});
  const token = jwt.sign({sub:user.id,companyId,membershipId:membership.id,membershipRole:membership.role,email:user.email,clientInstanceId:client,isPlatformAdmin:false},env.JWT_SECRET,{expiresIn:'15m'});
  return {userId:user.id,companyId,token,client};
}
async function withSession(who: Actor): Promise<Actor> {
  const membership = await prisma.membership.findFirstOrThrow({
    where: {companyId: who.companyId, userId: who.userId}, include: {user: true},
  });
  const session = await new AuthSessionService().createSession({
    userId: who.userId, userEmail: membership.user.email, userIsPlatformAdmin: false,
    companyId: who.companyId, membershipId: membership.id, membershipRole: membership.role,
    licensePlan: 'pro', clientInput: {clientInstanceId: who.client, clientType: 'mobile_app'},
  });
  return {...who, token: session.accessToken};
}
async function anotherDevice(original: Actor): Promise<Actor> {
  const client = randomUUID();
  await prisma.companyDevice.create({data:{companyId:original.companyId,userId:original.userId,clientInstanceId:client,deviceLabel:'Segundo aparelho',platform:'node-test',status:'ACTIVE'}});
  const claims = jwt.decode(original.token) as Record<string, unknown>;
  delete claims.iat; delete claims.exp;
  const token = jwt.sign({...claims,clientInstanceId:client},env.JWT_SECRET,{expiresIn:'15m'});
  return {...original,token,client};
}
async function call(who: Actor, method: string, path: string, body?: Record<string,unknown>, status = 200): Promise<any> {
  const response = await fetch(`${base}${path}`,{method,headers:{Authorization:`Bearer ${who.token}`,'X-Client-Instance-Id':who.client,...(body?{'Content-Type':'application/json'}:{})},body:body?JSON.stringify(body):undefined});
  const result = await response.json() as any;
  assert.equal(response.status,status,`${method} ${path}: ${JSON.stringify(result)}`);
  return result;
}
async function movement(who: Actor, uuid: string, amount: number) {
  const saleUuid = randomUUID(), saleEventId = randomUUID(), movementUuid = randomUUID(), movementEventId = randomUUID();
  const common = {cashWorkspaceVersion:3,cashEmployeeId:who.userId,cashSessionUuid:uuid};
  const now = new Date().toISOString();
  const sale = {eventId:saleEventId,feature:'pdv',entity:'sale',operation:'create',entityLocalId:saleUuid,occurredAt:now,payload:{...common,uuid:saleUuid,paymentType:'vista',paymentMethod:'dinheiro',totalAmountCents:amount,_sync:{eventId:saleEventId,entityLocalId:saleUuid,idempotencyKey:saleEventId}}};
  const payment = {eventId:movementUuid,feature:'pdv',entity:'payment',operation:'create',entityLocalId:movementUuid,occurredAt:now,payload:{saleUuid,localMovementUuid:movementUuid,amountCents:amount,paymentMethod:'dinheiro',_sync:{eventId:movementUuid,entityLocalId:movementUuid,idempotencyKey:movementUuid}}};
  const prerequisites = await call(who,'POST','/sync/push',{events:[sale,payment]},202);
  assert.equal(prerequisites.accepted.length,2,JSON.stringify(prerequisites));
  const event = {eventId:movementEventId,feature:'pdv',entity:'cashMovement',operation:'create',entityLocalId:movementUuid,occurredAt:now,payload:{...common,uuid:movementUuid,eventType:'venda',amountCents:amount,paymentMethod:'dinheiro',_sync:{eventId:movementEventId,entityLocalId:movementUuid,idempotencyKey:movementEventId}}};
  return call(who,'POST','/sync/push',{events:[event]},202);
}

before(async () => {
  server = createApp().listen(0);
  base = `http://127.0.0.1:${(server.address() as AddressInfo).port}/api`;
});

test('HTTP sincroniza recebimento de fiado e reenvio sem duplicacao', async () => {
  const who=await actor();
  const opened=await call(who,'POST','/app/cash/sessions/open',{requestId:randomUUID(),openingBalanceCents:100});
  const customer=await prisma.customer.create({data:{companyId:who.companyId,localUuid:randomUUID(),name:'Cliente do fiado'}});
  const saleUuid=randomUUID();
  const paymentUuid=randomUUID(),cashMovementUuid=randomUUID();
  const event={eventId:paymentUuid,feature:'pdv',entity:'fiadoReceipt',operation:'create',entityLocalId:paymentUuid,occurredAt:new Date().toISOString(),payload:{paymentUuid,saleUuid,cashMovementUuid,cashSessionUuid:opened.session.uuid,cashWorkspaceVersion:3,cashEmployeeId:who.userId,amountCents:400,appliedCents:400,creditGeneratedCents:0,paymentMethod:'dinheiro',_sync:{eventId:paymentUuid,entityLocalId:paymentUuid,idempotencyKey:paymentUuid}}};
  const deferred=await call(who,'POST','/sync/push',{protocolVersion:2,events:[event]},202);
  assert.equal(deferred.pending.length,1,JSON.stringify(deferred));
  assert.equal(deferred.accepted.length,0);
  assert.equal(await prisma.fiadoPayment.count({where:{companyId:who.companyId,localUuid:paymentUuid}}),0);
  const sale=await prisma.sale.create({data:{companyId:who.companyId,customerId:customer.id,localUuid:saleUuid,paymentType:'fiado',paymentMethod:'fiado',status:'active',totalAmountCents:1000,totalCostCents:0,soldAt:new Date()}});
  const first=await call(who,'POST','/sync/push',{protocolVersion:2,events:[event]},202);
  assert.equal(first.accepted.length,1,JSON.stringify(first));
  const retry=await call(who,'POST','/sync/push',{protocolVersion:2,events:[event]},202);
  assert.equal(retry.duplicates.length,1,JSON.stringify(retry));
  assert.equal(await prisma.fiadoPayment.count({where:{companyId:who.companyId,saleId:sale.id}}),1);
  const paid=await prisma.fiadoPayment.aggregate({where:{companyId:who.companyId,saleId:sale.id},_sum:{amountCents:true}});
  assert.equal(sale.totalAmountCents-(paid._sum.amountCents??0),600);
  assert.equal(await prisma.financialEvent.count({where:{companyId:who.companyId,localUuid:paymentUuid}}),1);
  assert.equal(await prisma.cashEvent.count({where:{companyId:who.companyId,localUuid:cashMovementUuid}}),1);
  assert.equal((await call(who,'GET','/app/cash/workspace')).session.expectedBalanceCents,500);
});

for (const legacy of [false,true]) test(`SQLite real sincroniza fiado (${legacy ? 'recuperação histórica' : 'abertura v1'})`, {skip:process.env.TATUZIN_RUN_CROSS_STACK !== 'true',timeout:180_000}, async () => {
  const flutter=process.env.FLUTTER_BIN;
  assert.ok(flutter,'FLUTTER_BIN deve apontar para o Flutter de teste');
  const who=await withSession(await actor());
  const second=await withSession(await anotherDevice(who));
  const opened=await call(who,'POST','/app/cash/sessions/open',{requestId:randomUUID(),openingBalanceCents:0});
  const customer=await prisma.customer.create({data:{companyId:who.companyId,localUuid:randomUUID(),name:'Cliente integrado'}});
  const fixture={base,legacy,companyId:who.companyId,sessionUuid:opened.session.uuid,userId:who.userId,client:who.client,token:who.token,secondClient:second.client,secondToken:second.token,customerUuid:customer.localUuid};
  await runFlutterFixture(flutter,'test/fiado_cross_stack_test.dart',fixture);
  const sale=await prisma.sale.findFirstOrThrow({where:{companyId:who.companyId}});
  const payments=await prisma.fiadoPayment.findMany({where:{companyId:who.companyId,saleId:sale.id}});
  assert.equal(payments.length,1);assert.equal(payments[0].amountCents,4000);
  const finance=await prisma.financialEvent.findMany({where:{companyId:who.companyId,saleId:sale.id,eventType:'fiado_payment'}});
  assert.equal(finance.length,1);assert.equal(finance[0].amountCents,4000);
  const links=await prisma.$queryRaw<Array<{amountCents:number}>>`SELECT c."amountCents" FROM "CashPaymentLink" l JOIN "CashEvent" c ON c."id"=l."cashEventId" AND c."companyId"=l."companyId" WHERE l."companyId"=${who.companyId} AND l."financialEventId"=${finance[0].id}`;
  assert.equal(links.length,1);assert.equal(links[0].amountCents,4000);
  assert.equal(await prisma.cashEvent.count({where:{companyId:who.companyId,cashSessionId:opened.session.id,eventType:'recebimento_fiado'}}),1);
  const sales=await prisma.sale.aggregate({where:{companyId:who.companyId,status:'active'},_sum:{totalAmountCents:true}});
  assert.equal(sales._sum.totalAmountCents,10000);
});
async function runFlutterFixture(flutter: string, file: string, fixture: Record<string, unknown>) {
  const result = await new Promise<{code: number | null; log: string}>((done, reject) => {
    const child = spawn(flutter, ['test', '--no-pub', file], {
      cwd: resolve(process.cwd(), '..'),
      env: {...process.env, TATUZIN_FIADO_TEST_FIXTURE: JSON.stringify(fixture)},
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let log = '';
    child.stdout.on('data', chunk => { log += chunk.toString(); });
    child.stderr.on('data', chunk => { log += chunk.toString(); });
    child.on('error', reject);
    child.on('close', code => done({code, log}));
  });
  assert.equal(result.code, 0, result.log.slice(-12000));
}

for (const order of ['A-first', 'B-first', 'parallel', 'conflict']) {
  test(`duas filas SQLite, API e PostgreSQL: ${order}`, {
    skip: process.env.TATUZIN_RUN_CROSS_STACK !== 'true', timeout: 180_000,
  }, async () => {
    const a = await withSession(await actor());
    const b = await withSession(await anotherDevice(a));
    const {companyId} = a;
    const opened = await call(a, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 0});
    const joined = await call(b, 'POST', `/app/cash/sessions/${opened.session.uuid}/join`, {requestId: randomUUID()});
    const customer = await prisma.customer.create({data: {companyId, localUuid: randomUUID(), name: 'Cliente concorrente'}});
    const saleUuid = randomUUID();
    const now = new Date().toISOString();
    const saleEvent = {
      eventId: randomUUID(), feature: 'pdv', entity: 'sale', operation: 'create', entityLocalId: saleUuid, occurredAt: now,
      payload: {
        uuid: saleUuid, customerUuid: customer.localUuid, saleType: 'fiado', paymentMethod: 'fiado',
        finalCents: 10000, soldAt: now, receiptNumber: 'F-100',
        fiadoNote: {
          version: 1, companyId, saleUuid, customerUuid: customer.localUuid, localUuid: randomUUID(),
          openingUuid: randomUUID(), originalCents: 10000, dueAt: now, openedAt: now,
        },
      },
    };
    const setup = await call(a, 'POST', '/sync/push', {protocolVersion: 2, events: [saleEvent]}, 202);
    assert.equal(setup.accepted.length, 1);
    assert.ok(process.env.FLUTTER_BIN);
    await runFlutterFixture(process.env.FLUTTER_BIN, 'test/fiado_concurrent_sync_test.dart', {
      base, order, devices: [{...a, workspace: opened}, {...b, workspace: joined}],
    });

    const expected = order === 'conflict' ? [7000] : [3000, 4000];
    const payments = await prisma.fiadoPayment.findMany({where: {companyId}, orderBy: {amountCents: 'asc'}});
    assert.deepEqual(payments.map(payment => payment.amountCents), expected);
    assert.equal(10000 - payments.reduce((total, payment) => total + payment.amountCents, 0), 3000);
    const financial = await prisma.financialEvent.findMany({where: {companyId, eventType: 'fiado_payment'}});
    assert.deepEqual(financial.map(event => event.localUuid).sort(), payments.map(payment => payment.localUuid).sort());
    assert.equal(await prisma.cashPaymentLink.count({where: {companyId}}), expected.length);
    const cash = await prisma.cashEvent.findMany({where: {companyId, eventType: 'recebimento_fiado'}, orderBy: {amountCents: 'asc'}});
    assert.deepEqual(cash.map(movement => movement.amountCents), expected);
    assert.equal(await prisma.customerCreditEntry.count({where: {companyId}}), 0);
    const conflicts = await prisma.syncEvent.count({where: {
      companyId, entity: 'fiadoReceipt', status: 'CONFLICT', conflict: {code: 'FIADO_PAYMENT_EXCEEDS_BALANCE'},
    }});
    assert.equal(conflicts, order === 'conflict' ? 1 : 0);
  });
}

test('recuperação exige a sessão original e isola os dados por empresa', async () => {
  const legacyActor = await actor();
  const origin = await withSession(legacyActor);
  const otherDevice = await withSession(await anotherDevice(legacyActor));
  const otherTenant = await withSession(await actor());
  const customer = await prisma.customer.create({data: {
    companyId: origin.companyId, localUuid: randomUUID(), name: 'Cliente histórico',
  }});
  const now = new Date().toISOString();
  const saleUuid = randomUUID();
  const noteUuid = randomUUID();
  const originEventId = randomUUID();
  const sale = {eventId: originEventId, feature: 'pdv', entity: 'sale', operation: 'create',
    entityLocalId: saleUuid, occurredAt: now, payload: {uuid: saleUuid, customerUuid: customer.localUuid,
      saleType: 'fiado', paymentMethod: 'fiado', finalCents: 10000, soldAt: now, receiptNumber: 'F-100'}};
  const push = (who: Actor, event: Record<string,unknown>) =>
    call(who, 'POST', '/sync/push', {protocolVersion: 2, events: [event]}, 202);
  assert.equal((await push(origin, sale)).accepted.length, 1);
  const evidence = {version: 1, localUuid: noteUuid, saleUuid, customerUuid: customer.localUuid,
    openingUuid: randomUUID(), originalCents: 10000, openedAt: now, dueAt: now};
  const source = await prisma.syncEvent.findFirstOrThrow({where: {companyId: origin.companyId, eventId: originEventId}});
  assert.ok(source.originSessionId);
  // Identical administrative evidence, including claimed source IDs, is insufficient by itself.
  const recovery = () => ({eventId: randomUUID(), entity: 'fiadoNoteRecovery', feature: 'pdv',
    operation: 'create', entityLocalId: noteUuid, occurredAt: now, payload: {
      originEventId, fiadoNote: evidence, sourceDeviceId: source.deviceId, originSessionId: source.originSessionId}});
  const replacement = await withSession(legacyActor);
  for (const who of [legacyActor, otherDevice, otherTenant, replacement]) {
    const attempt = recovery();
    const result = await push(who, attempt);
    assert.equal(result.conflicts[0]?.code, 'FIADO_OPENING_REVIEW_REQUIRED');
    const audit = await prisma.syncEvent.findFirstOrThrow({where: {companyId: who.companyId, eventId: attempt.eventId}});
    assert.equal(audit.userId, who.userId);
    assert.equal(audit.status, 'CONFLICT');
  }
  // An origin recorded without a validated session cannot be upgraded by a later login.
  const oldEventId = randomUUID(), oldSaleUuid = randomUUID();
  const oldSale = {...sale, eventId: oldEventId, entityLocalId: oldSaleUuid, payload: {...sale.payload, uuid: oldSaleUuid, receiptNumber: 'F-101'}};
  assert.equal((await push(legacyActor, oldSale)).accepted.length, 1);
  const oldEvidence = recovery();
  oldEvidence.payload.originEventId = oldEventId;
  oldEvidence.payload.fiadoNote = {...evidence, saleUuid: oldSaleUuid};
  assert.equal((await push(replacement, oldEvidence)).conflicts[0]?.code, 'FIADO_OPENING_REVIEW_REQUIRED');
  assert.equal(await prisma.fiadoNote.count({where: {localUuid: noteUuid}}), 0);
  assert.equal(await prisma.fiadoPayment.count({where: {companyId: origin.companyId}}), 0);
});

test('cancelamentos concorrentes e reenvio preservam a primeira data', async () => {
  const {companyId} = await actor();
  const sale = await prisma.sale.create({data:{companyId,localUuid:randomUUID(),
    paymentType:'vista',paymentMethod:'pix',totalAmountCents:1000,totalCostCents:0,soldAt:new Date()}});
  const cancel = (ms:number) => new SalesService().cancel(companyId,sale.id,{
    localUuid:sale.localUuid,canceledAt:new Date(ms).toISOString()});
  const now=Date.now();
  const results=await Promise.all([cancel(now),cancel(now+1000)]);
  assert.equal(results[0].canceledAt,results[1].canceledAt);
  assert.equal((await cancel(now+2000)).canceledAt,results[0].canceledAt);
});

after(async () => {
  await new Promise<void>((resolve,reject) => server.close(error => error ? reject(error) : resolve()));
  await prisma.company.deleteMany({where:{id:{in:companies}}});
  await prisma.user.deleteMany({where:{id:{in:users}}});
  await prisma.$disconnect();
});

test('real HTTP two-device employee cash waits for every participant and requires review after late cash', async () => {
  const first = await actor();
  const second = await anotherDevice(first);
  const coworker = await actor(first.companyId,'CASHIER');
  const foreign = await actor();
  const seller = await actor(first.companyId,'SELLER');
  await call(seller,'POST','/app/cash/sessions/open',{requestId:randomUUID(),openingBalanceCents:0},403);
  const opened = await call(first,'POST','/app/cash/sessions/open',{requestId:randomUUID(),openingBalanceCents:5005,denominations:[{valueCents:5000,quantity:1}],coinsCents:5});
  const uuid = opened.session.uuid as string;
  const observed = await call(second,'GET','/app/cash/workspace');
  assert.equal(observed.session.uuid,uuid);
  assert.equal(observed.session.currentDeviceJoined,false);
  const joined = await call(second,'POST',`/app/cash/sessions/${uuid}/join`,{requestId:randomUUID()});
  assert.equal(joined.session.currentDeviceJoined,true);
  const recovered = await call(second,'POST','/app/cash/sessions/open',{requestId:randomUUID(),openingBalanceCents:9999});
  assert.equal(recovered.session.uuid,uuid);
  assert.equal(recovered.session.openingBalanceCents,5005);
  const other = await call(coworker,'POST','/app/cash/sessions/open',{requestId:randomUUID(),openingBalanceCents:7007});
  assert.notEqual(other.session.uuid,uuid);
  await call(coworker,'POST',`/app/cash/sessions/${uuid}/join`,{requestId:randomUUID()},403);
  await call(foreign,'POST',`/app/cash/sessions/${uuid}/join`,{requestId:randomUUID()},404);
  const receipt = await movement(first,uuid,101);
  assert.equal(receipt.accepted.length,1,JSON.stringify(receipt));
  const current = (await call(first,'GET','/app/cash/workspace')).session;
  assert.equal(current.expectedBalanceCents,5106);
  const requestId = randomUUID();
  const request = {requestId,expectedRevision:current.revision,countedBalanceCents:5106,localExpectedBalanceCents:5106,reason:'Conferência inicial'};
  const pending = (await call(first,'POST',`/app/cash/sessions/${uuid}/closure-requests`,request)).session;
  assert.equal(pending.status,'PENDING_SYNC');
  const oldAck = {generation:pending.closureRequest.generation,revision:pending.revision,drained:true};
  const oneAck = (await call(first,'POST',`/app/cash/sessions/${uuid}/closure-requests/${requestId}/ack`,oldAck)).session;
  assert.equal(oneAck.status,'PENDING_SYNC');
  assert.equal((await prisma.cashSession.findUniqueOrThrow({where:{id:oneAck.id}})).status,'open');
  assert.equal((await movement(second,uuid,202)).accepted.length,1);
  const changed = (await call(first,'GET','/app/cash/workspace')).session;
  assert.equal(changed.status,'REVIEW_REQUIRED');
  assert.equal(changed.expectedBalanceCents,5308);
  assert.equal(changed.closureRequest.countedBalanceCents,5106);
  await call(second,'POST',`/app/cash/sessions/${uuid}/closure-requests/${requestId}/ack`,oldAck,409);
  const revisedId = randomUUID();
  const revised = (await call(first,'POST',`/app/cash/sessions/${uuid}/closure-requests/${requestId}/reconfirm`,{requestId:revisedId,expectedRevision:changed.revision,countedBalanceCents:5308,localExpectedBalanceCents:5308,reason:'Nova conferência após venda do segundo aparelho',notes:'Conferência central vencedora',denominations:[{valueCents:100,quantity:53}],coinsCents:8})).session;
  assert.equal(revised.status,'PENDING_SYNC');
  const ack = {generation:revised.closureRequest.generation,revision:revised.revision,drained:true};
  await call(first,'POST',`/app/cash/sessions/${uuid}/closure-requests/${revisedId}/ack`,ack);
  const completed = (await call(second,'POST',`/app/cash/sessions/${uuid}/closure-requests/${revisedId}/ack`,ack)).session;
  assert.equal(completed.status,'CLOSED');
  assert.equal(completed.closureRequest.countedBalanceCents,5308);
  assert.equal(completed.closingDetails.notes,'Conferência central vencedora');
  assert.deepEqual(completed.closingDetails.denominations,[{valueCents:100,quantity:53}]);
  assert.equal(completed.closingDetails.coinsCents,8);
  assert.equal((await call(second,'POST',`/app/cash/sessions/${uuid}/closure-requests/${revisedId}/ack`,ack)).session.status,'CLOSED');
  const frozen = (await prisma.cashSession.findUniqueOrThrow({where:{id:completed.id}})).payload;
  const next = (await call(first,'POST','/app/cash/sessions/open',{requestId:randomUUID(),openingBalanceCents:1})).session;
  assert.notEqual(next.uuid,uuid);
  await call(first,'POST',`/app/cash/sessions/${uuid}/closure-requests/${revisedId}/ack`,ack);
  assert.equal((await prisma.cashSession.findUniqueOrThrow({where:{id:next.id}})).status,'open');
  assert.deepEqual((await prisma.cashSession.findUniqueOrThrow({where:{id:completed.id}})).payload,frozen);
  const overview = await call(first,'GET','/owner/reports/cash-workspace');
  assert.equal(overview.summary.openEmployees,2);
  assert.equal(overview.summary.totalExpectedBalanceCents,7008);
  assert.equal(overview.employees.find((row:any)=>row.employee.id===first.userId).sessionUuid,next.uuid);
});

test('vendedor autorizado sincroniza venda sem permissão de sangria via HTTP', async () => {
  const seller = await actor(undefined, 'SELLER');
  await prisma.employeeProfile.updateMany({where:{companyId:seller.companyId,userId:seller.userId},data:{permissions:['sales.create','cash.open','cash.close']}});
  const opened = (await call(seller,'POST','/app/cash/sessions/open',{requestId:randomUUID(),openingBalanceCents:1000})).session;
  const accepted = await movement(seller,opened.uuid,100);
  assert.equal(accepted.accepted.length,1,JSON.stringify(accepted));
  const links = await prisma.$queryRaw<Array<{count:bigint}>>`SELECT count(*) FROM "CashPaymentLink" WHERE "companyId" = ${seller.companyId}`;
  assert.equal(links[0].count,1n);
  const withdrawalUuid=randomUUID();
  const withdrawal={eventId:randomUUID(),feature:'pdv',entity:'cashMovement',operation:'create',entityLocalId:withdrawalUuid,occurredAt:new Date().toISOString(),payload:{uuid:withdrawalUuid,cashWorkspaceVersion:3,cashEmployeeId:seller.userId,cashSessionUuid:opened.uuid,eventType:'sangria',amountCents:-50,paymentMethod:'dinheiro'}};
  const denied=await call(seller,'POST','/sync/push',{events:[withdrawal]},202);
  assert.equal(denied.rejected[0]?.code,'SYNC_PERMISSION_REQUIRED');
  assert.equal((await call(seller,'GET','/app/cash/workspace')).session.expectedBalanceCents,1100);
  await prisma.employeeProfile.updateMany({where:{companyId:seller.companyId,userId:seller.userId},data:{permissions:['cash.withdraw','cash.open']}});
  const forgedUuid=randomUUID();
  const forged={eventId:randomUUID(),feature:'pdv',entity:'cashMovement',operation:'create',entityLocalId:forgedUuid,occurredAt:new Date().toISOString(),payload:{uuid:forgedUuid,cashWorkspaceVersion:3,cashSessionUuid:opened.uuid,eventType:'venda',amountCents:50,paymentMethod:'dinheiro'}};
  const rejected=await call(seller,'POST','/sync/push',{events:[forged]},202);
  assert.equal(rejected.rejected[0]?.code,'SYNC_PERMISSION_REQUIRED');
});

test('reenvios simultâneos do mesmo movimento não duplicam nem falham', async () => {
  const seller = await actor(undefined, 'SELLER');
  await prisma.employeeProfile.updateMany({where:{companyId:seller.companyId,userId:seller.userId},data:{permissions:['sales.create','cash.open','cash.close']}});
  const session=(await call(seller,'POST','/app/cash/sessions/open',{requestId:randomUUID(),openingBalanceCents:0})).session;
  const saleUuid=randomUUID(), paymentUuid=randomUUID(), eventId=randomUUID(), occurredAt=new Date().toISOString();
  const common={cashWorkspaceVersion:3,cashSessionUuid:session.uuid};
  const sale={eventId:randomUUID(),feature:'pdv',entity:'sale',operation:'create',entityLocalId:saleUuid,occurredAt,payload:{...common,uuid:saleUuid,paymentType:'vista',paymentMethod:'dinheiro',totalAmountCents:100}};
  const payment={eventId:paymentUuid,feature:'pdv',entity:'payment',operation:'create',entityLocalId:paymentUuid,occurredAt,payload:{saleUuid,localMovementUuid:paymentUuid,amountCents:100,paymentMethod:'dinheiro'}};
  const prepared=await call(seller,'POST','/sync/push',{events:[sale,payment]},202);
  assert.equal(prepared.accepted.length,2,JSON.stringify(prepared));
  const cash={eventId,feature:'pdv',entity:'cashMovement',operation:'create',entityLocalId:paymentUuid,occurredAt,payload:{...common,uuid:paymentUuid,eventType:'venda',amountCents:100,paymentMethod:'dinheiro'}};
  const responses=await Promise.all([0,1].map(()=>call(seller,'POST','/sync/push',{events:[cash]},202)));
  assert.equal(responses.reduce((sum,response)=>sum+response.accepted.length,0),1);
  assert.equal(responses.reduce((sum,response)=>sum+response.duplicates.length,0),1);
  assert.equal((await call(seller,'GET','/app/cash/workspace')).session.expectedBalanceCents,100);
  const links=await prisma.$queryRaw<Array<{count:bigint}>>`SELECT count(*) FROM "CashPaymentLink" WHERE "companyId" = ${seller.companyId}`;
  assert.equal(links[0].count,1n);
});
