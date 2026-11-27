import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
import {before,beforeEach,after,test} from 'node:test';
import {prisma} from '../../database/prisma';
import type {AppContext} from '../app/app-context.types';
import {CashWorkspaceService} from './cash-workspace.service';
import {SyncMaterializerService} from '../sync/materializers/sync-materializer.service';
import {PaymentMaterializer} from '../sync/materializers/payment.materializer';
import {FinancialEventsService} from '../financial-events/financial-events.service';
const database=new URL(process.env.DATABASE_URL??'postgresql://invalid/invalid');
if(database.hostname!=='127.0.0.1'||database.port!=='55442'||database.pathname!=='/tatuzin_cash_test')throw new Error('V3 Cash tests require explicit disposable DB55442');
const service=new CashWorkspaceService();const materializer=new SyncMaterializerService();
let companyId:string;let userId:string;let otherId:string;let a:AppContext;let b:AppContext;let c:AppContext;let other:AppContext;
before(async()=>{
 const suffix=randomUUID();const company=await prisma.company.create({data:{name:'V3 Cash test',legalName:'V3 test',slug:`v3-${suffix}`}});companyId=company.id;
 const users=await Promise.all([0,1].map(n=>prisma.user.create({data:{name:`Employee ${n}`,email:`v3-${suffix}-${n}@test.invalid`,passwordHash:'test-only'}})));userId=users[0].id;otherId=users[1].id;
 const devices=await Promise.all([0,1,2,3].map(n=>prisma.companyDevice.create({data:{companyId,userId:n===3?otherId:userId,clientInstanceId:`v3-${suffix}-${n}`,status:'ACTIVE',deviceLabel:`Device ${n}`}})));
 const ctx=(n:number,user:string)=>({company:{id:companyId},user:{id:user,name:`Employee ${user}`},membership:{role:'OWNER',permissions:['*']},device:{id:devices[n].id}}) as AppContext;
 a=ctx(0,userId);b=ctx(1,userId);c=ctx(2,userId);other=ctx(3,otherId);
});
beforeEach(async()=>{await prisma.cashSession.deleteMany({where:{companyId}});await prisma.company.update({where:{id:companyId},data:{cashBlindClosureEnabled:false,cashPolicyRevision:0}});});
after(async()=>{await prisma.company.deleteMany({where:{id:companyId}});await prisma.user.deleteMany({where:{id:{in:[userId,otherId]}}});await prisma.$disconnect();});
async function open(context=a,count=1000){return (await service.open(context,{requestId:randomUUID(),openingBalanceCents:count})).session!;}
async function push(context:AppContext,uuid:string,entity:string,payload:Record<string,unknown>,localUuid=randomUUID()){
 const eventId=randomUUID(), occurredAt=new Date().toISOString();
 const enriched={cashWorkspaceVersion:3,cashSessionUuid:uuid,uuid:entity==='cashSession'?uuid:localUuid,...payload};
 const result=await prisma.$transaction(tx=>materializer.materialize({tx,context,event:{eventId,entity,operation:'create',entityLocalId:localUuid,occurredAt},payload:enriched} as any));
 // The sync service persists accepted sale events after materialization. This
 // fixture records that origin for the materializer-level integration tests.
 if(entity==='sale' && result.outcome==='accepted') await prisma.syncEvent.create({data:{companyId:context.company.id,userId:context.user.id,deviceId:context.device.id,eventId,feature:'pdv',entity,operation:'create',entityLocalId:localUuid,entityServerId:result.entityServerId,occurredAt:new Date(occurredAt),payload:enriched,status:'ACCEPTED'}});
 return result;
}
async function fiadoSale(){
 const customer=await prisma.customer.create({data:{companyId,localUuid:randomUUID(),name:'Cliente de fiado'}});
 return prisma.sale.create({data:{companyId,customerId:customer.id,localUuid:randomUUID(),paymentType:'fiado',paymentMethod:'fiado',status:'active',totalAmountCents:1000,totalCostCents:0,soldAt:new Date()}});
}
async function pushFiado(sessionUuid:string,saleUuid:string,method:string,amount:number,id=randomUUID(),cashId=randomUUID()){
 return push(a,sessionUuid,'fiadoReceipt',{paymentUuid:id,saleUuid,cashMovementUuid:cashId,amountCents:amount,appliedCents:amount,creditGeneratedCents:0,paymentMethod:method},id);
}
// Closure tests seed an already verified payment, then exercise only the cash
// movement and closure protocol. The end-to-end sale test below uses the real
// sale and payment materializers instead.
async function pushVerifiedSaleMovement(context:AppContext,uuid:string,payload:Record<string,unknown>,localUuid=randomUUID()) {
 const session=await prisma.cashSession.findUniqueOrThrow({where:{companyId_localUuid:{companyId:context.company.id,localUuid:uuid}}});
 const existing=await prisma.financialEvent.findUnique({where:{companyId_localUuid:{companyId:context.company.id,localUuid}}});
 if(!existing){
  const amount=Number(payload.amountCents), method=String(payload.paymentMethod);
  const sale=await prisma.sale.create({data:{companyId:context.company.id,cashSessionId:session.id,sellerUserId:context.user.id,localUuid:randomUUID(),paymentType:'vista',paymentMethod:method,totalAmountCents:amount,totalCostCents:0,soldAt:new Date()}});
  await prisma.financialEvent.create({data:{companyId:context.company.id,saleId:sale.id,localUuid,eventType:'sale_payment',amountCents:amount,paymentType:method,createdAt:new Date(),metadata:{cashMovementProof:{version:1,actorUserId:context.user.id,companyId:context.company.id,sessionId:session.id,movementUuid:localUuid}}}});
 }
 return push(context,uuid,'cashMovement',payload,localUuid);
}
const ack=(context:AppContext,session:any)=>service.acknowledge(context,session.uuid,session.closureRequest.requestId,{generation:session.closureRequest.generation,revision:session.closureRequest.revision,drained:true});

