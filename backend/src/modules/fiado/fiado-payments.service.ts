import type { FiadoPayment } from '@prisma/client';

import { prisma } from '../../database/prisma';
import { AppError } from '../../shared/http/app-error';
import type { FiadoPaymentCreateInput } from './fiado-payments.schemas';

export class FiadoPaymentsService {
  async create(companyId: string, input: FiadoPaymentCreateInput) {
    if (!Number.isSafeInteger(input.amountCents) || input.amountCents <= 0 || input.amountCents > 2147483647 ||
        !['dinheiro', 'pix', 'cartao'].includes(input.paymentMethod) ||
        !input.localUuid.trim() || !Number.isFinite(new Date(input.createdAt).getTime())) {
      throw new AppError('Dados de pagamento invalidos.', 422, 'FIADO_PAYMENT_INVALID');
    }
    return prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT pg_advisory_xact_lock(hashtextextended(${companyId + ':fiado-payment:' + input.localUuid}, 0))::text`;
      // Serialize all receipts against the sale, including retries arriving on
      // different connections. Only the tenant's own sale may be locked.
      const locked = await tx.$queryRaw<Array<{id: string}>>`SELECT "id" FROM "Sale" WHERE "companyId"=${companyId} AND "id"=${input.saleId} FOR UPDATE`;
      if (locked.length === 0) {
        throw new AppError('Venda remota invalida para este pagamento de fiado.', 400, 'SALE_INVALID');
      }
      const existing = await tx.fiadoPayment.findUnique({where: {companyId_localUuid: {companyId, localUuid: input.localUuid}}});
      if (existing) {
        if (existing.saleId !== input.saleId || existing.amountCents !== input.amountCents ||
            existing.paymentMethod !== input.paymentMethod || existing.notes !== input.notes ||
            existing.createdAt.getTime() !== new Date(input.createdAt).getTime()) {
          throw new AppError('Identidade de pagamento reutilizada com dados diferentes.', 409, 'FIADO_PAYMENT_IDENTITY_CONFLICT');
        }
        return this.toDto(existing);
      }
      const sale = await tx.sale.findFirstOrThrow({where: {id: input.saleId, companyId}});
      if (sale.paymentType !== 'fiado' || sale.status !== 'active' || sale.customerId == null) {
        throw new AppError('A venda nao possui fiado ativo e associado a cliente.', 409, 'FIADO_SALE_INVALID');
      }
      const customer = await tx.customer.findFirst({where: {id: sale.customerId, companyId}, select: {id: true}});
      if (!customer) {
        throw new AppError('Cliente da venda nao pertence a esta empresa.', 409, 'FIADO_SALE_INVALID');
      }
      if (await tx.fiadoNote.findUnique({where: {companyId_saleId: {companyId, saleId: sale.id}}})) {
        throw new AppError('Use o recebimento operacional vinculado ao caixa.', 409, 'FIADO_OPERATIONAL_RECEIPT_REQUIRED');
      }
      // A legacy financial record is not proof of a matching receipt. Do not
      // infer its effect or silently ignore it when calculating a balance.
      const ambiguous = await tx.$queryRaw<Array<{id: string}>>`
        SELECT e."id" FROM "FinancialEvent" e
        LEFT JOIN "FiadoPayment" p ON p."companyId"=e."companyId" AND p."localUuid"=e."localUuid"
        WHERE e."companyId"=${companyId} AND e."saleId"=${sale.id} AND e."eventType"='fiado_payment'
          AND (p."id" IS NULL OR p."saleId"<>e."saleId" OR p."amountCents"<>e."amountCents"
            OR p."paymentMethod" IS DISTINCT FROM e."paymentType")
        LIMIT 1`;
      if (ambiguous.length > 0) {
        throw new AppError('Recebimento historico precisa de conciliacao antes de novo pagamento.', 409, 'FIADO_LEGACY_RECONCILIATION_REQUIRED');
      }
      const paid = await tx.fiadoPayment.aggregate({where: {companyId, saleId: sale.id}, _sum: {amountCents: true}});
      if ((paid._sum.amountCents ?? 0) + input.amountCents > sale.totalAmountCents) {
        throw new AppError('Pagamento excede o saldo conhecido da venda.', 409, 'FIADO_PAYMENT_EXCEEDS_BALANCE');
      }
      const payment = await tx.fiadoPayment.create({data: {
        companyId, saleId: sale.id, localUuid: input.localUuid,
        amountCents: input.amountCents, paymentMethod: input.paymentMethod,
        notes: input.notes, createdAt: new Date(input.createdAt),
      }});
      return this.toDto(payment);
    });
  }

  private toDto(payment: FiadoPayment) {
    return {
      id: payment.id,
      companyId: payment.companyId,
      saleId: payment.saleId,
      localUuid: payment.localUuid,
      amountCents: payment.amountCents,
      paymentMethod: payment.paymentMethod,
      notes: payment.notes,
      createdAt: payment.createdAt.toISOString(),
      updatedAt: payment.updatedAt.toISOString(),
    };
  }
}
