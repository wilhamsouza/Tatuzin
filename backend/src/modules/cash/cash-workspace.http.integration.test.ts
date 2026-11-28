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

test('um aparelho abre com R$ 50, sincroniza venda, fecha e reabre com reenvios idempotentes', async () => {
  const operator = await withSession(await actor());
  const open = async () => (await call(operator, 'POST', '/app/cash/sessions/open', {
    requestId: randomUUID(), openingBalanceCents: 5000,
  })).session;
  const opened = await open();
  assert.equal(opened.participants.length, 1);
  assert.equal((await movement(operator, opened.uuid, 2500)).accepted.length, 1);
  const synced = (await call(operator, 'GET', '/app/cash/workspace')).session;
  assert.equal(synced.expectedBalanceCents, 7500);
  const request = {requestId: randomUUID(), expectedRevision: synced.revision,
    countedBalanceCents: 7500, localExpectedBalanceCents: 7500};
  const path = `/app/cash/sessions/${opened.uuid}/closure-requests`;
  const first = (await call(operator, 'POST', path, request)).session;
  const replay = (await call(operator, 'POST', path, request)).session;
  assert.deepEqual(replay.closureRequest, first.closureRequest);
  const ack = {generation: replay.closureRequest.generation, revision: replay.revision, drained: true};
  const ackPath = `${path}/${request.requestId}/ack`;
  const closed = (await call(operator, 'POST', ackPath, ack)).session;
  assert.equal(closed.status, 'CLOSED');
  assert.equal(closed.closingDetails.countedBalanceCents, 7500);
  const next = await open();
  assert.notEqual(next.uuid, opened.uuid);
  assert.equal((await call(operator, 'POST', ackPath, ack)).session.status, 'CLOSED');
  assert.equal((await call(operator, 'GET', '/app/cash/workspace')).session.uuid, next.uuid);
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
    const manager = await withSession(await actor());
    const {companyId} = manager;
    const separate = order === 'conflict';
    const a = separate ? await withSession(await actor(companyId, 'CASHIER')) : manager;
    const b = await withSession(separate ? await actor(companyId, 'CASHIER') : await anotherDevice(a));
    const opened = await call(a, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 0});
    const joined = separate
      ? await call(b, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 0})
      : await call(b, 'POST', `/app/cash/sessions/${opened.session.uuid}/join`, {requestId: randomUUID()});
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
    const setup = await call(manager, 'POST', '/sync/push', {protocolVersion: 2, events: [saleEvent]}, 202);
    assert.equal(setup.accepted.length, 1);
    assert.ok(process.env.FLUTTER_BIN);
    await runFlutterFixture(process.env.FLUTTER_BIN, 'test/fiado_concurrent_sync_test.dart', {
      base, order, separate, manager, reviewRequestId: randomUUID(), reversalRequestId: randomUUID(),
      devices: [{...a, workspace: opened}, {...b, workspace: joined}],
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
    if (separate) {
      const reviewed = await prisma.syncConflict.findFirstOrThrow({where: {companyId, entity: 'fiadoReceipt'}});
      assert.equal(reviewed.status, 'RESOLVED');
      assert.equal(reviewed.resolvedByUserId, manager.userId);
      assert.equal(await prisma.financialEvent.count({where: {companyId, eventType: 'fiado_payment_reversal', amountCents: -7000}}), 1);
    }
  });
}

async function financialFixture() {
  const owner = await withSession(await actor());
  const companyId = owner.companyId;
  const operator = await withSession(await actor(companyId, 'CASHIER'));
  const otherTenant = await withSession(await actor());
  const customer = await prisma.customer.create({data: {companyId, localUuid: randomUUID(), name: 'Cliente conferência'}});
  const workspace = await call(operator, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 0});
  const saleUuid = randomUUID();
  const now = new Date().toISOString();
  const push = (event: Record<string, unknown>) => call(operator, 'POST', '/sync/push', {protocolVersion: 2, events: [event]}, 202);
  const result = await push({eventId: randomUUID(), feature: 'pdv', entity: 'sale', operation: 'create',
    entityLocalId: saleUuid, occurredAt: now, payload: {uuid: saleUuid, customerUuid: customer.localUuid,
      cashSessionUuid: workspace.session.uuid, cashWorkspaceVersion: 3, saleType: 'fiado', paymentMethod: 'fiado',
      finalCents: 10000, soldAt: now, receiptNumber: 'F-TEST', fiadoNote: {
        version: 1, companyId, saleUuid, customerUuid: customer.localUuid, originalCents: 10000,
        localUuid: randomUUID(), openingUuid: randomUUID(), dueAt: now, openedAt: now,
      }}});
  assert.equal(result.accepted.length, 1, JSON.stringify(result));
  const receipt = (amountCents: number, paymentMethod = 'pix') => {
    const uuid = randomUUID();
    return {eventId: uuid, feature: 'pdv', entity: 'fiadoReceipt', operation: 'create',
      entityLocalId: uuid, occurredAt: now, payload: {saleUuid, paymentUuid: uuid, cashMovementUuid: randomUUID(),
        cashSessionUuid: workspace.session.uuid, cashWorkspaceVersion: 3, amountCents, appliedCents: amountCents,
        creditGeneratedCents: 0, paymentMethod}};
  };
  return {owner, operator, otherTenant, companyId, customer, workspace, saleUuid, now, push, receipt};
}