test('one employee cash across concurrent devices, first float only, retry no duplicate participant',async()=>{
 const requestId=randomUUID();const first=await service.open(a,{requestId,openingBalanceCents:1000});
 const replay=await service.open(a,{requestId,openingBalanceCents:1000});assert.equal(replay.session!.id,first.session!.id);
 await assert.rejects(service.open(a,{requestId,openingBalanceCents:2000}),{code:'CASH_REQUEST_CONFLICT'});
 const joined=await service.open(b,{requestId:randomUUID(),openingBalanceCents:9999});assert.equal(joined.session!.id,first.session!.id);assert.equal(joined.session!.openingBalanceCents,1000);assert.equal(joined.session!.participants.length,2);
 assert.equal((await service.join(b,first.session!.uuid,{requestId:randomUUID()})).session!.participants.length,2);
 const independent=await open(other,200);assert.notEqual(independent.id,first.session!.id);
 const report=await service.ownerWorkspace(a);assert.equal(report.employees.length,2);assert.equal(report.summary.totalExpectedBalanceCents,1200);
});
test('retrying an opening that joined a session still returns that session after close and reopen', async () => {
 const first = await open();
 const joiningRequest = {requestId: randomUUID(), openingBalanceCents: 5000};
 const joined = await service.open(b, joiningRequest);
 assert.equal(joined.session!.uuid, first.uuid);
 assert.equal(joined.joinedExisting, true);
 const pending = (await service.requestClosure(a, first.uuid, {
  requestId: randomUUID(), expectedRevision: joined.session!.revision,
  countedBalanceCents: 1000, localExpectedBalanceCents: 1000,
 })).session!;
 await ack(a, pending);
 assert.equal((await ack(b, pending)).session!.status, 'CLOSED');
 const next = await open(a, 2000);
 const replay = await service.open(b, joiningRequest);
 assert.equal(replay.session!.uuid, first.uuid);
 assert.equal(replay.session!.status, 'CLOSED');
 assert.equal((await service.get(a)).session!.uuid, next.uuid);
 assert.equal((await service.get(a, {localUuid: first.uuid})).session!.status, 'CLOSED');
 assert.equal((await service.get(other, {localUuid: first.uuid})).session, null);
 await assert.rejects(service.open(b, {...joiningRequest, openingBalanceCents: 1}), {code: 'CASH_REQUEST_CONFLICT'});
});
test('participant and trusted employee/tenant gates apply to all V3 writes; no client total overwrite',async()=>{
 const session=await open();
 assert.equal((await push(c,session.uuid,'cashMovement',{amountCents:100,eventType:'venda',paymentMethod:'dinheiro'})).outcome,'rejected');
 assert.equal((await push(other,session.uuid,'cashMovement',{amountCents:100,eventType:'venda',paymentMethod:'dinheiro'})).outcome,'rejected');
 await assert.rejects(service.join(other,session.uuid,{requestId:randomUUID()}),{code:'CASH_WORKSPACE_ACTOR_MISMATCH'});
 await assert.rejects(service.join({...a,company:{...a.company,id:randomUUID()}},session.uuid,{requestId:randomUUID()}),{code:'CASH_WORKSPACE_NOT_FOUND'});
 assert.equal((await push(a,session.uuid,'cashSession',{openingBalanceCents:99999,status:'open'})).outcome,'duplicate');
 assert.equal((await service.get(a)).session!.openingBalanceCents,1000);
 assert.equal((await push(a,session.uuid,'sale',{paymentType:'avista',paymentMethod:'pix',totalAmountCents:500})).outcome,'accepted');
 const sale=await prisma.sale.findFirstOrThrow({where:{cashSessionId:session.id}});
 const payment=await prisma.$transaction(tx=>materializer.materialize({tx,context:other,event:{eventId:randomUUID(),entity:'payment',operation:'create',entityLocalId:randomUUID(),occurredAt:new Date().toISOString()},payload:{saleUuid:sale.localUuid,amountCents:100}} as any));
 assert.equal(payment.outcome,'rejected');
 assert.equal((await service.get(a)).session!.revision,1);
});
test('real signed/positive cash withdrawal payloads and Pix do not duplicate float or invent fiado face value',async()=>{
 const session=await open();
 const sale=await fiadoSale();assert.equal((await pushFiado(session.uuid,sale.localUuid,'dinheiro',60)).outcome,'accepted');
 for(const data of [{eventType:'venda',amountCents:100,paymentMethod:'dinheiro'},{eventType:'venda',amountCents:500,paymentMethod:'pix'},{eventType:'sangria',amountCents:-101,paymentMethod:'dinheiro'},{eventType:'cash_withdrawal',amountCents:30,paymentMethod:'dinheiro'},{eventType:'sangria',amountCents:-200,paymentMethod:'pix'},{eventType:'suprimento',amountCents:50,paymentMethod:'dinheiro'}])assert.equal((await (data.eventType==='venda'?pushVerifiedSaleMovement(a,session.uuid,data):push(a,session.uuid,'cashMovement',data))).outcome,'accepted');
 assert.equal((await service.get(a)).session!.expectedBalanceCents,1079);
});
test('all registered participants ack same revision; late movement invalidates, review/reconfirm then final freeze',async()=>{
 let session=await open();await service.join(b,session.uuid,{requestId:randomUUID()});
 const movementUuid=randomUUID();assert.equal((await pushVerifiedSaleMovement(a,session.uuid,{eventType:'venda',amountCents:100,paymentMethod:'dinheiro'},movementUuid)).outcome,'accepted');
 session=(await service.get(a)).session!;
 session=(await service.requestClosure(a,session.uuid,{requestId:randomUUID(),expectedRevision:session.revision,countedBalanceCents:1100,localExpectedBalanceCents:1100})).session!;
 const originalId=session.closureRequest!.requestId;const originalGeneration=session.closureRequest!.generation;
 assert.equal((await ack(a,session)).session!.status,'PENDING_SYNC');
 assert.equal((await pushVerifiedSaleMovement(b,session.uuid,{eventType:'venda',amountCents:20,paymentMethod:'dinheiro'})).outcome,'accepted');
 const updated=(await service.get(a)).session!;assert.equal(updated.status,'REVIEW_REQUIRED');assert.ok(updated.closureRequest!.generation>originalGeneration);
 await assert.rejects(ack(b,session),{code:'CASH_CLOSURE_GENERATION_CONFLICT'});
 session=(await service.requestClosure(a,session.uuid,{requestId:randomUUID(),expectedRevision:updated.revision,countedBalanceCents:1120,localExpectedBalanceCents:1120,notes:'Conferencia final do aparelho A',denominations:[{valueCents:1000,quantity:1}],coinsCents:120},originalId)).session!;
 assert.equal(session.closingDetails,null);
 assert.equal((await ack(a,session)).session!.status,'PENDING_SYNC');
 session=(await ack(b,session)).session!;assert.equal(session.status,'CLOSED');assert.equal(session.closureRequest!.expectedBalanceCents,1120);
 assert.deepEqual(session.closingDetails,{version:2,sessionUuid:session.uuid,expectedBalanceCents:1120,countedBalanceCents:1120,differenceCents:0,blindClosureEnabled:false,policyRevision:0,notes:'Conferencia final do aparelho A',denominations:[{valueCents:1000,quantity:1}],coinsCents:120});
 assert.deepEqual((await service.get(b)).session!.closingDetails,session.closingDetails);
 const frozen=await prisma.cashSession.findUniqueOrThrow({where:{id:session.id}});
 assert.equal((await pushVerifiedSaleMovement(a,session.uuid,{eventType:'venda',amountCents:100,paymentMethod:'dinheiro'},movementUuid)).outcome,'duplicate');
 assert.equal((await pushVerifiedSaleMovement(a,session.uuid,{eventType:'venda',amountCents:999,paymentMethod:'dinheiro'},movementUuid)).outcome,'rejected');
 assert.equal((await pushVerifiedSaleMovement(a,session.uuid,{eventType:'venda',amountCents:999,paymentMethod:'dinheiro'})).outcome,'rejected');
 assert.equal((await push(a,session.uuid,'cashSession',{status:'closed',expectedBalanceCents:99999})).outcome,'rejected');
 assert.deepEqual((await prisma.cashSession.findUniqueOrThrow({where:{id:session.id}})).payload,frozen.payload);
 assert.equal((await ack(b,session)).session!.status,'CLOSED');
 const next=await open(a,5);assert.notEqual(next.id,session.id);assert.equal(next.openingBalanceCents,5);
});
test('blind request omits expected without oracle, read manager sees it; final count only after drain',async()=>{
 await prisma.company.update({where:{id:companyId},data:{cashBlindClosureEnabled:true,cashPolicyRevision:1}});
 let session=await open();assert.equal(session.expectedBalanceCents,null);
 const input={requestId:randomUUID(),expectedRevision:session.revision,countedBalanceCents:900,reason:'Contagem cega'};
 session=(await service.requestClosure(a,session.uuid,input)).session!;assert.equal(session.status,'PENDING_SYNC');assert.equal(session.closureRequest!.differenceCents,null);assert.equal(session.closureRequest!.expectedBalanceCents,null);
 const owner=await service.ownerWorkspace({...a,membership:{...a.membership,role:'ADMIN',permissions:['reports.advanced']}});assert.equal(owner.employees[0].expectedBalanceCents,1000);assert.equal(owner.employees[0].canReview,false);
 assert.equal((await service.requestClosure(a,session.uuid,input)).session!.closureRequest!.requestId,input.requestId);
 await assert.rejects(service.requestClosure(a,session.uuid,{...input,countedBalanceCents:1}),{code:'CASH_REQUEST_CONFLICT'});
 session=(await ack(a,session)).session!;assert.equal(session.status,'CLOSED');assert.equal(session.closureRequest!.differenceCents,-100);
});
test('stale offline request becomes review required; new participant invalidates ack generation; legacy remains separate',async()=>{
 let session=await open();const oldRevision=session.revision;
 assert.equal((await pushVerifiedSaleMovement(a,session.uuid,{eventType:'venda',amountCents:10,paymentMethod:'dinheiro'})).outcome,'accepted');
 session=(await service.requestClosure(a,session.uuid,{requestId:randomUUID(),expectedRevision:oldRevision,countedBalanceCents:1000,localExpectedBalanceCents:1000})).session!;assert.equal(session.status,'REVIEW_REQUIRED');
 await assert.rejects(ack(a,session),{code:'CASH_CLOSURE_REVIEW_REQUIRED'});
 const beforeGeneration=session.closureRequest!.generation;await service.join(b,session.uuid,{requestId:randomUUID()});assert.ok((await service.get(a)).session!.closureRequest!.generation>beforeGeneration);
 await prisma.cashSession.create({data:{companyId,userId,localUuid:randomUUID(),status:'open',openingBalanceCents:777}});
 const current=await service.get(a);assert.equal(current.legacySessionsPresent,true);assert.equal(current.session!.openingBalanceCents,1000);assert.equal((await service.ownerWorkspace(a)).summary.legacySessions,1);
});

