import { randomUUID } from 'node:crypto';
import { firstInt, firstString } from './payload-utils';
import { requireSyncPermission } from './sync-authorization';
import type { SyncMaterializerInput, SyncMaterializerResult } from './materializer.types';

/** Materializes one non-credit receipt and its cash effect in the sync transaction. */
export class FiadoReceiptMaterializer {
  async materialize(input: SyncMaterializerInput): Promise<SyncMaterializerResult> {
    const permission = requireSyncPermission(input, 'fiado.receive', 'Voce nao tem permissao para receber fiado.');
    if (permission) return permission;
    const { tx, context, payload, event } = input;
    const receiptUuid = firstString(payload, ['paymentUuid']);
    const saleUuid = firstString(payload, ['saleUuid']);
    const cashUuid = firstString(payload, ['cashMovementUuid']);
    const sessionUuid = firstString(payload, ['cashSessionUuid']);
    const method = firstString(payload, ['paymentMethod']);
    const amount = firstInt(payload, ['amountCents']);
    const applied = firstInt(payload, ['appliedCents']);
    const generated = firstInt(payload, ['creditGeneratedCents']);
    const validCents = ['amountCents', 'appliedCents', 'creditGeneratedCents'].every(key =>
      typeof payload[key] === 'number' && Number.isSafeInteger(payload[key]) && (payload[key] as number) <= 2147483647);
    if (event.operation !== 'create' || !receiptUuid || receiptUuid !== event.entityLocalId ||
        !saleUuid || !cashUuid || !sessionUuid || !method || !['dinheiro','pix','cartao'].includes(method) ||
        !validCents || amount == null || amount <= 0 || applied == null || applied <= 0 || generated == null || generated < 0 || applied + generated !== amount) {
      return {outcome:'rejected', code:'FIADO_RECEIPT_INVALID', message:'Dados do recebimento de fiado invalidos.'};
    }
    // No overpayment is reconciled until its explicit authorization and ledger
    // mutation can be verified together with all legacy balance sources.
    if (generated > 0) return {outcome:'conflict',code:'FIADO_CREDIT_RECONCILIATION_REQUIRED',message:'Excedente autorizado aguarda conciliacao do haver.'};
    const session = await tx.cashSession.findFirst({where:{companyId:context.company.id,localUuid:sessionUuid}});
    if (!session || session.workspaceVersion !== 3 || session.userId !== context.user.id) {
      return {outcome:'conflict',code:'FIADO_CASH_SESSION_UNVERIFIED',message:'Caixa do recebimento precisa de verificacao.'};
    }
    await tx.$queryRaw`SELECT pg_advisory_xact_lock(hashtextextended(${context.company.id + ':fiado-payment:' + receiptUuid}, 0))::text`;
    const identity = {companyId:context.company.id,localUuid:saleUuid};
    const sale = await tx.sale.findUnique({where:{companyId_localUuid:identity}}) ??
      (await tx.fiadoNote.findUnique({where:{companyId_saleUuid:{companyId:context.company.id,saleUuid}},select:{sale:true}}))?.sale;
    if (!sale) return {outcome:'deferred',code:'FIADO_SALE_PENDING',message:'Aguardando sincronizacao da venda de fiado.'};
    await tx.$queryRaw`SELECT "id" FROM "Sale" WHERE "companyId"=${context.company.id} AND "id"=${sale.id} FOR UPDATE`;
    const current = await tx.sale.findFirstOrThrow({where:{id:sale.id,companyId:context.company.id}});
    const customer = current.customerId == null ? null : await tx.customer.findFirst({where:{id:current.customerId,companyId:context.company.id}});
    if (!customer || current.status !== 'active' || current.paymentType !== 'fiado') {
      return {outcome:'conflict',code:'FIADO_SALE_INVALID',message:'Venda nao possui fiado ativo comprovado nesta empresa.'};
    }
    const existing = await tx.fiadoPayment.findUnique({where:{companyId_localUuid:{companyId:context.company.id,localUuid:receiptUuid}}});
    const financial = await tx.financialEvent.findUnique({where:{companyId_localUuid:{companyId:context.company.id,localUuid:receiptUuid}}});
    const cash = await tx.cashEvent.findUnique({where:{companyId_localUuid:{companyId:context.company.id,localUuid:cashUuid}}});
    if (existing || financial || cash) {
      if (existing && financial && cash && existing.saleId === current.id && existing.amountCents === applied && existing.paymentMethod === method &&
          financial.saleId === current.id && financial.eventType === 'fiado_payment' && financial.amountCents === applied && financial.paymentType === method &&
          cash.cashSessionId === session.id && cash.eventType === 'recebimento_fiado' && cash.amountCents === amount && cash.paymentMethod === method) {
        const links=await tx.$queryRaw<Array<{id:string}>>`SELECT "id" FROM "CashPaymentLink" WHERE "companyId"=${context.company.id} AND "financialEventId"=${financial.id} AND "cashEventId"=${cash.id} AND "actorUserId"=${context.user.id}`;
        if (links.length === 1) return {outcome:'duplicate',entityServerId:existing.id};
      }
      return {outcome:'conflict',code:'FIADO_RECEIPT_RECONCILIATION_REQUIRED',message:'Identidade ja utilizada ou recebimento historico incompleto; confira os registros.'};
    }
    const ambiguous=await tx.$queryRaw<Array<{id:string}>>`SELECT e."id" FROM "FinancialEvent" e LEFT JOIN "FiadoPayment" p ON p."companyId"=e."companyId" AND p."localUuid"=e."localUuid" WHERE e."companyId"=${context.company.id} AND e."saleId"=${current.id} AND e."eventType"='fiado_payment' AND (p."id" IS NULL OR p."saleId"<>e."saleId" OR p."amountCents"<>e."amountCents" OR p."paymentMethod" IS DISTINCT FROM e."paymentType") LIMIT 1`;
    if (ambiguous.length) return {outcome:'conflict',code:'FIADO_LEGACY_RECONCILIATION_REQUIRED',message:'Historico de fiado exige conferencia.'};
    const orphan=await tx.$queryRaw<Array<{id:string}>>`SELECT p."id" FROM "FiadoPayment" p LEFT JOIN "FinancialEvent" e ON e."companyId"=p."companyId" AND e."localUuid"=p."localUuid" WHERE p."companyId"=${context.company.id} AND p."saleId"=${current.id} AND (e."id" IS NULL OR e."saleId"<>p."saleId" OR e."eventType"<>'fiado_payment' OR e."amountCents"<>p."amountCents" OR e."paymentType" IS DISTINCT FROM p."paymentMethod" OR NOT EXISTS (SELECT 1 FROM "CashPaymentLink" l JOIN "CashEvent" c ON c."companyId"=l."companyId" AND c."id"=l."cashEventId" WHERE l."companyId"=p."companyId" AND l."financialEventId"=e."id" AND c."eventType"='recebimento_fiado' AND c."amountCents"=p."amountCents" AND c."paymentMethod"=p."paymentMethod")) LIMIT 1`;
    if (orphan.length) return {outcome:'conflict',code:'FIADO_LEGACY_RECONCILIATION_REQUIRED',message:'Pagamento historico exige conferencia.'};
    const paid=await tx.fiadoPayment.aggregate({where:{companyId:context.company.id,saleId:current.id},_sum:{amountCents:true}});
    if ((paid._sum.amountCents ?? 0) + applied > current.totalAmountCents) {
      return {outcome:'conflict',code:'FIADO_PAYMENT_EXCEEDS_BALANCE',message:'Pagamento excede o saldo central; revise a divergencia.'};
    }
    const occurredAt = new Date(event.occurredAt);
    const payment=await tx.fiadoPayment.create({data:{companyId:context.company.id,saleId:current.id,localUuid:receiptUuid,amountCents:applied,paymentMethod:method,createdAt:occurredAt}});
    const finance=await tx.financialEvent.create({data:{companyId:context.company.id,saleId:current.id,localUuid:receiptUuid,eventType:'fiado_payment',amountCents:applied,paymentType:method,createdAt:occurredAt,metadata:{source:'operational_sync',actorUserId:context.user.id,deviceId:context.device.id,cashSessionId:session.id,cashMovementUuid:cashUuid}}});
    const movement=await tx.cashEvent.create({data:{companyId:context.company.id,cashSessionId:session.id,localUuid:cashUuid,eventType:'recebimento_fiado',amountCents:amount,paymentMethod:method,referenceType:'cashSession',referenceId:session.id,createdAt:occurredAt}});
    await tx.$executeRaw`INSERT INTO "CashPaymentLink" ("id","companyId","financialEventId","cashEventId","actorUserId") VALUES (${randomUUID()},${context.company.id},${finance.id},${movement.id},${context.user.id})`;
    return {outcome:'accepted',entityServerId:payment.id,materializedAt:payment.updatedAt};
  }
}