test('conflito aparece no caixa, bloqueia fechamento normal e autoriza fechamento excepcional auditado', async () => {
  const f = await financialFixture();
  const first = f.receipt(7000), second = f.receipt(7000, 'dinheiro');
  assert.equal((await f.push(first)).accepted.length, 1);
  assert.equal((await f.push(second)).conflicts[0].code, 'FIADO_PAYMENT_EXCEEDS_BALANCE');
  const open = await call(f.operator, 'GET', '/app/cash/workspace');
  const conflictId = open.session.financialConflicts[0].id;
  const path = `/app/cash/sessions/${open.session.uuid}/closure-requests`;
  const requestId = randomUUID();
  const counting = await call(f.operator, 'POST', path, {requestId, expectedRevision: open.session.revision,
    countedBalanceCents: 7000, localExpectedBalanceCents: 7000});
  assert.equal(counting.session.status, 'REVIEW_REQUIRED');
  const {generation, revision} = counting.session.closureRequest;
  await call(f.operator, 'POST', `${path}/${requestId}/ack`, {generation, revision, drained: true}, 409);
  const exception = {requestId: randomUUID(), generation, revision, reason: 'Recebimento em dinheiro em conferência'};
  const close = `${path}/${requestId}/close-exceptionally`;
  await call(f.operator, 'POST', close, exception, 403);
  await call(f.otherTenant, 'POST', close, exception, 404);
  const closed = await call(f.owner, 'POST', close, exception);
  assert.equal(closed.status, 'CLOSED_WITH_PENDING_RECONCILIATION');
  assert.equal(closed.exceptionalClosure.actorUserId, f.owner.userId);
  assert.equal(closed.closingDetails.differenceCents, 7000);
  assert.deepEqual(closed.exceptionalClosure.pendingConflictIds, [conflictId]);
  assert.deepEqual(await call(f.owner, 'POST', close, exception), closed);
  const reversal = {requestId: randomUUID(), reason: 'Devolução solicitada após fechamento',
    refundReference: 'pix-devolucao', refundConfirmed: true};
  const reverse = await call(f.owner, 'POST', `/app/cash/fiado-payments/${first.eventId}/reverse`, reversal);
  assert.equal(reverse.status, 'PENDING');
  assert.equal(reverse.pendingReason, 'REFUND_METHOD_REQUIRED');
  await call(f.operator, 'GET', '/app/cash/fiado-conflicts', undefined, 403);
  const settle = `/app/cash/fiado-conflicts/${conflictId}/resolve`;
  const proof = {requestId: randomUUID(), decision: 'REFUNDED_EXTERNALLY', reason: 'Devolução integral conferida pelo proprietário', evidenceReference: 'conferência', refundReference: 'comprovante', refundedAmountCents: 7000, refundOutsideCashSession: true};
  await call(f.operator, 'POST', settle, proof, 403);
  await call(f.otherTenant, 'POST', settle, proof, 404);
  await call(f.operator, 'POST', `/sync/conflicts/${conflictId}/resolve`, {resolution: {}}, 409);
  const reviewed = await call(f.owner, 'POST', settle, proof);
  assert.equal(reviewed.funds, 'RECEIVED_AND_REFUNDED_EXTERNALLY');
  assert.equal((await f.push(second)).conflicts.length, 1);
  const late = await f.push(f.receipt(1000));
  assert.equal(late.conflicts[0].code, 'CASH_WORKSPACE_CLOSED');
  const after = (await call(f.operator, 'GET', '/app/cash/workspace')).session;
  assert.equal(after.status, 'CLOSED_WITH_PENDING_RECONCILIATION');
  assert.deepEqual(after.closingDetails, closed.closingDetails);
  assert.deepEqual(after.financialConflicts.map((entry: {code: string}) => entry.code).sort(),
    ['CASH_WORKSPACE_CLOSED', 'REFUND_RECONCILIATION_REQUIRED']);
  assert.equal(await prisma.cashEvent.count({where: {companyId: f.companyId}}), 1);
  assert.equal(await prisma.customerCreditEntry.count({where: {companyId: f.companyId}}), 0);
});

for (const method of ['dinheiro', 'pix', 'cartao'] as const) {
  test(`estorno pós-fechamento em ${method} preserva a sessão original`, async () => {
    const f = await financialFixture();
    const receipt = f.receipt(7000);
    assert.equal((await f.push(receipt)).accepted.length, 1);
    const open = (await call(f.operator, 'GET', '/app/cash/workspace')).session;
    const basePath = `/app/cash/sessions/${open.uuid}/closure-requests`;
    const closureId = randomUUID();
    const request = await call(f.operator, 'POST', basePath, {requestId: closureId, expectedRevision: open.revision,
      countedBalanceCents: 0, localExpectedBalanceCents: 0});
    const {generation, revision} = request.session.closureRequest;
    const closed = (await call(f.operator, 'POST', `${basePath}/${closureId}/ack`, {generation, revision, drained: true})).session;
    assert.equal(closed.status, 'CLOSED');
    const path = `/app/cash/fiado-payments/${receipt.eventId}/reverse`;
    const identity = {requestId: randomUUID(), reason: 'Cliente solicitou devolução integral'};
    const pending = await call(f.owner, 'POST', path, {...identity, refundConfirmed: false});
    assert.equal(pending.status, 'PENDING');
    assert.deepEqual(await call(f.owner, 'POST', path, {...identity, refundConfirmed: false}), pending);
    const proof = {...identity, refundConfirmed: true, refundReference: 'comprovante-1', refundMethod: method};
    let targetUuid: string | undefined;
    if (method === 'dinheiro') {
      assert.equal((await call(f.owner, 'POST', path, proof)).pendingReason, 'REFUND_OPEN_CASH_REQUIRED');
      const other = await call(f.otherTenant, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 9000});
      const foreign = await call(f.owner, 'POST', path, {...proof, refundCashSessionUuid: other.session.uuid});
      assert.equal(foreign.pendingReason, 'REFUND_OPEN_CASH_REQUIRED');
      const target = await call(f.owner, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 9000});
      targetUuid = target.session.uuid;
    }
    const command = {...proof, ...(targetUuid ? {refundCashSessionUuid: targetUuid} : {})};
    const jobs = await Promise.all([call(f.owner, 'POST', path, command), call(f.owner, 'POST', path, command)]);
    assert.deepEqual(jobs[0], jobs[1]);
    assert.equal(jobs[0].amountCents, -7000);
    const after = (await call(f.operator, 'GET', '/app/cash/workspace')).session;
    assert.deepEqual(after.closingDetails, closed.closingDetails);
    const movement = await prisma.cashEvent.findMany({where: {companyId:f.companyId, eventType: 'estorno_recebimento_fiado'}});
    assert.equal(movement.length, targetUuid ? 1 : 0);
    if (targetUuid) {
      const target = (await call(f.owner, 'GET', '/app/cash/workspace')).session;
      assert.equal(target.expectedBalanceCents, 2000);
      assert.equal(movement[0].cashSessionId, target.id);
    }
    const pull = await call(f.operator, 'GET', '/sync/pull?sinceVersion=0&features=pdv');
    const projected = pull.changes.find((event: any) => event.entity === 'fiadoReceiptReversal').projection;
    assert.equal(projected.confirmedOpenCents, 10000);
    assert.equal(projected.paymentMethod, method);
    assert.equal(projected.originalPaymentMethod, 'pix');
  });
}