test('GET does not invent device participation; explicit join proves currentDeviceJoined',async()=>{
 const first=await open();assert.equal(first.currentDeviceJoined,true);
 const remote=(await service.get(c)).session!;assert.equal(remote.uuid,first.uuid);assert.equal(remote.currentDeviceJoined,false);
 const joined=(await service.join(c,first.uuid,{requestId:randomUUID()})).session!;assert.equal(joined.currentDeviceJoined,true);
});
test('owner V3 financial bypass returns409 and action DTO denies; ordinary reports still read real amount',async()=>{
 const {OwnerReportingService}=await import('../owner/owner-reporting.service');const reports=new OwnerReportingService();
 const session=await open();await push(a,session.uuid,'sale',{paymentType:'avista',paymentMethod:'dinheiro',totalAmountCents:500});
 const sale=await prisma.sale.findFirstOrThrow({where:{cashSessionId:session.id}});
 const detail=await reports.getCashSessionDetail(a,session.id);assert.equal(detail.cashWorkspaceVersion,3);assert.equal(detail.canReview,false);assert.equal(detail.sales.items[0].canCancel,false);assert.equal(detail.sales.items[0].canReturn,false);assert.equal(detail.sales.items[0].actionUnavailableReason,'CASH_V3_REFUND_REQUIRES_OPERATOR_APP');
 await assert.rejects(reports.cancelCashSessionSale(a,session.id,sale.id,{reason:'Cancel request'}),{code:'CASH_V3_REFUND_REQUIRES_OPERATOR_APP',statusCode:409});
 await assert.rejects(reports.registerSaleReturn(a,session.id,sale.id,{reason:'Return request',returnToStock:false,items:[]}),{code:'CASH_V3_REFUND_REQUIRES_OPERATOR_APP',statusCode:409});
});
test('shared physical device pending events from another trusted user do not block own closure',async()=>{
 const ownOther={...other,device:a.device};let session=await open(ownOther,200);
 const pending=await prisma.syncEvent.create({data:{companyId,userId,deviceId:a.device.id,eventId:randomUUID(),feature:'caixa',entity:'cashMovement',operation:'create',entityLocalId:randomUUID(),occurredAt:new Date(),payload:{cashEmployeeId:userId},status:'FAILED'}});
 session=(await service.requestClosure(ownOther,session.uuid,{requestId:randomUUID(),expectedRevision:session.revision,countedBalanceCents:200,localExpectedBalanceCents:200})).session!;
 assert.equal((await ack(ownOther,session)).session!.status,'CLOSED');
 assert.equal((await prisma.syncEvent.findUniqueOrThrow({where:{id:pending.id}})).status,'FAILED');
 await prisma.syncEvent.delete({where:{id:pending.id}});
});
test('final acknowledgement races a late write under one session lock; accepted write never disappears behind frozen close',async()=>{
 for(let i=0;i<5;i++){
  await prisma.cashSession.deleteMany({where:{companyId}});
  let session=await open();await service.join(b,session.uuid,{requestId:randomUUID()});
  session=(await service.requestClosure(a,session.uuid,{requestId:randomUUID(),expectedRevision:session.revision,countedBalanceCents:1000,localExpectedBalanceCents:1000})).session!;await ack(a,session);
  const [write,close]=await Promise.allSettled([pushVerifiedSaleMovement(a,session.uuid,{eventType:'venda',amountCents:10,paymentMethod:'dinheiro'}),ack(b,session)]);
  const current=(await service.get(a)).session!;
  assert.equal(write.status,'fulfilled');
  if(write.status==='fulfilled'&&write.value.outcome==='accepted'){assert.equal(current.status,'REVIEW_REQUIRED');assert.equal(current.expectedBalanceCents,1010);assert.equal(close.status,'rejected');}
  else {assert.equal(current.status,'CLOSED');assert.equal(current.expectedBalanceCents,1000);}
 }
});

