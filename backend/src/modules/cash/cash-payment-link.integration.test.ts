import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, test } from 'node:test';
import { prisma } from '../../database/prisma';

const database = new URL(process.env.DATABASE_URL ?? 'postgresql://invalid/invalid');
if (database.hostname !== '127.0.0.1' || database.port !== '55442' || database.pathname !== '/tatuzin_cash_test') {
  throw new Error('Cash payment link tests require the disposable database at 127.0.0.1:55442/tatuzin_cash_test');
}
const suffix = randomUUID();
const companies: string[] = [];
const payments: string[] = [];
const movements: string[] = [];

before(async () => {
  for (let i = 0; i < 2; i++) {
    const company = await prisma.company.create({data: {name: 'Link test', legalName: 'Link test', slug: `cash-link-${suffix}-${i}`}});
    companies.push(company.id);
    const payment = await prisma.financialEvent.create({data: {companyId: company.id, localUuid: randomUUID(), eventType: 'sale_payment', amountCents: 100, paymentType: 'dinheiro', createdAt: new Date()}});
    payments.push(payment.id);
    const movement = await prisma.cashEvent.create({data: {companyId: company.id, localUuid: randomUUID(), eventType: 'venda', amountCents: 100, paymentMethod: 'dinheiro', createdAt: new Date()}});
    movements.push(movement.id);
  }
});
after(async () => {
  await prisma.company.deleteMany({where: {id: {in: companies}}});
  await prisma.$disconnect();
});

async function link(company: string, payment: string, movement: string) {
  return prisma.$executeRaw`INSERT INTO "CashPaymentLink" ("id", "companyId", "financialEventId", "cashEventId", "actorUserId") VALUES (${randomUUID()}, ${company}, ${payment}, ${movement}, ${'fixture-actor'})`;
}

test('link is unique on each side and cannot cross company boundaries', async () => {
  await link(companies[0], payments[0], movements[0]);
  const additionalMovement = await prisma.cashEvent.create({data: {companyId: companies[0], localUuid: randomUUID(), eventType: 'venda', amountCents: 100, paymentMethod: 'dinheiro', createdAt: new Date()}});
  const additionalPayment = await prisma.financialEvent.create({data: {companyId: companies[0], localUuid: randomUUID(), eventType: 'sale_payment', amountCents: 100, paymentType: 'dinheiro', createdAt: new Date()}});
  await assert.rejects(link(companies[0], payments[0], additionalMovement.id));
  await assert.rejects(link(companies[0], additionalPayment.id, movements[0]));
  await assert.rejects(link(companies[0], additionalPayment.id, movements[1]));
  await assert.rejects(link(companies[1], additionalPayment.id, movements[1]));
  const rows = await prisma.$queryRaw<Array<{count: bigint}>>`SELECT count(*) FROM "CashPaymentLink" WHERE "companyId" = ${companies[0]}`;
  assert.equal(rows[0].count, 1n);
});

test('concurrent links for a payment result in a single persisted link', async () => {
  const payment = await prisma.financialEvent.create({data: {companyId: companies[0], localUuid: randomUUID(), eventType: 'sale_payment', amountCents: 250, paymentType: 'pix', createdAt: new Date()}});
  const candidates = await Promise.all([0, 1].map(() => prisma.cashEvent.create({data: {companyId: companies[0], localUuid: randomUUID(), eventType: 'venda', amountCents: 250, paymentMethod: 'pix', createdAt: new Date()}})));
  const results = await Promise.allSettled(candidates.map(candidate => link(companies[0], payment.id, candidate.id)));
  assert.equal(results.filter(result => result.status === 'fulfilled').length, 1);
  assert.equal(results.filter(result => result.status === 'rejected').length, 1);
  const rows = await prisma.$queryRaw<Array<{count: bigint}>>`SELECT count(*) FROM "CashPaymentLink" WHERE "companyId" = ${companies[0]} AND "financialEventId" = ${payment.id}`;
  assert.equal(rows[0].count, 1n);
});