test('cancelamento pago mantém a venda e separa devolução e estoque comprovados', async () => {
  const owner = await withSession(await actor());
  const cashier = await withSession(await actor(owner.companyId, 'CASHIER'));
  const outsider = await withSession(await actor());
  const companyId = owner.companyId;
  const cash = await call(cashier, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 1000});
  assert.equal((await movement(cashier, cash.session.uuid, 4500)).accepted.length, 1);
  const sale = await prisma.sale.findFirstOrThrow({where: {companyId}});
  const product = await prisma.product.create({data: {companyId, localUuid: randomUUID(),
    name: 'Produto devolvido', salePriceCents: 4500, stockMil: 3000}});
  const deduction = await prisma.stockDeduction.create({data: {companyId, saleId: sale.id, productId: product.id,
    localUuid: randomUUID(), quantityMil: 1000}});
  const path = `/app/cash/sales/${sale.localUuid}/cancel`;
  const payload = {
    disposition: {kind: 'RETURNED', evidenceReference: 'recebido-de-volta', items: [{deductionId: deduction.id, quantityMil: 1000}]},
    refund: {requestId: randomUUID(), reason: 'Venda devolvida com verificação dos itens',
      refundConfirmed: false},
  };
  const previewPath = `/app/cash/sales/${sale.localUuid}/cancellation`;
  await call(cashier, 'GET', previewPath, undefined, 403);
  await call(outsider, 'GET', previewPath, undefined, 404);
  const before = await call(owner, 'GET', previewPath);
  assert.equal(before.refundAmountCents, 4500);
  assert.equal(before.items[0].id, deduction.id);
  assert.equal(before.request, null);
  assert.equal((await call(owner, 'POST', path, payload)).status, 'PENDING');
  const pending = await call(owner, 'GET', previewPath);
  assert.equal(pending.request.requestId, payload.refund.requestId);
  const workspace = (await call(cashier, 'GET', '/app/cash/workspace')).session;
  assert.equal(workspace.financialConflicts[0].code, 'REFUND_RECONCILIATION_REQUIRED');
  const closing = `/app/cash/sessions/${cash.session.uuid}/closure-requests`;
  const closureId = randomUUID();
  const closure = (await call(cashier, 'POST', closing, {requestId: closureId,
    expectedRevision: workspace.revision, countedBalanceCents: workspace.expectedBalanceCents,
    localExpectedBalanceCents: workspace.expectedBalanceCents})).session.closureRequest;
  const ack = {generation: closure.generation, revision: closure.revision, drained: true};
  await call(cashier, 'POST', `${closing}/${closureId}/ack`, ack, 409);
  assert.equal((await call(owner, 'POST', path, {...payload, refund: {...payload.refund,
    refundConfirmed: true, refundMethod: 'dinheiro', refundReference: 'recibo', refundedAmountCents: 4500}})).pendingReason,
  'REFUND_OPEN_CASH_REQUIRED');
  assert.equal((await prisma.product.findUniqueOrThrow({where: {id: product.id}})).stockMil, 3000);
  const completed = {...payload, refund: {...payload.refund, refundConfirmed: true, refundMethod: 'pix',
    refundReference: 'devolucao-confirmada', refundedAmountCents: 4500}};
  await call(cashier, 'POST', path, completed, 403);
  await call(outsider, 'POST', path, completed, 404);
  const replay = await Promise.all([call(owner, 'POST', path, completed), call(owner, 'POST', path, completed)]);
  assert.deepEqual(replay[0], replay[1]);
  assert.equal(replay[0].status, 'canceled');
  assert.equal((await prisma.sale.findUniqueOrThrow({where: {id: sale.id}})).status, 'canceled');
  const events = await prisma.financialEvent.findMany({where: {companyId, saleId: sale.id}});
  assert.deepEqual(events.map(event => event.eventType).sort(), ['financial_refund_pending', 'sale_cancellation', 'sale_payment', 'sale_refund']);
  assert.equal(await prisma.cashEvent.count({where: {companyId, eventType: 'sale_refund'}}), 0);
  const closed = await call(cashier, 'POST', `${closing}/${closureId}/ack`, ack);
  assert.equal(closed.session.status, 'CLOSED');
  assert.deepEqual(closed.session.financialConflicts, []);
  assert.equal((await prisma.product.findUniqueOrThrow({where: {id: product.id}})).stockMil, 4000);
  assert.equal(await prisma.inventoryMovement.count({where: {companyId, productId: product.id, type: 'SALE_RETURN'}}), 1);
});