test('workspace confirmed UUID coverage, expected and revision remain one snapshot while pushes interleave',async()=>{
 const session=await open();
 const snapshots=await Promise.all(Array.from({length:8},async(_,index)=>{
  if(index%2===0)await pushVerifiedSaleMovement(a,session.uuid,{eventType:'venda',amountCents:10,paymentMethod:'dinheiro'});
  return (await service.get(a)).session!;
 }));
 for(const snapshot of snapshots){assert.equal(snapshot.expectedBalanceCents,1000+snapshot.confirmedMovementUuids.length*10);assert.equal(snapshot.revision,snapshot.confirmedMovementUuids.length);}
});
test('own unresolved server events block drained acknowledgement; registered device deletion cannot bypass barrier',async()=>{
 let session=await open();
 const pending=await prisma.syncEvent.create({data:{companyId,userId,deviceId:a.device.id,eventId:randomUUID(),feature:'caixa',entity:'cashMovement',operation:'create',entityLocalId:randomUUID(),occurredAt:new Date(),payload:{cashEmployeeId:userId,cashSessionUuid:session.uuid},status:'FAILED'}});
 session=(await service.requestClosure(a,session.uuid,{requestId:randomUUID(),expectedRevision:session.revision,countedBalanceCents:1000,localExpectedBalanceCents:1000})).session!;
 await assert.rejects(ack(a,session),{code:'CASH_DEVICE_NOT_DRAINED'});
 await prisma.syncEvent.update({where:{id:pending.id},data:{status:'REJECTED'}});
 await assert.rejects(ack(a,session),{code:'CASH_DEVICE_NOT_DRAINED'});
 await assert.rejects(prisma.companyDevice.delete({where:{id:a.device.id}}),{code:'P2003'});
 await prisma.syncEvent.update({where:{id:pending.id},data:{status:'ACCEPTED'}});
 assert.equal((await ack(a,session)).session!.status,'CLOSED');
 await prisma.syncEvent.delete({where:{id:pending.id}});
});

