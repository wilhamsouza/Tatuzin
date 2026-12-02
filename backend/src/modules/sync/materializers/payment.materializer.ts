import {
  asRecord,
  domainIdentityFor,
  firstDate,
  firstString,
  positiveInt,
  syncMetadataFor,
} from './payload-utils';
import { SaleMaterializer } from './sale.materializer';
import { requireSyncPermission } from './sync-authorization';
import type {
  SyncMaterializerInput,
  SyncMaterializerResult,
} from './materializer.types';

export class PaymentMaterializer {
  constructor(private readonly saleMaterializer = new SaleMaterializer()) {}

  async materialize(
    input: SyncMaterializerInput,
  ): Promise<SyncMaterializerResult> {
    if (!['create', 'append', 'upsert'].includes(input.event.operation)) {
      return {
        outcome: 'rejected',
        code: 'INVALID_OPERATION',
        message: 'payment aceita create, append ou upsert nesta etapa.',
      };
    }

    const permission = requireSyncPermission(
      input, 'sales.create', 'Voce nao tem permissao para registrar pagamento de venda.',
    );
    if (permission != null) return permission;

    const localUuid = domainIdentityFor(
      input.event,
      input.payload,
      [
        'paymentLocalId',
        'paymentUuid',
        'paymentKey',
        'uuid',
        'localUuid',
        'localId',
        'id',
      ],
      { preferIdempotencyKey: true },
    );
    if (localUuid == null) {
      return {
        outcome: 'rejected',
        code: 'LOCAL_ID_REQUIRED',
        message: 'payment precisa de entityLocalId, uuid ou paymentLocalId.',
      };
    }

    const amountCents = positiveInt(input.payload, ['amountCents', 'amount']);
    if (amountCents == null) {
      return {
        outcome: 'rejected',
        code: 'INVALID_PAYMENT_AMOUNT',
        message: 'payment precisa de amountCents positivo.',
      };
    }

    let sale = await this.saleMaterializer.findSale(input);
    if (sale == null) {
      return {
        outcome: 'conflict',
        code: 'SALE_NOT_FOUND',
        message: 'Venda nao encontrada para materializar pagamento.',
        payload: {
          entityLocalId: input.event.entityLocalId,
          saleUuid: firstString(input.payload, ['saleUuid', 'saleLocalId']),
        },
      };
    }

    // Serialize independent offline devices against the same sale before
    // validating the sum of already materialized payments.
    await input.tx.$queryRaw`SELECT "id" FROM "Sale" WHERE "id" = ${sale.id} AND "companyId" = ${input.context.company.id} FOR UPDATE`;
    sale = await input.tx.sale.findFirst({ where: { id: sale.id, companyId: input.context.company.id } });
    if (sale == null) {
      return { outcome: 'conflict', code: 'SALE_NOT_FOUND', message: 'Venda nao encontrada para pagamento.' };
    }

    const existing = await input.tx.financialEvent.findUnique({
      where: {
        companyId_localUuid: {
          companyId: input.context.company.id,
          localUuid,
        },
      },
    });
    const paymentMethod = firstString(input.payload, ['paymentMethod', 'paymentType']);
    if (existing != null) {
      if (existing.saleId !== sale.id || existing.eventType !== 'sale_payment' ||
          existing.amountCents !== amountCents || existing.paymentType !== paymentMethod) {
        return { outcome: 'conflict', code: 'PAYMENT_IDENTITY_CONFLICT', message: 'Identidade de pagamento reutilizada com dados diferentes.' };
      }
      return { outcome: 'duplicate', entityServerId: existing.id };
    }
    if (sale.status !== 'active' || sale.paymentType === 'fiado' ||
        sale.sellerUserId !== input.context.user.id) {
      return { outcome: 'rejected', code: 'PAYMENT_SALE_MISMATCH', message: 'Pagamento nao corresponde a venda autorizada.' };
    }
    const saleCash = sale.cashSessionId == null ? null : await input.tx.cashSession.findFirst({
      where: { id: sale.cashSessionId, companyId: input.context.company.id },
      select: { id: true, localUuid: true, userId: true, workspaceVersion: true },
    });
    // A legacy or missing cash session does not prove that credit was
    // reconciled. Never accept a payment using an unverified credit balance.
    if (sale.creditUsedCents !== 0 || sale.creditGeneratedCents !== 0) {
      return { outcome: 'conflict', code: 'PAYMENT_CREDIT_RECONCILIATION_REQUIRED',
        message: 'O haver desta venda precisa ser reconciliado antes do pagamento.' };
    }
    const paid = await input.tx.financialEvent.aggregate({
      where: { companyId: input.context.company.id, saleId: sale.id, eventType: 'sale_payment' },
      _sum: { amountCents: true },
    });
    const limit = Math.max(0, sale.totalAmountCents - sale.creditUsedCents) + sale.creditGeneratedCents;
    if ((paid._sum.amountCents ?? 0) + amountCents > limit) {
      return { outcome: 'rejected', code: 'PAYMENT_AMOUNT_EXCEEDS_SALE', message: 'Pagamento excede o limite da venda.' };
    }
    if (paymentMethod == null) {
      return { outcome: 'rejected', code: 'PAYMENT_METHOD_REQUIRED', message: 'Pagamento precisa de forma identificada.' };
    }
    if (paymentMethod !== sale.paymentMethod) {
      // The old sale contract did not require a payment method. Only treat it
      // as unknown if the persisted original event proves it was omitted.
      const original = await input.tx.syncEvent.findFirst({
        where: { companyId: input.context.company.id, entity: 'sale', entityServerId: sale.id, status: 'ACCEPTED' },
        select: { payload: true },
      });
      if (original == null || firstString(asRecord(original.payload), ['paymentMethod']) != null) {
        return { outcome: 'rejected', code: 'PAYMENT_SALE_MISMATCH', message: 'Forma de pagamento diverge da venda autorizada.' };
      }
    }

    const cashSession = saleCash;
    const movementUuid = firstString(input.payload, ['localMovementUuid']);
    const saleOrigin = await input.tx.syncEvent.findFirst({
      where: { companyId: input.context.company.id, entity: 'sale', entityServerId: sale.id, status: 'ACCEPTED' },
      select: { userId: true, payload: true },
    });
    const originPayload = asRecord(saleOrigin?.payload);
    const cashMovementProof = cashSession?.workspaceVersion === 3 &&
      cashSession.userId === input.context.user.id && saleOrigin?.userId === input.context.user.id &&
      firstString(originPayload, ['cashSessionUuid', 'cashSessionLocalId']) === cashSession.localUuid &&
      firstString(originPayload, ['paymentMethod']) === paymentMethod && movementUuid === localUuid &&
      // Credit mutations are not yet authoritatively reconciled by this
      // protocol, so their cash movements must remain pending for review.
      sale.creditUsedCents === 0 && sale.creditGeneratedCents === 0 &&
      paymentMethod === sale.paymentMethod
      ? { version: 1, actorUserId: input.context.user.id, companyId: input.context.company.id,
          sessionId: cashSession.id, movementUuid }
      : undefined;

    const created = await input.tx.financialEvent.create({
      data: {
        companyId: input.context.company.id,
        saleId: sale.id,
        eventType: 'sale_payment',
        localUuid,
        amountCents,
        paymentType: paymentMethod,
        metadata: {
          source: 'operational_sync',
          ...(cashMovementProof == null ? {} : { cashMovementProof }),
          receiptNumber: firstString(input.payload, ['receiptNumber']),
          eventId: input.event.eventId,
          sync: syncMetadataFor(input.event, input.payload),
        },
        createdAt: firstDate(input.payload, ['occurredAt', 'createdAt'], new Date()),
      },
    });

    return {
      outcome: 'accepted',
      entityServerId: created.id,
      materializedAt: created.updatedAt,
    };
  }
}