test('cancelamento conciliado serializa com recebimento e preserva o resultado escolhido', async () => {
  const f = await financialFixture();
  const cancel = `/app/cash/fiado-sales/${f.saleUuid}/cancel`;
  const input = {requestId: randomUUID(), reason: 'Cancelamento confirmado pelo proprietário'};
  const payment = f.receipt(7000);
  const sendCancel = () => fetch(`${base}${cancel}`, {method: 'POST',
    headers: {Authorization: `Bearer ${f.owner.token}`, 'X-Client-Instance-Id': f.owner.client,
      'Content-Type': 'application/json'}, body: JSON.stringify(input)});
  const [result, pushed] = await Promise.all([sendCancel(), f.push(payment)]);
  if (result.status === 200) {
    assert.equal(pushed.conflicts[0].code, 'FIADO_SALE_INVALID');
    assert.deepEqual(await call(f.owner, 'POST', cancel, input), await result.json());
    const pull = await call(f.operator, 'GET', '/sync/pull?sinceVersion=0&features=pdv');
    assert.equal(pull.changes.find((event: any) => event.entity === 'fiadoSaleCancellation').projection.status, 'canceled');
  } else {
    assert.equal(result.status, 409);
    assert.equal(pushed.accepted.length, 1);
    await call(f.owner, 'POST', cancel, input, 409);
  }
  const materialized = await prisma.fiadoPayment.count({where: {companyId: f.companyId}});
  const cancellations = await prisma.financialEvent.count({where: {companyId: f.companyId, eventType: 'fiado_sale_cancellation'}});
  assert.equal(materialized + cancellations, 1);

  const unpaid = await financialFixture();
  const unpaidPath = `/app/cash/fiado-sales/${unpaid.saleUuid}/cancel`;
  const first = await call(unpaid.owner, 'POST', unpaidPath, input);
  assert.deepEqual(await call(unpaid.owner, 'POST', unpaidPath, input), first);
  assert.equal((await unpaid.push(unpaid.receipt(7000))).conflicts[0].code, 'FIADO_SALE_INVALID');
  const applied = await call(unpaid.operator, 'GET', '/sync/pull?sinceVersion=0&features=pdv');
  assert.ok(applied.changes.find((event: any) => event.entity === 'fiadoSaleCancellation')?.projection.fiadoCancellation);
});

for (const used of [0, 4000, 7000]) {
  test(`haver autorizado com consumo de ${used} centavos conserva lançamentos`, async () => {
    const f = await financialFixture();
    const account = await prisma.customerCreditAccount.create({data: {companyId: f.companyId,
      customerLocalUuid: f.customer.localUuid, state: 'ACTIVE', revision: 1, initializedAt: new Date()}});
    const entry = (kind: string, deltaCents: number, before: number, revision: number) =>
      ({companyId: f.companyId, accountId: account.id, operationId: randomUUID(), kind, deltaCents,
        balanceBeforeCents: before, balanceAfterCents: before + deltaCents, accountRevision: revision,
        actorUserId: f.owner.userId, deviceId: f.owner.client});
    await prisma.customerCreditEntry.create({data: entry('OPENING', 0, 0, 1)});
    assert.equal((await f.push(f.receipt(7000))).accepted.length, 1);
    assert.equal((await f.push(f.receipt(7000))).conflicts.length, 1);
    const conflict = (await call(f.owner, 'GET', '/app/cash/fiado-conflicts')).items[0];
    const path = `/app/cash/fiado-conflicts/${conflict.id}`;
    const input = {requestId: randomUUID(), decision: 'CREDIT_AUTHORIZED', reason: 'Cliente autorizou destinação do Pix',
      evidenceReference: 'extrato-confirmado', consentReference: 'aceite-cliente', receivedAmountCents: 7000,
      fundsConfirmedInSourceCash: true};
    const [first, replay] = await Promise.all([call(f.owner, 'POST', `${path}/resolve`, input),
      call(f.owner, 'POST', `${path}/resolve`, input)]);
    assert.equal(first.resolvedAt, replay.resolvedAt);
    assert.equal(first.sale.confirmedOpenCents, 3000);
    assert.equal((await prisma.customerCreditAccount.findUniqueOrThrow({where: {id: account.id}})).balanceCents, 7000);
    if (used) await prisma.$transaction([
      prisma.customerCreditEntry.create({data: entry('SALE_CONSUMPTION', -used, 7000, 3)}),
      prisma.customerCreditAccount.update({where: {id: account.id}, data: {balanceCents: 7000 - used, revision: 3}}),
    ]);
    const reversal = {requestId: randomUUID(), reason: 'Devolução comprovada antes de uso',
      refundReference: 'devolvido-pix', refundConfirmed: true};
    const response = await call(f.owner, 'POST', `${path}/reverse-credit`, reversal, used ? 409 : 200);
    if (used) assert.equal(response.error.code, 'CREDIT_POSSIBLY_CONSUMED');
    else assert.deepEqual(await call(f.owner, 'POST', `${path}/reverse-credit`, reversal), response);
    assert.equal((await prisma.customerCreditAccount.findUniqueOrThrow({where: {id: account.id}})).balanceCents, used ? 7000 - used : 0);
    assert.equal(await prisma.customerCreditEntry.count({where: {companyId: f.companyId}}), 3);
    assert.equal(await prisma.fiadoPayment.count({where: {companyId: f.companyId}}), 1);
  });
}