test('recebimentos parciais por três meios integram caixa central e reenvio não duplica',async()=>{
 const session=await open(a,1000);
 const sale=await fiadoSale();
 for(const [method,amount] of [['dinheiro',101],['pix',203],['cartao',307]] as const){
  const uuid=randomUUID(),cashId=randomUUID();
  assert.equal((await pushFiado(session.uuid,sale.localUuid,method,amount,uuid,cashId)).outcome,'accepted');
  assert.equal((await pushFiado(session.uuid,sale.localUuid,method,amount,uuid,cashId)).outcome,'duplicate');
 }
 const events=await prisma.cashEvent.findMany({where:{companyId,cashSessionId:session.id,eventType:'recebimento_fiado'}});
 assert.equal(events.length,3);
 assert.equal(events.reduce((total,event)=>total+event.amountCents,0),611);
 assert.equal((await service.get(a)).session!.expectedBalanceCents,1101);
});

test('vendedor com sales.create registra venda própria sem permissão de sangria',async()=>{
 const session=await open();
 const seller={...a,membership:{...a.membership,role:'OPERATOR',permissions:['sales.create']}};
 const saleUuid=randomUUID(), movementUuid=randomUUID();
 assert.equal((await push(seller,session.uuid,'sale',{paymentType:'avista',paymentMethod:'dinheiro',totalAmountCents:100},saleUuid)).outcome,'accepted');
 const data={eventType:'venda',amountCents:100,paymentMethod:'dinheiro',saleUuid};
 assert.equal((await push(seller,session.uuid,'cashMovement',data,movementUuid)).outcome,'conflict');
 assert.equal((await push(seller,session.uuid,'payment',{saleUuid,localMovementUuid:movementUuid,amountCents:100,paymentMethod:'dinheiro'},movementUuid)).outcome,'accepted');
 assert.equal((await push(seller,session.uuid,'cashMovement',{...data,amountCents:101},movementUuid)).outcome,'rejected');
 assert.equal((await push(seller,session.uuid,'cashMovement',{...data,paymentMethod:'pix'},movementUuid)).outcome,'rejected');
 assert.equal((await push(seller,session.uuid,'cashMovement',{...data,amountCents:-50},movementUuid)).outcome,'rejected');
 assert.equal((await push(seller,session.uuid,'cashMovement',{eventType:'sangria',amountCents:-50,paymentMethod:'dinheiro'})).outcome,'rejected');
 assert.equal((await push(seller,session.uuid,'cashMovement',data,movementUuid)).outcome,'accepted');
 assert.equal((await push(seller,session.uuid,'cashMovement',data,movementUuid)).outcome,'duplicate');
 assert.equal((await push(seller,session.uuid,'cashMovement',{...data,_sync:{idempotencyKey:randomUUID()}},movementUuid)).outcome,'duplicate');
 assert.equal((await push(seller,session.uuid,'cashMovement',{...data,amountCents:101},movementUuid)).outcome,'conflict');
 const onlyWithdraw={...a,membership:{...a.membership,role:'OPERATOR',permissions:['cash.withdraw']}};
 assert.equal((await push(onlyWithdraw,session.uuid,'cashMovement',{...data,_sync:{idempotencyKey:randomUUID()}},movementUuid)).outcome,'rejected');
 assert.equal((await push(other,session.uuid,'cashMovement',{...data,_sync:{idempotencyKey:randomUUID()}},movementUuid)).outcome,'rejected');
 const otherTenant={...seller,company:{...seller.company,id:randomUUID()}};
 assert.equal((await push(otherTenant,session.uuid,'cashMovement',{...data,_sync:{idempotencyKey:randomUUID()}},movementUuid)).outcome,'rejected');
 const links=await prisma.$queryRaw<Array<{count:bigint}>>`SELECT count(*) FROM "CashPaymentLink" link JOIN "FinancialEvent" payment ON payment."id" = link."financialEventId" WHERE link."companyId" = ${companyId} AND payment."localUuid" = ${movementUuid}`;
 assert.equal(links[0].count,1n);
 assert.equal((await service.get(seller)).session!.expectedBalanceCents,1100);
});

