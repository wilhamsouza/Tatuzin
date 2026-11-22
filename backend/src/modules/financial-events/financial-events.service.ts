import type { FinancialEvent, Prisma } from '@prisma/client';

import { prisma } from '../../database/prisma';
import { AppError } from '../../shared/http/app-error';
import { toPaginationParams } from '../../shared/http/pagination';
import type {
  FinancialEventCreateInput,
  FinancialEventListQueryInput,
} from './financial-events.schemas';

export class FinancialEventsService {
  async listForCompany(companyId: string, query: FinancialEventListQueryInput) {
    const where = { companyId };
    const { skip, take } = toPaginationParams({
      page: query.page,
      pageSize: query.pageSize,
    });

    const [total, items] = await prisma.$transaction([
      prisma.financialEvent.count({ where }),
      prisma.financialEvent.findMany({
        where,
        skip,
        take,
        orderBy: [{ createdAt: 'desc' }, { updatedAt: 'desc' }],
      }),
    ]);

    return {
      items: items.map((item) => this.toDto(item)),
      total,
    };
  }

  async create(companyId: string, input: FinancialEventCreateInput) {
    return prisma.$transaction(async (tx) => {
    if (input.eventType === 'fiado_payment') {
      if (!input.saleId) throw new AppError('Pagamento de fiado precisa de venda comprovada.', 409, 'FIADO_PAYMENT_PROOF_REQUIRED');
      await tx.$queryRaw`SELECT "id" FROM "Sale" WHERE "companyId"=${companyId} AND "id"=${input.saleId} FOR UPDATE`;
    }
    const existing = await tx.financialEvent.findFirst({
      where: {
        companyId,
        localUuid: input.localUuid,
      },
    });

    if (existing) {
      if (!this.matches(existing, input)) {
        throw new AppError(
          'Ja existe um evento financeiro com este localUuid, mas com dados divergentes.',
          409,
          'FINANCIAL_EVENT_CONFLICT',
        );
      }

      return this.toDto(existing);
    }

    if (input.saleId != null) {
      const sale = await tx.sale.findFirst({
        where: {
          id: input.saleId,
          companyId,
        },
        select: { id: true },
      });

      if (!sale) {
        throw new AppError(
          'Venda remota invalida para este evento financeiro.',
          400,
          'SALE_INVALID',
        );
      }
    }

    if (input.eventType === 'fiado_payment') {
      const receipt = await tx.fiadoPayment.findUnique({where:{companyId_localUuid:{companyId,localUuid:input.localUuid}}});
      if (!receipt || receipt.saleId !== input.saleId || receipt.amountCents !== input.amountCents || receipt.paymentMethod !== input.paymentType) {
        throw new AppError('Recebimento de fiado precisa de pagamento comprovado.', 409, 'FIADO_PAYMENT_PROOF_REQUIRED');
      }
    }

    const event = await tx.financialEvent.create({
      data: {
        companyId,
        saleId: input.saleId,
        fiadoId: input.fiadoId,
        eventType: input.eventType,
        localUuid: input.localUuid,
        amountCents: input.amountCents,
        paymentType: input.paymentType,
        createdAt: new Date(input.createdAt),
        ...(input.metadata != null
            ? { metadata: input.metadata as Prisma.InputJsonValue }
            : {}),
      },
    });

    return this.toDto(event);
    });
  }

  private matches(existing: FinancialEvent, input: FinancialEventCreateInput) {
    return (
      existing.saleId === input.saleId &&
      existing.fiadoId === input.fiadoId &&
      existing.eventType === input.eventType &&
      existing.amountCents === input.amountCents &&
      existing.paymentType === input.paymentType &&
      JSON.stringify(existing.metadata ?? null) ===
        JSON.stringify(input.metadata ?? null)
    );
  }

  private toDto(event: FinancialEvent) {
    return {
      id: event.id,
      companyId: event.companyId,
      saleId: event.saleId,
      fiadoId: event.fiadoId,
      eventType: event.eventType,
      localUuid: event.localUuid,
      amountCents: event.amountCents,
      paymentType: event.paymentType,
      createdAt: event.createdAt.toISOString(),
      updatedAt: event.updatedAt.toISOString(),
      metadata: event.metadata,
    };
  }
}