test('pagamento de custo confirma despesa e movimento juntos, com reenvio após fechamento', async () => {
  const owner = await withSession(await actor());
  const companyId = owner.companyId;
  const create = async (amountCents: number) => await prisma.cost.create({data: {companyId,
    localUuid: randomUUID(), description: 'Custo de teste', type: 'variable', amountCents, referenceDate: new Date()}});
  const absent = await create(1);
  const input = {paidAt: new Date().toISOString(), paymentMethod: 'cash', registerInCash: true};
  const failed = await call(owner, 'POST', `/costs/${absent.id}/pay`, input, 409);
  assert.equal(failed.error.code, 'COST_CASH_SESSION_REQUIRED');
  assert.equal((await prisma.cost.findUniqueOrThrow({where: {id: absent.id}})).status, 'pending');
  const workspace = await call(owner, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 1000});
  const expenses = [await create(125), await create(250)];
  const post = (index: number, paidAt: string) => call(owner, 'POST', `/costs/${expenses[index].id}/pay`, {
    ...input, paidAt, paymentMethod: index === 0 ? 'cash' : 'pix',
  });
  const paidAt = new Date().toISOString();
  await Promise.all([post(0, paidAt), post(0, paidAt), post(1, paidAt)]);
  const cash = (await call(owner, 'GET', '/app/cash/workspace')).session;
  assert.equal(cash.expectedBalanceCents, 875);
  assert.equal(cash.confirmedMovementUuids.length, 2);
  assert.equal(await prisma.cashEvent.count({where: {companyId, referenceType: 'custo'}}), 2);
  const requestId = randomUUID();
  const path = `/app/cash/sessions/${workspace.session.uuid}/closure-requests`;
  const requested = await call(owner, 'POST', path, {requestId, expectedRevision: cash.revision,
    countedBalanceCents: 875, localExpectedBalanceCents: 875});
  const closed = await call(owner, 'POST', `${path}/${requestId}/ack`, {generation: requested.session.closureRequest.generation,
    revision: cash.revision, drained: true});
  assert.equal(closed.session.status, 'CLOSED');
  await post(0, paidAt);
  assert.deepEqual((await call(owner, 'GET', '/app/cash/workspace')).session.closingDetails, closed.session.closingDetails);
});

test('histórico legado conserva as próprias contagens e sinaliza origem incompleta', async () => {
  const owner = await withSession(await actor());
  const external = await withSession(await actor());
  const companyId = owner.companyId;
  const historical = await prisma.cashSession.create({data: {companyId, localUuid: randomUUID(),
    status: 'closed', workspaceVersion: 1, openedAt: new Date(), closedAt: new Date(), openingBalanceCents: 500,
    expectedBalanceCents: 2990, closingBalanceCents: 2970}});
  const incomplete = await prisma.cashSession.create({data: {companyId, localUuid: randomUUID(),
    status: 'open', workspaceVersion: 2, openingBalanceCents: 9000}});
  const route = (id: string) => `/owner/reports/cash-sessions/${id}`;
  const history = await call(owner, 'GET', route(historical.id));
  assert.equal(history.legacyRecovery.status, 'HISTORICAL_CLOSURE_PRESERVED');
  assert.equal(history.legacyRecovery.originalCloseRecorded, true);
  const pending = await call(owner, 'GET', route(incomplete.id));
  assert.equal(pending.legacyRecovery.status, 'ADMINISTRATIVE_REVIEW_REQUIRED');
  assert.equal(pending.legacyRecovery.knownOrigin, false);
  await call(external, 'GET', route(incomplete.id), undefined, 404);
  const active = await call(owner, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 150});
  assert.equal(active.session.expectedBalanceCents, 150);
  assert.equal((await prisma.cashSession.findUniqueOrThrow({where: {id: historical.id}})).closingBalanceCents, 2970);
});

test('pagamento de compra vincula a saída comprovada em sua empresa uma vez', async () => {
  const f = await financialFixture();
  const supplier = await prisma.supplier.create({data: {companyId: f.companyId, name: 'Fornecedor', localUuid: randomUUID()}});
  const purchase = await prisma.purchase.create({data: {companyId: f.companyId, supplierId: supplier.id,
    localUuid: randomUUID(), status: 'paid', purchasedAt: new Date(),
    subtotalCents: 1000, finalAmountCents: 1000, pendingAmountCents: 0}});
  const payment = await prisma.purchasePayment.create({data: {purchaseId: purchase.id, localUuid: randomUUID(),
    amountCents: 1000, paymentMethod: 'pix', paidAt: new Date()}});
  const createMovement = () => {
    const uuid = randomUUID();
    return {eventId: uuid, feature: 'pdv', entity: 'cashMovement', operation: 'create',
      entityLocalId: uuid, occurredAt: f.now, payload: {uuid, cashSessionUuid: f.workspace.session.uuid,
      type: 'sangria', amountCents: -1000, paymentMethod: 'pix',
      expenseOrigin: {version: 1, kind: 'purchase', purchaseUuid: purchase.localUuid, paymentUuid: payment.localUuid}}};
  };
  const event = createMovement();
  assert.equal((await f.push(event)).accepted.length, 1);
  assert.equal((await f.push(event)).duplicates.length, 1);
  assert.equal((await f.push(createMovement())).conflicts[0].code, 'CASH_EXPENSE_ALREADY_POSTED');
  const saved = await prisma.cashEvent.findFirstOrThrow({where: {companyId: f.companyId, referenceType: 'purchasePayment'}});
  assert.equal(saved.referenceId, payment.id);
  assert.equal(saved.amountCents, -1000);
  assert.equal((await call(f.operator, 'GET', '/app/cash/workspace')).session.expectedBalanceCents, 0);
});

