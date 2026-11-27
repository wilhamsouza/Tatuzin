import { randomUUID } from 'node:crypto';
import {
  asRecord,
  firstDate,
  domainIdentityFor,
  firstIdentity,
  firstInt,
  firstString,
  firstUuid,
  isClosedStatus,
} from './payload-utils';
import type {
  SyncMaterializerInput,
  SyncMaterializerResult,
} from './materializer.types';
import {
  canManageOtherCashSessions,
  requireSyncPermission,
} from './sync-authorization';

export class CashMovementMaterializer {
  async materialize(
    input: SyncMaterializerInput,
  ): Promise<SyncMaterializerResult> {
    if (!['create', 'append', 'upsert'].includes(input.event.operation)) {
      return {
        outcome: 'rejected',
        code: 'INVALID_OPERATION',
        message: 'cashMovement aceita apenas create, append ou upsert.',
      };
    }

    const localUuid = domainIdentityFor(
      input.event,
      input.payload,
      [
        'localMovementUuid',
        'movementUuid',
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
        message: 'cashMovement precisa de entityLocalId, uuid ou localId.',
      };
    }

    const existing = await input.tx.cashEvent.findUnique({
      where: {
        companyId_localUuid: {
          companyId: input.context.company.id,
          localUuid,
        },
      },
    });
    if (existing != null) {
      const requestedSession = await this.findCashSession(input);
      if (requestedSession == null && this.hasSessionReference(input)) {
        return { outcome: 'conflict', code: 'CASH_SESSION_NOT_FOUND', message: 'Sessao de caixa nao encontrada nesta empresa.' };
      }
      if (requestedSession?.workspaceVersion === 3 && existing.eventType === 'recebimento_fiado') {
        const links = await input.tx.$queryRaw<Array<{id:string}>>`SELECT "id" FROM "CashPaymentLink" WHERE "companyId"=${input.context.company.id} AND "cashEventId"=${existing.id}`;
        if (links.length !== 1) return {outcome:'conflict',code:'FIADO_RECEIPT_RECONCILIATION_REQUIRED',message:'Movimento historico exige conciliacao do recebimento.'};
      }
      const requestedType = firstString(input.payload, ['eventType', 'type']) ?? 'cashMovement';
      if (existing.amountCents !== firstInt(input.payload, ['amountCents', 'amount']) ||
          existing.eventType !== requestedType ||
          existing.paymentMethod !== firstString(input.payload, ['paymentMethod']) ||
          (requestedSession != null && existing.cashSessionId !== requestedSession.id)) {
        return { outcome: 'conflict', code: 'CASH_MOVEMENT_IDENTITY_CONFLICT', message: 'Identidade de movimento reutilizada com dados diferentes.' };
      }
      return { outcome: 'duplicate', entityServerId: existing.id };
    }

    const amountCents = firstInt(input.payload, ['amountCents', 'amount']);
    if (amountCents == null || amountCents === 0) {
      return {
        outcome: 'rejected',
        code: 'INVALID_CASH_MOVEMENT_AMOUNT',
        message: 'cashMovement precisa de amountCents diferente de zero.',
      };
    }

    const cashSession = await this.findCashSession(input);
    if (cashSession == null && this.hasSessionReference(input)) {
      return { outcome: 'conflict', code: 'CASH_SESSION_NOT_FOUND', message: 'Sessao de caixa nao encontrada nesta empresa.' };
    }
    if (cashSession?.workspaceVersion === 3 && firstString(input.payload, ['eventType', 'type']) === 'recebimento_fiado') {
      return {outcome:'conflict',code:'FIADO_RECEIPT_RECONCILIATION_REQUIRED',message:'Recebimento exige evento financeiro vinculado.'};
    }
    if (['estorno_recebimento_fiado', 'fiado_conflict_credit', 'fiado_conflict_credit_reversal', 'sale_refund', 'audited_cash_adjustment'].includes(firstString(input.payload, ['eventType', 'type']) ?? '')) {
      return {outcome: 'rejected', code: 'FIADO_REVERSAL_REQUIRES_REVIEW',
        message: 'Estorno exige o contrato de conciliação financeira.'};
    }
    const verifiedSale = await this.verifiedSalePayment(input, cashSession, amountCents);
    if (verifiedSale.result != null) return verifiedSale.result;
    if (verifiedSale.paymentId == null) {
      const authorization = this.authorizeCashMovement(input, cashSession);
      if (authorization != null) return authorization;
    }

    const occurredAt = new Date(input.event.occurredAt);
    const lateV2Movement = cashSession != null &&
      asRecord(asRecord(cashSession.payload).openingDetails).version === 2 &&
      cashSession.closedAt != null && cashSession.openedAt != null &&
      occurredAt >= cashSession.openedAt && occurredAt <= cashSession.closedAt;
    if (cashSession != null && isClosedStatus(cashSession.status) && !lateV2Movement) {
      return {
        outcome: 'conflict',
        code: 'CASH_SESSION_CLOSED',
        message: 'Movimento de caixa nao pode ser criado em caixa fechado.',
        payload: {
          cashSessionId: cashSession.id,
          localUuid: cashSession.localUuid,
        },
      };
    }

    const expense = await this.findVerifiedExpense(input, amountCents);
    if (expense) {
      await input.tx.$queryRaw`SELECT pg_advisory_xact_lock(hashtextextended(${input.context.company.id + ':' + expense.type + ':' + expense.id}, 0))::text`;
      const posted = await input.tx.cashEvent.findFirst({where: {companyId: input.context.company.id,
        referenceType: expense.type, referenceId: expense.id}});
      if (posted) {
        return {outcome: 'conflict', code: 'CASH_EXPENSE_ALREADY_POSTED',
          message: 'Pagamento já está vinculado a outro caixa.'};
      }
    }
    const created = await input.tx.cashEvent.create({
      data: {
        companyId: input.context.company.id,
        cashSessionId: cashSession?.id,
        localUuid,
        eventType:
          firstString(input.payload, ['eventType', 'type']) ?? 'cashMovement',
        amountCents,
        paymentMethod: firstString(input.payload, ['paymentMethod']),
        referenceType: expense?.type ?? (cashSession == null ? null : 'cashSession'),
        referenceId: expense?.id ?? cashSession?.id,
        notes: firstString(input.payload, ['description', 'notes']),
        createdAt: firstDate(input.payload, ['createdAt', 'occurredAt'], new Date()),
      },
    });

    if (verifiedSale.paymentId != null) {
      await input.tx.$executeRaw`INSERT INTO "CashPaymentLink" ("id", "companyId", "financialEventId", "cashEventId", "actorUserId") VALUES (${randomUUID()}, ${input.context.company.id}, ${verifiedSale.paymentId}, ${created.id}, ${input.context.user.id})`;
    }

    return {
      outcome: 'accepted',
      entityServerId: created.id,
      materializedAt: created.updatedAt,
    };
  }