test('pagamento de venda exige sales.create',async()=>{
 const session=await open();
 const saleUuid=randomUUID();
 assert.equal((await push(a,session.uuid,'sale',{paymentType:'avista',paymentMethod:'dinheiro',totalAmountCents:100},saleUuid)).outcome,'accepted');
 const unauthorized={...a,membership:{...a.membership,role:'OPERATOR',permissions:[]}};
 const forged=await push(unauthorized,session.uuid,'payment',{saleUuid,amountCents:100,paymentMethod:'dinheiro'});
 assert.equal(forged.outcome,'rejected');
});

test('recebimento de fiado materializa dívida, financeiro e caixa uma vez',async()=>{
 const session=await open();
 const customer=await prisma.customer.create({data:{companyId,localUuid:randomUUID(),name:'Cliente fiado'}});
 const saleUuid=randomUUID();
 const sale=await prisma.sale.create({data:{companyId,customerId:customer.id,localUuid:saleUuid,paymentType:'fiado',paymentMethod:'fiado',status:'active',totalAmountCents:1000,totalCostCents:0,soldAt:new Date()}});
 const paymentUuid=randomUUID(),cashMovementUuid=randomUUID();
 const payload={paymentUuid,saleUuid,cashMovementUuid,amountCents:400,appliedCents:400,creditGeneratedCents:0,paymentMethod:'dinheiro'};
 const unauthorized={...a,membership:{...a.membership,role:'OPERATOR',permissions:[]}};
 assert.equal((await push(unauthorized,session.uuid,'fiadoReceipt',payload,paymentUuid)).outcome,'rejected');
 const decimal=await push(a,session.uuid,'fiadoReceipt',{...payload,amountCents:400.5},paymentUuid);
 assert.equal(decimal.outcome,'rejected');
 const forged=await push(a,session.uuid,'cashMovement',{type:'recebimento_fiado',amountCents:400,paymentMethod:'dinheiro'},randomUUID());
 assert.equal(forged.outcome,'conflict');
 assert.equal(forged.code,'FIADO_RECEIPT_RECONCILIATION_REQUIRED');
 const first=await push(a,session.uuid,'fiadoReceipt',payload,paymentUuid);
 assert.equal(first.outcome,'accepted');
 assert.equal((await push(a,session.uuid,'fiadoReceipt',payload,paymentUuid)).outcome,'duplicate');
 assert.equal(await prisma.fiadoPayment.count({where:{companyId,saleId:sale.id}}),1);
 assert.equal(await prisma.financialEvent.count({where:{companyId,localUuid:paymentUuid,eventType:'fiado_payment'}}),1);
 assert.equal(await prisma.cashEvent.count({where:{companyId,localUuid:cashMovementUuid,eventType:'recebimento_fiado'}}),1);
 assert.equal((await service.get(a)).session!.expectedBalanceCents,1400);
 const excessId=randomUUID();
 const excess=await push(a,session.uuid,'fiadoReceipt',{...payload,paymentUuid:excessId,cashMovementUuid:randomUUID(),amountCents:601,appliedCents:601},excessId);
 assert.equal(excess.outcome,'conflict');
 assert.equal(excess.code,'FIADO_PAYMENT_EXCEEDS_BALANCE');
});

test('aparelhos concorrentes preservam pagamento local e sinalizam excesso central',async()=>{
 const session=await open();await service.join(b,session.uuid,{requestId:randomUUID()});
 const sale=await fiadoSale();
 const make=(context:AppContext)=>{const paymentUuid=randomUUID();return push(context,session.uuid,'fiadoReceipt',{paymentUuid,saleUuid:sale.localUuid,cashMovementUuid:randomUUID(),amountCents:600,appliedCents:600,creditGeneratedCents:0,paymentMethod:'pix'},paymentUuid)};
 const results=await Promise.all([make(a),make(b)]);
 assert.deepEqual(results.map(item=>item.outcome).sort(),['accepted','conflict']);
 assert.equal(results.find(item=>item.outcome==='conflict')?.code,'FIADO_PAYMENT_EXCEEDS_BALANCE');
 const sum=await prisma.fiadoPayment.aggregate({where:{companyId,saleId:sale.id},_sum:{amountCents:true}});
 assert.equal(sum._sum.amountCents,600);
});

test('caminho financeiro legado não cria fiado sem pagamento correspondente',async()=>{
 const sale=await fiadoSale();
 await assert.rejects(new FinancialEventsService().create(companyId,{saleId:sale.id,fiadoId:null,localUuid:randomUUID(),eventType:'fiado_payment',amountCents:10,paymentType:'pix',metadata:null,createdAt:new Date().toISOString()}),{code:'FIADO_PAYMENT_PROOF_REQUIRED'});
 assert.equal(await prisma.financialEvent.count({where:{companyId,saleId:sale.id,eventType:'fiado_payment'}}),0);
});