test('haver no checkout protege concorrência e reverte a utilização no cancelamento', async () => {
  const owner = await withSession(await actor());
  const first = await withSession(await actor(owner.companyId, 'CASHIER'));
  const second = await withSession(await actor(owner.companyId, 'CASHIER'));
  const companyId = owner.companyId;
  const customer = await prisma.customer.create({data: {companyId, localUuid: randomUUID(), name: 'Cliente com haver'}});
  const account = await prisma.customerCreditAccount.create({data: {
    companyId, customerLocalUuid: customer.localUuid, state: 'ACTIVE', initializedAt: new Date(), revision: 1, balanceCents: 10000,
  }});
  await prisma.customerCreditEntry.create({data: {companyId, accountId: account.id, operationId: randomUUID(),
    kind: 'OPENING', accountRevision: 1, balanceBeforeCents: 0, balanceAfterCents: 10000,
    deltaCents: 10000, actorUserId: owner.userId, deviceId: owner.client}});
  const now = new Date().toISOString();
  const sale = (number: string) => {
    const uuid = randomUUID();
    return {eventId: randomUUID(), feature: 'pdv', entity: 'sale', operation: 'create',
      entityLocalId: uuid, occurredAt: now, payload: {uuid, saleType:'vista', paymentMethod:'pix', customerUuid:customer.localUuid,
        receiptNumber: number, soldAt: now, finalCents: 7000, creditUsedCents: 7000, creditGeneratedCents: 0,
        immediateReceivedCents: 0, creditLedger:{version:1, generationAuthorized:false}}};
  };
  const events = [sale('C-1'), sale('C-2')];
  const push = (who: Actor, event: Record<string, unknown>) =>
    call(who, 'POST', '/sync/push', {protocolVersion: 2, events: [event]}, 202);
  const results = await Promise.all([push(first, events[0]), push(second, events[1])]);
  const index = results.findIndex(result => result.accepted.length === 1);
  assert.ok(index >= 0);
  assert.equal(results[1-index].conflicts[0].code, 'SALE_CREDIT_BALANCE_UNAVAILABLE');
  assert.equal((await push(index === 0 ? first : second, events[index])).duplicates.length, 1);
  const balance = async () => (await prisma.customerCreditAccount.findUniqueOrThrow({where: {id:account.id}})).balanceCents;
  assert.equal(await balance(), 3000);
  const snapshot = await call(owner, 'GET', '/app/snapshot?features=customers');
  const projected = (snapshot.features.customers?.items ?? snapshot.features.find((item: any) => item.feature === 'customers').items)[0];
  assert.equal(projected.centralCredit.balanceCents, 3000);
  assert.deepEqual(projected.centralCredit.appliedSaleUuids, [events[index].entityLocalId]);
  const cancellation = {disposition:{kind:'NO_STOCK_RETURN', evidenceReference:'venda-sem-baixa'},
    refund:{requestId:randomUUID(),reason:'Cancelamento com devolução somente de haver',refundConfirmed:false}};
  const path = `/app/cash/sales/${events[index].entityLocalId}/cancel`;
  const result = await call(owner, 'POST', path, cancellation);
  assert.equal(result.status, 'canceled');
  assert.deepEqual(await call(owner, 'POST', path, cancellation), result);
  assert.equal(await balance(), 10000);

  const workspace = await call(first, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 0});
  const closePath = `/app/cash/sessions/${workspace.session.uuid}/closure-requests`;
  const closureId = randomUUID();
  const pendingClosure = (await call(first, 'POST', closePath, {requestId: closureId,
    expectedRevision: workspace.session.revision, countedBalanceCents: 0, localExpectedBalanceCents: 0})).session.closureRequest;
  const generated = sale('C-3');
  generated.occurredAt = new Date().toISOString();
  Object.assign(generated.payload, {soldAt: generated.occurredAt, creditUsedCents: 0, creditGeneratedCents: 1200,
    immediateReceivedCents: 8200, paymentMethod: 'dinheiro', cashSessionUuid: workspace.session.uuid, cashWorkspaceVersion: 3,
    creditLedger: {version: 1, generationAuthorized: true, paymentUuid: randomUUID()}});
  assert.equal((await push(first, generated)).accepted.length, 1);
  assert.equal((await push(first, generated)).duplicates.length, 1);
  const changedIdentity = {...generated, eventId: randomUUID(), payload: {...generated.payload,
    creditLedger:{version:1, generationAuthorized:true, paymentUuid:randomUUID()}}};
  assert.equal((await push(first, changedIdentity)).conflicts[0].code, 'SALE_CREDIT_IDENTITY_CONFLICT');
  assert.equal(await balance(), 11200);
  const changed = (await call(first, 'GET', '/app/cash/workspace')).session;
  assert.equal(changed.expectedBalanceCents, 8200);
  assert.equal(changed.status, 'REVIEW_REQUIRED');
  await call(first, 'POST', `${closePath}/${closureId}/ack`, {generation: pendingClosure.generation,
    revision: pendingClosure.revision, drained: true}, 409);
});