  private async findVerifiedExpense(input: SyncMaterializerInput, amountCents: number) {
    const data = asRecord(input.payload.expenseOrigin);
    if (data.version !== 1 || amountCents >= 0 || firstString(input.payload, ['eventType', 'type']) !== 'sangria') return null;
    const companyId = input.context.company.id;
    const method = firstString(input.payload, ['paymentMethod']);
    const canonical = (value: string | null) => value === 'cash' ? 'dinheiro' : value === 'card' ? 'cartao' : value;
    if (data.kind === 'purchase' && typeof data.purchaseUuid === 'string' && typeof data.paymentUuid === 'string') {
      const payment = await input.tx.purchasePayment.findFirst({where: {
        purchase: {companyId, localUuid: data.purchaseUuid},
        localUuid: data.paymentUuid, amountCents: -amountCents,
      }});
      return payment && canonical(payment.paymentMethod) === canonical(method)
        ? {type: 'purchasePayment', id: payment.id} : null;
    }
    if (data.kind === 'cost' && typeof data.costUuid === 'string') {
      const cost = await input.tx.cost.findUnique({
        where: {companyId_localUuid: {companyId, localUuid: data.costUuid}},
      });
      return cost?.status === 'paid' && cost.amountCents === -amountCents && canonical(cost.paymentMethod) === canonical(method)
        ? {type: 'custo', id: cost.id} : null;
    }
    return null;
  }