test('historico ambiguo e excedente autorizado não geram efeitos por suposição',async()=>{
 const session=await open(),sale=await fiadoSale();
 await prisma.financialEvent.create({data:{companyId,saleId:sale.id,localUuid:randomUUID(),eventType:'fiado_payment',amountCents:100,paymentType:'pix',createdAt:new Date()}});
 const id=randomUUID();
 const ambiguous=await push(a,session.uuid,'fiadoReceipt',{paymentUuid:id,saleUuid:sale.localUuid,cashMovementUuid:randomUUID(),amountCents:100,appliedCents:100,creditGeneratedCents:0,paymentMethod:'pix'},id);
 assert.equal(ambiguous.outcome,'conflict');assert.equal(ambiguous.code,'FIADO_LEGACY_RECONCILIATION_REQUIRED');
 const other=await fiadoSale(),overId=randomUUID();
 const over=await push(a,session.uuid,'fiadoReceipt',{paymentUuid:overId,saleUuid:other.localUuid,cashMovementUuid:randomUUID(),amountCents:1100,appliedCents:1000,creditGeneratedCents:100,overpaymentAuthorized:true,paymentMethod:'dinheiro'},overId);
 assert.equal(over.outcome,'conflict');assert.equal(over.code,'FIADO_CREDIT_RECONCILIATION_REQUIRED');
 assert.equal(await prisma.fiadoPayment.count({where:{companyId,saleId:{in:[sale.id,other.id]}}}),0);
});

test('interrupção da transação desfaz os três efeitos e permite reenvio',async()=>{
 const session=await open(),sale=await fiadoSale(),paymentUuid=randomUUID(),cashId=randomUUID();
 const payload={cashWorkspaceVersion:3,cashSessionUuid:session.uuid,paymentUuid,saleUuid:sale.localUuid,cashMovementUuid:cashId,amountCents:100,appliedCents:100,creditGeneratedCents:0,paymentMethod:'dinheiro'};
 await assert.rejects(prisma.$transaction(async tx=>{
  const result=await materializer.materialize({tx,context:a,event:{eventId:paymentUuid,entity:'fiadoReceipt',operation:'create',entityLocalId:paymentUuid,occurredAt:new Date().toISOString()},payload} as any);
  assert.equal(result.outcome,'accepted');
  throw new Error('interrupcao simulada');
 }),/interrupcao simulada/);
 assert.equal(await prisma.fiadoPayment.count({where:{companyId,localUuid:paymentUuid}}),0);
 assert.equal(await prisma.financialEvent.count({where:{companyId,localUuid:paymentUuid}}),0);
 assert.equal(await prisma.cashEvent.count({where:{companyId,localUuid:cashId}}),0);
 assert.equal((await push(a,session.uuid,'fiadoReceipt',payload,paymentUuid)).outcome,'accepted');
});

test('pagamento não pode exceder valor comprovado da venda',async()=>{
 const session=await open();
 const saleUuid=randomUUID();
 assert.equal((await push(a,session.uuid,'sale',{paymentType:'avista',paymentMethod:'dinheiro',totalAmountCents:100},saleUuid)).outcome,'accepted');
 const forged=await push(a,session.uuid,'payment',{saleUuid,amountCents:9999,paymentMethod:'dinheiro'});
 assert.equal(forged.outcome,'rejected');
});

test('pagamentos concorrentes não ultrapassam o saldo da venda e reenvios não alteram valores',async()=>{
 const session=await open();const saleUuid=randomUUID();
 assert.equal((await push(a,session.uuid,'sale',{paymentType:'avista',paymentMethod:'dinheiro',totalAmountCents:100},saleUuid)).outcome,'accepted');
 const uuids=[randomUUID(),randomUUID()];
 const results=await Promise.all(uuids.map(uuid=>push(a,session.uuid,'payment',{saleUuid,localMovementUuid:uuid,amountCents:60,paymentMethod:'dinheiro'},uuid)));
 assert.deepEqual(results.map(result=>result.outcome).sort(),['accepted','rejected']);
 const accepted=uuids[results.findIndex(result=>result.outcome==='accepted')];
 assert.equal((await push(a,session.uuid,'payment',{saleUuid,localMovementUuid:accepted,amountCents:60,paymentMethod:'dinheiro'},accepted)).outcome,'duplicate');
 assert.equal((await push(a,session.uuid,'payment',{saleUuid,localMovementUuid:accepted,amountCents:61,paymentMethod:'dinheiro'},accepted)).outcome,'conflict');
 const sale=await prisma.sale.findUniqueOrThrow({where:{companyId_localUuid:{companyId,localUuid:saleUuid}}});
 const sum=await prisma.financialEvent.aggregate({where:{companyId,saleId:sale.id,eventType:'sale_payment'},_sum:{amountCents:true}});
 assert.equal(sum._sum.amountCents,60);
});