test('dois SQLite de checkout offline consomem haver contra o mesmo PostgreSQL', {
  skip: process.env.TATUZIN_RUN_CROSS_STACK !== 'true', timeout: 180_000,
}, async () => {
  const owner = await withSession(await actor());
  const companyId = owner.companyId;
  const a = await withSession(await actor(companyId, 'CASHIER'));
  const b = await withSession(await actor(companyId, 'CASHIER'));
  const workspace = (who: Actor) => call(who, 'POST', '/app/cash/sessions/open', {requestId: randomUUID(), openingBalanceCents: 0});
  const customer = await prisma.customer.create({data: {companyId, localUuid: randomUUID(), name: 'Cliente offline'}});
  await call(owner, 'POST', `/app/customers/${customer.localUuid}/central-credit/open`, {
    operationId: randomUUID(), openingBalanceCents: 10000, reason: 'Haver de abertura comprovado', evidenceReference: 'extrato inicial',
  });
  const product = await prisma.product.create({data: {companyId, localUuid: randomUUID(), name: 'Produto com haver',
    salePriceCents: 7000, stockMil: 10000}});
  const openedA = await workspace(a), openedB = await workspace(b);
  assert.ok(process.env.FLUTTER_BIN);
  await runFlutterFixture(process.env.FLUTTER_BIN, 'test/fiado_concurrent_sync_test.dart', {
    base, ledgerCheckout: true, devices: [{...a, workspace: openedA}, {...b, workspace: openedB}],
  });
  assert.equal(await prisma.sale.count({where: {companyId, creditUsedCents: 7000}}), 1);
  assert.equal(await prisma.customerCreditEntry.count({where: {companyId, kind: 'SALE_CONSUMPTION'}}), 1);
  const account = await prisma.customerCreditAccount.findFirstOrThrow({where: {companyId}});
  assert.equal(account.balanceCents, 3000);
  assert.equal((await prisma.product.findUniqueOrThrow({where: {id: product.id}})).stockMil, 9000);
});

test('ajustes de caixa, dívida e haver usam trilhas e permissões distintas', async () => {
  const f = await financialFixture();
  const path = '/app/cash/financial-adjustments';
  const ctx = {reason: 'Correção verificada no extrato', evidenceReference: 'relatorio-1'};
  const cash = {...ctx, requestId: randomUUID(), kind: 'cash', targetUuid: f.workspace.session.uuid, deltaCents: 1234};
  await call(f.operator, 'POST', path, cash, 403);
  const replay = await Promise.all([call(f.owner, 'POST', path, cash), call(f.owner, 'POST', path, cash)]);
  assert.deepEqual(replay[0], replay[1]);
  assert.equal((await call(f.operator, 'GET', '/app/cash/workspace')).session.expectedBalanceCents, 1234);
  const note = await prisma.fiadoNote.findFirstOrThrow({where:{companyId: f.companyId}});
  const debt = {...ctx, requestId: randomUUID(), kind: 'debt', targetUuid: note.localUuid, deltaCents: -500};
  await call(f.otherTenant, 'POST', path, debt, 404);
  await call(f.owner, 'POST', path, debt);
  await call(f.owner, 'POST', path, {...debt, deltaCents: -501}, 409);
  const pulled = await call(f.operator, 'GET', '/sync/pull?sinceVersion=0&features=pdv');
  assert.equal(pulled.changes.find((item: any) => item.entity === 'fiadoDebtAdjustment').projection.confirmedOpenCents, 9500);
  const credit = {...ctx, requestId: randomUUID(), kind: 'credit', targetUuid: f.customer.localUuid, deltaCents: 500};
  await call(f.owner, 'POST', path, credit, 409);
  const account = await prisma.customerCreditAccount.create({data:{
    companyId:f.companyId, customerLocalUuid:f.customer.localUuid, state:'ACTIVE', initializedAt:new Date(), revision:1,
  }});
  await call(f.owner, 'POST', path, credit);
  await call(f.owner, 'POST', path, {...credit, requestId:randomUUID(), deltaCents:-501}, 409);
  assert.equal((await prisma.customerCreditAccount.findUniqueOrThrow({where:{id:account.id}})).balanceCents, 500);
});

test('recuperação e fechamento excepcional de caixa legado preservam a autoria desconhecida', async () => {
  const f = await financialFixture();
  const session = await prisma.cashSession.create({data:{companyId:f.companyId, status:'open', localUuid:randomUUID(),
    userId:f.operator.userId, workspaceVersion:2, openingBalanceCents:200, expectedBalanceCents:215}});
  const path = `/app/cash/legacy-sessions/${session.localUuid}/review`;
  const input = {requestId:randomUUID(), decision:'CLOSED_WITH_PENDING_RECONCILIATION', countedBalanceCents:190,
    reason:'Contagem conferida no arquivo do aparelho', evidenceReference:'arquivo-legado-1'};
  await call(f.operator,'POST',path,input,403);
  await call(f.otherTenant,'POST',path,input,404);
  const result = await call(f.owner,'POST',path,input);
  assert.deepEqual(await call(f.owner,'POST',path,input),result);
  assert.equal(result.audit.originalUserId, null);
  const updated = await prisma.cashSession.findUniqueOrThrow({where:{id: session.id}});
  assert.equal(updated.status,'closed');
  assert.equal(updated.openingBalanceCents,200);
  assert.equal(updated.expectedBalanceCents,215);
  assert.equal(updated.closingBalanceCents,null);
  const snapshot = await call(f.operator, 'GET', '/app/snapshot?features=cash_sessions');
  const recovered = snapshot.features.cash_sessions.items.find((item: any) => item.localUuid === session.localUuid);
  assert.equal(recovered.closedWithLegacyRecovery, true);
  await call(f.owner,'POST',path,{...input,requestId:randomUUID()},409);
  const event = {eventId:randomUUID(), feature:'pdv', entity:'cashSession', operation:'update',
    entityLocalId:session.localUuid, occurredAt:f.now, payload:{uuid:session.localUuid, status:'closed',
      closingBalanceCents:9999, closedAt:f.now}};
  assert.equal((await f.push(event)).conflicts[0].code, 'CASH_SESSION_CLOSURE_IMMUTABLE');
  assert.equal((await prisma.cashSession.findUniqueOrThrow({where:{id:session.id}})).closingBalanceCents, null);
});

