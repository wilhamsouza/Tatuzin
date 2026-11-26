import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, test } from 'node:test';
import { prisma } from '../../database/prisma';
import { confirmedFiadoBalance } from './confirmed-fiado-balance';
import { FiadoPaymentsService } from './fiado-payments.service';

const target = new URL(process.env.DATABASE_URL ?? 'postgresql://invalid/invalid');
const enabled = process.env.RUN_INTEGRATION_TESTS === 'true';
if (enabled && (target.hostname !== '127.0.0.1' || target.port !== '55442' || target.pathname !== '/tatuzin_cash_test')) {
  throw new Error('Fiado tests require the disposable PostgreSQL on 127.0.0.1:55442/tatuzin_cash_test');
}
const service = new FiadoPaymentsService();
const companies: string[] = [];
let saleId: string;
const createdAt = new Date().toISOString();
const input = (localUuid: string, amountCents: number) => ({saleId, localUuid, amountCents, paymentMethod: 'pix' as const, notes: null, createdAt});
before(async () => {
  for (let i=0;i<2;i++) {
    const company=await prisma.company.create({data:{name:'Fiado test',legalName:'Fiado test',slug:`fiado-${randomUUID()}`}});
    companies.push(company.id);
  }
  const customer=await prisma.customer.create({data:{companyId:companies[0],localUuid:randomUUID(),name:'Cliente'}});
  const sale=await prisma.sale.create({data:{companyId:companies[0],customerId:customer.id,localUuid:randomUUID(),paymentType:'fiado',paymentMethod:'fiado',status:'active',totalAmountCents:1000,totalCostCents:0,soldAt:new Date()}});
  saleId=sale.id;
});
after(async () => { await prisma.company.deleteMany({where:{id:{in:companies}}}); await prisma.$disconnect(); });

(enabled ? test : test.skip)('recebimentos parciais são idempotentes e isolados por empresa', async () => {
  const request=input(randomUUID(),200);
  const [first,replay]=await Promise.all([service.create(companies[0],request),service.create(companies[0],request)]);
  assert.equal(first.id,replay.id);
  await assert.rejects(service.create(companies[0],{...request,amountCents:201}),{code:'FIADO_PAYMENT_IDENTITY_CONFLICT'});
  await assert.rejects(service.create(companies[1],input(randomUUID(),50)),{code:'SALE_INVALID'});
  assert.equal(await prisma.fiadoPayment.count({where:{companyId:companies[0],saleId}}),1);
});

(enabled ? test : test.skip)('recebimentos concorrentes não ultrapassam saldo e pagamento integral posterior é permitido', async () => {
  const candidates=[input(randomUUID(),600),input(randomUUID(),600)];
  const outcomes=await Promise.allSettled(candidates.map(item=>service.create(companies[0],item)));
  assert.equal(outcomes.filter(item=>item.status==='fulfilled').length,1);
  assert.equal(outcomes.filter(item=>item.status==='rejected').length,1);
  const rejected=outcomes.find(item=>item.status==='rejected') as PromiseRejectedResult;
  assert.equal(rejected.reason.code,'FIADO_PAYMENT_EXCEEDS_BALANCE');
  await service.create(companies[0],{...input(randomUUID(),200),paymentMethod:'dinheiro'});
  await assert.rejects(service.create(companies[0],input(randomUUID(),1)),{code:'FIADO_PAYMENT_EXCEEDS_BALANCE'});
  const sum=await prisma.fiadoPayment.aggregate({where:{companyId:companies[0],saleId},_sum:{amountCents:true}});
  assert.equal(sum._sum.amountCents,1000);
});

(enabled ? test : test.skip)('rejeita venda cancelada, operação não fiado e valor inválido', async () => {
  await prisma.sale.update({where:{id:saleId},data:{status:'canceled'}});
  await assert.rejects(service.create(companies[0],input(randomUUID(),1)),{code:'FIADO_SALE_INVALID'});
  await prisma.sale.update({where:{id:saleId},data:{status:'active',paymentType:'vista'}});
  await assert.rejects(service.create(companies[0],input(randomUUID(),1)),{code:'FIADO_SALE_INVALID'});
  await assert.rejects(service.create(companies[0],input(randomUUID(),0)),{code:'FIADO_PAYMENT_INVALID'});
  const foreignCustomer=await prisma.customer.create({data:{companyId:companies[1],localUuid:randomUUID(),name:'Cliente de outra empresa'}});
  await prisma.sale.update({where:{id:saleId},data:{paymentType:'fiado',customerId:foreignCustomer.id}});
  await assert.rejects(service.create(companies[0],input(randomUUID(),1)),{code:'FIADO_SALE_INVALID'});
});

(enabled ? test : test.skip)('evento financeiro histórico sem pagamento comprovado exige revisão', async () => {
  const customer=await prisma.customer.create({data:{companyId:companies[0],localUuid:randomUUID(),name:'Cliente histórico'}});
  const sale=await prisma.sale.create({data:{companyId:companies[0],customerId:customer.id,localUuid:randomUUID(),paymentType:'fiado',paymentMethod:'fiado',status:'active',totalAmountCents:500,totalCostCents:0,soldAt:new Date()}});
  assert.equal(await confirmedFiadoBalance(prisma, companies[0], sale.id, 500), 500);
  await prisma.financialEvent.create({data:{companyId:companies[0],saleId:sale.id,localUuid:randomUUID(),eventType:'fiado_payment',amountCents:100,paymentType:'pix',createdAt:new Date()}});
  assert.equal(await confirmedFiadoBalance(prisma, companies[0], sale.id, 500), null);
  await assert.rejects(service.create(companies[0],{...input(randomUUID(),100),saleId:sale.id}),{code:'FIADO_LEGACY_RECONCILIATION_REQUIRED'});
  assert.equal(await prisma.fiadoPayment.count({where:{companyId:companies[0],saleId:sale.id}}),0);
});