test('pagamentos parciais comprovados atualizam caixa apenas uma vez',async()=>{
 const session=await open();const saleUuid=randomUUID();
 const seller={...a,membership:{...a.membership,role:'OPERATOR',permissions:['sales.create']}};
 assert.equal((await push(seller,session.uuid,'sale',{paymentType:'avista',paymentMethod:'dinheiro',totalAmountCents:100},saleUuid)).outcome,'accepted');
 for(const amount of [40,60]){
  const uuid=randomUUID();
  assert.equal((await push(seller,session.uuid,'payment',{saleUuid,localMovementUuid:uuid,amountCents:amount,paymentMethod:'dinheiro'},uuid)).outcome,'accepted');
  const data={eventType:'venda',amountCents:amount,paymentMethod:'dinheiro'};
  assert.equal((await push(seller,session.uuid,'cashMovement',data,uuid)).outcome,'accepted');
  const retries=await Promise.all([0,1].map(()=>push(seller,session.uuid,'cashMovement',{...data,_sync:{idempotencyKey:randomUUID()}},uuid)));
  assert.deepEqual(retries.map(result=>result.outcome),['duplicate','duplicate']);
 }
 assert.equal((await service.get(seller)).session!.expectedBalanceCents,1100);
});

test('movimento com haver nao comprovado permanece em conflito',async()=>{
 const session=await open();const saleUuid=randomUUID(),uuid=randomUUID();
 assert.equal((await push(a,session.uuid,'sale',{paymentType:'avista',paymentMethod:'dinheiro',totalAmountCents:100,creditGeneratedCents:10},saleUuid)).outcome,'accepted');
 const payment=await push(a,session.uuid,'payment',{saleUuid,localMovementUuid:uuid,amountCents:110,paymentMethod:'dinheiro'},uuid);
 assert.equal(payment.outcome,'conflict');
 assert.equal(payment.code,'PAYMENT_CREDIT_RECONCILIATION_REQUIRED');
 assert.equal(await prisma.financialEvent.count({where:{companyId,localUuid:uuid}}),0);
 assert.equal((await push(a,session.uuid,'cashMovement',{eventType:'venda',amountCents:110,paymentMethod:'dinheiro'},uuid)).outcome,'conflict');
 assert.equal((await service.get(a)).session!.expectedBalanceCents,1000);
});

test('pagamentos com haver não conciliado não são aceitos em sessões legadas ou ausentes',async()=>{
 const session=await open();
 for(const version of [1,2,null]){
  const saleUuid=randomUUID(),paymentUuid=randomUUID();
  assert.equal((await push(a,session.uuid,'sale',{paymentType:'avista',paymentMethod:'dinheiro',totalAmountCents:100,creditUsedCents:50},saleUuid)).outcome,'accepted');
  const sale=await prisma.sale.findUniqueOrThrow({where:{companyId_localUuid:{companyId,localUuid:saleUuid}}});
  if(version===null) await prisma.sale.update({where:{id:sale.id},data:{cashSessionId:null}});
  else await prisma.cashSession.update({where:{id:session.id},data:{workspaceVersion:version}});
  const paymentPayload={saleUuid,localMovementUuid:paymentUuid,amountCents:50,paymentMethod:'dinheiro'};
  const payment=await prisma.$transaction(tx=>new PaymentMaterializer().materialize({tx,context:a,event:{eventId:randomUUID(),entity:'payment',operation:'create',entityLocalId:paymentUuid,occurredAt:new Date().toISOString()},payload:paymentPayload} as any));
  assert.equal(payment.outcome,'conflict');
  assert.equal(payment.code,'PAYMENT_CREDIT_RECONCILIATION_REQUIRED');
  assert.equal(await prisma.financialEvent.count({where:{companyId,localUuid:paymentUuid}}),0);
  await prisma.cashSession.update({where:{id:session.id},data:{workspaceVersion:3}});
 }
});

test('desconto limita o pagamento ao total final da venda',async()=>{
 const session=await open();const saleUuid=randomUUID(),uuid=randomUUID();
 const seller={...a,membership:{...a.membership,role:'OPERATOR',permissions:['sales.create']}};
 assert.equal((await push(seller,session.uuid,'sale',{paymentType:'avista',paymentMethod:'dinheiro',subtotalCents:1000,discountCents:100,totalAmountCents:900},saleUuid)).outcome,'accepted');
 assert.equal((await push(seller,session.uuid,'payment',{saleUuid,localMovementUuid:uuid,amountCents:901,paymentMethod:'dinheiro'},uuid)).outcome,'rejected');
 const valid=randomUUID();
 assert.equal((await push(seller,session.uuid,'payment',{saleUuid,localMovementUuid:valid,amountCents:900,paymentMethod:'dinheiro'},valid)).outcome,'accepted');
 assert.equal((await push(seller,session.uuid,'cashMovement',{eventType:'venda',amountCents:900,paymentMethod:'dinheiro'},valid)).outcome,'accepted');
 assert.equal((await service.get(seller)).session!.expectedBalanceCents,1900);
});

test('venda cancelada não admite novo pagamento',async()=>{
 const session=await open();const saleUuid=randomUUID();
 assert.equal((await push(a,session.uuid,'sale',{paymentType:'avista',paymentMethod:'dinheiro',totalAmountCents:100},saleUuid)).outcome,'accepted');
 await prisma.sale.update({where:{companyId_localUuid:{companyId,localUuid:saleUuid}},data:{status:'canceled',canceledAt:new Date()}});
 const uuid=randomUUID();
 assert.equal((await push(a,session.uuid,'payment',{saleUuid,localMovementUuid:uuid,amountCents:100,paymentMethod:'dinheiro'},uuid)).outcome,'rejected');
 assert.equal((await service.get(a)).session!.expectedBalanceCents,1000);
});