  private async verifiedSalePayment(
    input: SyncMaterializerInput,
    session: { id: string; userId: string | null; workspaceVersion: number } | null,
    amountCents: number,
  ): Promise<{ paymentId?: string; result?: SyncMaterializerResult }> {
    if (session?.workspaceVersion !== 3 || firstString(input.payload, ['eventType', 'type']) !== 'venda') return {};
    const permission = requireSyncPermission(input, 'sales.create', 'Voce nao tem permissao para registrar venda.');
    if (permission != null) return { result: permission };
    const movementUuid = firstString(input.payload, ['uuid', 'localMovementUuid']);
    if (movementUuid == null || movementUuid !== input.event.entityLocalId) {
      return { result: { outcome: 'rejected', code: 'CASH_PAYMENT_PROOF_REQUIRED', message: 'Movimento de venda precisa de identidade comprovavel.' } };
    }
    const payment = await input.tx.financialEvent.findUnique({
      where: { companyId_localUuid: { companyId: input.context.company.id, localUuid: movementUuid } },
      include: { sale: true },
    });
    const proof = asRecord(asRecord(payment?.metadata).cashMovementProof);
    // Older events without a server-generated proof must be reviewed; they
    // must never be silently counted as a validated sale.
    if (payment == null || proof.version !== 1) {
      return { result: { outcome: 'conflict', code: 'CASH_PAYMENT_PROOF_REQUIRED', message: 'Pagamento da venda ainda nao possui procedencia comprovada.' } };
    }
    const method = firstString(input.payload, ['paymentMethod']);
    const sale = payment.sale;
    if (session.userId !== input.context.user.id || proof.actorUserId !== input.context.user.id ||
        proof.companyId !== input.context.company.id || proof.sessionId !== session.id || proof.movementUuid !== movementUuid ||
        sale == null || sale.companyId !== input.context.company.id || sale.cashSessionId !== session.id ||
        sale.sellerUserId !== input.context.user.id || sale.status !== 'active' || sale.paymentType === 'fiado' ||
        payment.eventType !== 'sale_payment' || amountCents <= 0 || payment.amountCents !== amountCents ||
        method == null || method !== payment.paymentType || method !== sale.paymentMethod) {
      return { result: { outcome: 'rejected', code: 'CASH_PAYMENT_PROOF_MISMATCH', message: 'Movimento nao corresponde ao pagamento autorizado.' } };
    }
    const links = await input.tx.$queryRaw<Array<{cashEventId: string}>>`SELECT "cashEventId" FROM "CashPaymentLink" WHERE "companyId" = ${input.context.company.id} AND "financialEventId" = ${payment.id}`;
    if (links.length > 0) {
      return { result: { outcome: 'duplicate', entityServerId: links[0].cashEventId } };
    }
    return { paymentId: payment.id };
  }

  private hasSessionReference(input: SyncMaterializerInput) {
    return firstIdentity(input.payload, [
      'cashSessionId', 'cashSessionServerId', 'cashSessionLocalId',
      'cashSessionUuid', 'sessionUuid', 'sessionId', 'cashSessionLocalNumericId',
    ]) != null;
  }

  private async findCashSession(input: SyncMaterializerInput) {
    const cashSessionId = firstUuid(input.payload, [
      'cashSessionId',
      'cashSessionServerId',
    ]);
    if (cashSessionId != null) {
      return input.tx.cashSession.findFirst({
        where: {
          id: cashSessionId,
          companyId: input.context.company.id,
        },
      });
    }

    const localUuid = firstIdentity(input.payload, [
      'cashSessionLocalId',
      'cashSessionUuid',
      'sessionUuid',
    ]);
    if (localUuid != null) {
      const byUuid = await input.tx.cashSession.findUnique({
        where: {
          companyId_localUuid: {
            companyId: input.context.company.id,
            localUuid,
          },
        },
      });
      if (byUuid != null) {
        return byUuid;
      }
    }

    const localId = firstIdentity(input.payload, ['sessionId', 'cashSessionLocalNumericId']);
    if (localId == null) {
      return null;
    }

    return input.tx.cashSession.findFirst({
      where: {
        companyId: input.context.company.id,
        localId,
      },
    });
  }

  private authorizeCashMovement(
    input: SyncMaterializerInput,
    cashSession: { userId: string | null } | null,
  ): SyncMaterializerResult | null {
    const permission = requireSyncPermission(
      input,
      'cash.withdraw',
      'Voce nao tem permissao para movimentar caixa.',
    );
    if (permission != null) {
      return permission;
    }

    if (
      cashSession != null &&
      cashSession.userId !== input.context.user.id &&
      !canManageOtherCashSessions(input)
    ) {
      return {
        outcome: 'rejected',
        code: 'CASH_MOVEMENT_OTHER_FORBIDDEN',
        message:
          'Voce nao tem permissao para movimentar caixa de outro funcionario.',
      };
    }

    return null;
  }
}