test('caixa legado atribui origem apenas ao dispositivo autenticado do evento de abertura', async () => {
  const owner = await withSession(await actor());
  const operator = await withSession(await actor(owner.companyId, 'CASHIER'));
  const uuid = randomUUID();
  const occurredAt = new Date().toISOString();
  const event = {eventId:randomUUID(), feature:'pdv', entity:'cashSession', operation:'create', entityLocalId:uuid,
    occurredAt, payload:{uuid, status:'open', openedAt:occurredAt, openingBalanceCents:500,
      userId:owner.userId, deviceId:owner.client,
      legacyExceptionalClosure:{originalUserId:owner.userId, originalDeviceId:owner.client}}};
  const pushed = await call(operator,'POST','/sync/push',{protocolVersion:2,events:[event]},202);
  assert.equal(pushed.accepted.length,1);
  const session = await prisma.cashSession.findUniqueOrThrow({where:{companyId_localUuid:{companyId:owner.companyId,localUuid:uuid}}});
  const view = await call(owner,'GET',`/owner/reports/cash-sessions/${session.id}`);
  assert.equal(view.legacyRecovery.status, 'ADMINISTRATIVE_REVIEW_REQUIRED');
  assert.equal(view.legacyRecovery.knownOrigin, false);
  const reviewed = await call(owner,'POST',`/app/cash/legacy-sessions/${uuid}/review`,{
    requestId:randomUUID(),decision:'REVIEWED',reason:'Eventos e contagem da abertura conferidos',evidenceReference:'ata-21',
  });
  const device = await prisma.companyDevice.findFirstOrThrow({where:{companyId:owner.companyId,clientInstanceId:operator.client}});
  assert.equal(reviewed.audit.originalUserId,operator.userId);
  assert.equal(reviewed.audit.originalDeviceId,device.id);
  assert.equal((await call(owner,'GET',`/owner/reports/cash-sessions/${session.id}`)).legacyRecovery.knownOrigin,true);
});

test('fila de despesas reenviada aplica pagamento e saída juntos após a dependência', async () => {
  const owner = await withSession(await actor());
  const companyId = owner.companyId;
  const cash = await call(owner,'POST','/app/cash/sessions/open',{requestId:randomUUID(),openingBalanceCents:8000});
  const occurredAt = new Date().toISOString();
  const expense = (expenseOrigin: Record<string,unknown>) => {
    const uuid = randomUUID();
    return {eventId:uuid, feature:'pdv', entity:'cashExpensePayment', operation:'create', entityLocalId:uuid, occurredAt,
      payload:{uuid, cashSessionUuid:cash.session.uuid, amountCents:-500, paymentMethod:'dinheiro', expenseOrigin}};
  };
  const push = (event: Record<string,unknown>) => call(owner,'POST','/sync/push',{protocolVersion:2,events:[event]},202);
  const costUuid = randomUUID();
  const first = expense({version:1,kind:'cost',costUuid});
  assert.equal((await push(first)).pending.length,1);
  assert.equal(await prisma.cashEvent.count({where:{companyId}}),0);
  const cost = await prisma.cost.create({data:{companyId,localUuid:costUuid,description:'Custo',type:'fixed',referenceDate:new Date(),amountCents:500}});
  assert.equal((await push(first)).accepted.length,1);
  assert.equal((await push(first)).duplicates.length,1);
  assert.equal((await prisma.cost.findUniqueOrThrow({where:{id:cost.id}})).status,'paid');

  const supplier = await prisma.supplier.create({data:{companyId,localUuid:randomUUID(),name:'Fornecedor'}});
  const purchase = await prisma.purchase.create({data:{companyId,supplierId:supplier.id,localUuid:randomUUID(),
    status:'pendente',subtotalCents:500,finalAmountCents:500,pendingAmountCents:500,purchasedAt:new Date()}});
  const pivot = {version:1,kind:'purchase',purchaseUuid:purchase.localUuid};
  const one = expense({...pivot,paymentUuid:randomUUID()});
  const two = expense({...pivot,paymentUuid:randomUUID()});
  const batch = await Promise.all([push(one),push(two)]);
  assert.equal(batch.reduce((sum,result) => sum+result.accepted.length,0),1);
  assert.equal(batch.reduce((sum,result) => sum+result.conflicts.length,0),1);
  assert.equal(await prisma.purchasePayment.count({where:{purchaseId:purchase.id}}),1);
  assert.equal((await prisma.purchase.findUniqueOrThrow({where:{id:purchase.id}})).pendingAmountCents,0);
  assert.equal((await call(owner,'GET','/app/cash/workspace')).session.expectedBalanceCents,7000);
});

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
  await call(first,'POST','/app/cash/sessions/open',{requestId:'1795823020227332-4ffdb663',openingBalanceCents:5005},422);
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
