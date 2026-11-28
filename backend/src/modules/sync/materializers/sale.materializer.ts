import { prepareSaleCredit } from './sale-credit';
import { z } from "zod";
import {
  asRecord,
  domainIdentityFor,
  firstDate,
  firstIdentity,
  firstString,
  firstUuid,
  invalidRemoteIdentity,
  isUuid,
  nonNegativeInt,
  positiveInt,
} from "./payload-utils";
import { OperationalOrderMaterializer } from "./operational-order.materializer";
import type {
  SyncMaterializerInput,
  SyncMaterializerResult,
} from "./materializer.types";
import { requireSyncPermission } from "./sync-authorization";

const identity = z.string().trim().min(1).max(160);
const localDate = z.string().datetime({ local: true, offset: true });
export const fiadoNoteV1 = z.object({
  version: z.literal(1), companyId: identity, saleUuid: identity,
  customerUuid: identity, localUuid: identity, openingUuid: identity,
  originalCents: z.number().int().min(0).max(2147483647),
  dueAt: z.union([z.string().date(), localDate]), openedAt: localDate,
});

export class SaleMaterializer {
  constructor(
    private readonly operationalOrderMaterializer = new OperationalOrderMaterializer(),
  ) {}

  async materializeSale(
    input: SyncMaterializerInput,
  ): Promise<SyncMaterializerResult> {
    if (["update", "delete"].includes(input.event.operation)) {
      const existing = await this.findSale(input);
      if (existing == null) {
        return {
          outcome: "conflict",
          code: "SALE_NOT_FOUND",
          message: "Venda nao encontrada para alteracao offline.",
          payload: this.saleLookupPayload(input),
        };
      }

      if (existing.status !== "canceled") {
        return {
          outcome: "conflict",
          code: "SALE_IMMUTABLE",
          message: "Venda finalizada nao pode ser alterada por evento offline.",
          payload: {
            saleId: existing.id,
            status: existing.status,
          },
        };
      }
    }

    if (!["create", "upsert", "append"].includes(input.event.operation)) {
      return {
        outcome: "rejected",
        code: "INVALID_OPERATION",
        message: "sale aceita create, upsert ou append nesta etapa.",
      };
    }

    const salePermission = this.authorizeSale(input);
    if (salePermission != null) {
      return salePermission;
    }

    const parsed = input.payload.fiadoNote === undefined ? undefined : fiadoNoteV1.safeParse(input.payload.fiadoNote);
    const note = parsed?.data;
    if (parsed && (!note || note.companyId !== input.context.company.id ||
        note.saleUuid !== input.event.entityLocalId || note.saleUuid !== input.payload.uuid ||
        note.customerUuid !== input.payload.customerUuid || this.paymentType(input) !== "fiado" ||
        note.originalCents !== nonNegativeInt(input.payload, ["totalAmountCents", "finalCents", "totalCents", "amountCents"]) ||
        this.saleStatus(input) !== "active")) {
      return {outcome: "rejected", code: "FIADO_NOTE_INVALID", message: "A abertura não corresponde à venda."};
    }
    const localUuid = note?.saleUuid ?? domainIdentityFor(
      input.event,
      input.payload,
      [
        "saleUuid",
        "saleLocalUuid",
        "saleLocalId",
        "uuid",
        "localUuid",
        "localId",
        "id",
      ],
      { preferIdempotencyKey: true },
    );
    if (localUuid == null) {
      return {
        outcome: "rejected",
        code: "LOCAL_ID_REQUIRED",
        message: "sale precisa de entityLocalId, uuid ou localId.",
      };
    }

    const existing = await input.tx.sale.findUnique({
      where: {
        companyId_localUuid: {
          companyId: input.context.company.id,
          localUuid,
        },
      },
    });
    if (existing != null) {
      if (input.payload.creditLedger !== undefined) {
        const accepted = await input.tx.syncEvent.findFirst({where: {
          companyId: input.context.company.id, entity: 'sale', entityServerId: existing.id, status: 'ACCEPTED',
        }, orderBy: {createdAt: 'asc'}, select: {payload: true}});
        const original = asRecord(accepted?.payload);
        const previousLedger = asRecord(original.creditLedger);
        const incomingLedger = asRecord(input.payload.creditLedger);
        if (previousLedger.version !== 1 || incomingLedger.version !== previousLedger.version ||
            incomingLedger.paymentUuid !== previousLedger.paymentUuid ||
            incomingLedger.generationAuthorized !== previousLedger.generationAuthorized ||
            input.payload.immediateReceivedCents !== original.immediateReceivedCents ||
            input.payload.cashSessionUuid !== original.cashSessionUuid ||
            this.paymentMethod(input) !== existing.paymentMethod ||
            existing.creditUsedCents !== input.payload.creditUsedCents ||
            existing.creditGeneratedCents !== input.payload.creditGeneratedCents ||
            existing.customerId !== await this.resolveCustomerId(input)) {
          return {outcome: 'conflict', code: 'SALE_CREDIT_IDENTITY_CONFLICT', message: 'Venda reapresentada diverge do haver original.'};
        }
      }
      if (note) {
        const prior = await input.tx.fiadoNote.findUnique({where: {companyId_saleId: {companyId: note.companyId, saleId: existing.id}}});
        if (!prior || prior.localUuid !== note.localUuid || prior.customerUuid !== note.customerUuid ||
            prior.originalCents !== note.originalCents || prior.openingUuid !== note.openingUuid ||
            prior.openedAt !== note.openedAt || prior.dueAt !== note.dueAt) {
          return {outcome: "conflict", code: "FIADO_NOTE_CONFLICT", message: "A abertura diverge da venda registrada."};
        }
      }
      const existingConversion = await this.convertExistingSaleOrder(
        input,
        existing.id,
      );
      if (existingConversion != null) {
        return existingConversion;
      }
      return { outcome: "duplicate", entityServerId: existing.id };
    }

    const operationalOrder =
      await this.operationalOrderMaterializer.findOrder(input);
    if (operationalOrder != null) {
      const conflict = this.orderConversionConflict(operationalOrder);
      if (conflict != null) {
        return conflict;
      }
    }

    const receiptNumber = firstString(input.payload, [
      "receiptNumber",
      "number",
    ]);
    if (receiptNumber != null) {
      const receiptOwner = await input.tx.sale.findFirst({
        where: {
          companyId: input.context.company.id,
          receiptNumber,
        },
        select: { id: true, localUuid: true },
      });
      if (receiptOwner != null) {
        return {
          outcome: "conflict",
          code: "DUPLICATE_RECEIPT",
          message: "Numero de comprovante ja pertence a outra venda.",
          payload: {
            receiptNumber,
            existingSaleId: receiptOwner.id,
            existingSaleLocalUuid: receiptOwner.localUuid,
          },
        };
      }
    }

    const totalAmountCents =
      nonNegativeInt(input.payload, [
        "totalAmountCents",
        "finalCents",
        "totalCents",
        "amountCents",
      ]) ?? 0;

    const customerId = await this.resolveCustomerId(input);
    if (customerId == null && firstUuid(input.payload, ['customerServerId','customerId']) != null) {
      return { outcome: 'rejected', code: 'CUSTOMER_NOT_AVAILABLE',
        message: 'Cliente não está disponível nesta empresa.' };
    }
    if (customerId == null && firstString(input.payload, ['customerUuid']) != null) {
      return { outcome: 'deferred', code: 'CUSTOMER_DEPENDENCY_PENDING',
        message: 'Aguardando sincronização do cliente da venda.' };
    }
    if (note) {
      const customer = await input.tx.customer.findUnique({where: {companyId_localUuid: {
        companyId: note.companyId, localUuid: note.customerUuid
      }}});
      if (!customer || customer.id !== customerId) {
        return {outcome: "conflict", code: "FIADO_CUSTOMER_MISMATCH", message: "Cliente da nota diverge da venda."};
      }
    }
    const cashSession = await this.findCashSession(input);
    const creditUsed = nonNegativeInt(input.payload, ['creditUsedCents']) ?? 0;
    const creditGenerated = nonNegativeInt(input.payload, ['creditGeneratedCents']) ?? 0;
    const credit = input.payload.creditLedger === undefined ? {} : await prepareSaleCredit(input, {
      customerId, saleType: this.paymentType(input), status: this.saleStatus(input), totalCents: totalAmountCents,
      creditUsed, creditGenerated, cash: cashSession, paymentMethod: this.paymentMethod(input),
    });
    if (credit.result) return credit.result;
    const created = await input.tx.sale.create({
      data: {
        companyId: input.context.company.id,
        cashSessionId: cashSession?.id,
        localUuid,
        customerId,
        sellerUserId: input.context.user.id,
        creditUsedCents: creditUsed,
        creditGeneratedCents: creditGenerated,
        receiptNumber,
        paymentType: this.paymentType(input),
        paymentMethod: this.paymentMethod(input),
        status: this.saleStatus(input),
        totalAmountCents,
        totalCostCents:
          nonNegativeInt(input.payload, ["totalCostCents", "costCents"]) ?? 0,
        soldAt: firstDate(input.payload, ["soldAt", "occurredAt"], new Date()),
        notes: firstString(input.payload, ["notes"]),
      },
    });

    await credit.apply?.(created.id, localUuid);
    if (note) {
      const {version, ...opening} = note;
      await input.tx.fiadoNote.create({data: {...opening, saleId: created.id,
        sourceEventId: input.event.eventId, sourceDeviceId: input.sourceDeviceId ?? input.context.device.id}});
    }
    if (operationalOrder != null) {
      await input.tx.operationalOrder.update({
        where: { id: operationalOrder.id },
        data: {
          status: "converted",
          closedAt: operationalOrder.closedAt ?? new Date(),
          convertedSaleId: created.id,
        },
      });
    }

    return {
      outcome: "accepted",
      entityServerId: created.id,
      materializedAt: created.updatedAt,
    };
  }

  async materializeSaleItem(
    input: SyncMaterializerInput,
  ): Promise<SyncMaterializerResult> {
    if (!["create", "append", "upsert"].includes(input.event.operation)) {
      return {
        outcome: "rejected",
        code: "INVALID_OPERATION",
        message: "saleItem aceita create, append ou upsert nesta etapa.",
      };
    }

    const localUuid = domainIdentityFor(
      input.event,
      input.payload,
      [
        "saleItemLocalId",
        "saleItemUuid",
        "itemLocalId",
        "itemUuid",
        "uuid",
        "localUuid",
        "localId",
        "id",
      ],
      { preferIdempotencyKey: true },
    );
    if (localUuid == null) {
      return {
        outcome: "rejected",
        code: "LOCAL_ID_REQUIRED",
        message: "saleItem precisa de entityLocalId, uuid ou localId.",
      };
    }

    const sale = await this.findSale(input);
    if (sale == null) {
      return {
        outcome: "conflict",
        code: "SALE_NOT_FOUND",
        message: "Venda nao encontrada para materializar item.",
        payload: this.saleLookupPayload(input),
      };
    }

    const quantityMil = positiveInt(input.payload, ["quantityMil", "quantity"]);
    if (quantityMil == null) {
      return {
        outcome: "rejected",
        code: "INVALID_QUANTITY",
        message: "saleItem precisa de quantidade positiva.",
      };
    }

    const existing = await input.tx.saleItem.findUnique({
      where: {
        saleId_localUuid: {
          saleId: sale.id,
          localUuid,
        },
      },
    });
    if (existing != null) {
      return { outcome: "duplicate", entityServerId: existing.id };
    }

    const invalidProductRemote = invalidRemoteIdentity(input.payload, [
      "productId",
      "productServerId",
    ]);
    if (invalidProductRemote != null) {
      return {
        outcome: "rejected",
        code: "INVALID_REMOTE_ID",
        message:
          `${invalidProductRemote.field} precisa ser um UUID remoto valido; ` +
          "IDs locais devem ser enviados apenas em productLocalId.",
        details: {
          entity: input.event.entity,
          operation: input.event.operation,
          entityLocalId: input.event.entityLocalId,
          field: invalidProductRemote.field,
          value: invalidProductRemote.value,
          productLocalId: firstIdentity(input.payload, ["productLocalId"]),
        },
      };
    }

    const productId = await this.resolveProductId(input);
    if (productId == null) {
      return {
        outcome: "conflict",
        code: "PRODUCT_NOT_FOUND",
        message:
          "Produto remoto nao encontrado para item de venda operacional.",
        payload: {
          entity: input.event.entity,
          operation: input.event.operation,
          entityLocalId: input.event.entityLocalId,
          productId: firstString(input.payload, [
            "productId",
            "productServerId",
          ]),
          productLocalId: firstIdentity(input.payload, ["productLocalId"]),
        },
      };
    }
    const totalPriceCents =
      nonNegativeInt(input.payload, ["totalPriceCents", "subtotalCents"]) ?? 0;
    const created = await input.tx.saleItem.create({
      data: {
        saleId: sale.id,
        localUuid,
        productId,
        productNameSnapshot:
          firstString(input.payload, ["productNameSnapshot", "productName"]) ??
          "Produto operacional",
        quantityMil,
        unitPriceCents:
          nonNegativeInt(input.payload, ["unitPriceCents", "priceCents"]) ?? 0,
        totalPriceCents,
        unitCostCents: nonNegativeInt(input.payload, ["unitCostCents"]) ?? 0,
        totalCostCents: nonNegativeInt(input.payload, ["totalCostCents"]) ?? 0,
        unitMeasure: firstString(input.payload, [
          "unitMeasure",
          "unitMeasureSnapshot",
        ]),
        productType: firstString(input.payload, [
          "productType",
          "productTypeSnapshot",
        ]),
      },
    });

    return {
      outcome: "accepted",
      entityServerId: created.id,
      materializedAt: created.updatedAt,
    };
  }

  async findSale(input: SyncMaterializerInput) {
    const saleId =
      (isUuid(input.event.entityServerId)
        ? input.event.entityServerId
        : null) ?? firstUuid(input.payload, ["saleId", "saleServerId"]);
    if (saleId != null) {
      const sale = await input.tx.sale.findFirst({
        where: {
          id: saleId,
          companyId: input.context.company.id,
        },
      });
      if (sale != null) {
        return sale;
      }
    }

    const localUuid = firstIdentity(input.payload, [
      "saleUuid",
      "saleLocalUuid",
      "saleLocalId",
    ]);
    if (localUuid != null) {
      return input.tx.sale.findUnique({
        where: {
          companyId_localUuid: {
            companyId: input.context.company.id,
            localUuid,
          },
        },
      });
    }

    if (input.event.entity === "sale") {
      const eventLocalUuid = domainIdentityFor(
        input.event,
        input.payload,
        [
          "saleUuid",
          "saleLocalUuid",
          "saleLocalId",
          "uuid",
          "localUuid",
          "localId",
          "id",
        ],
        { preferIdempotencyKey: true },
      );
      if (eventLocalUuid != null) {
        return input.tx.sale.findUnique({
          where: {
            companyId_localUuid: {
              companyId: input.context.company.id,
              localUuid: eventLocalUuid,
            },
          },
        });
      }
    }

    return null;
  }

  private async resolveCustomerId(input: SyncMaterializerInput) {
    const customerId = firstUuid(input.payload, [
      "customerId",
      "customerServerId",
    ]);
    const customerUuid = firstString(input.payload, ['customerUuid']);
    if (customerId == null && customerUuid == null) return null;
    const customer = await input.tx.customer.findFirst({
      where: {
        ...(customerId ? { id: customerId } : { localUuid: customerUuid! }),
        companyId: input.context.company.id,
        isActive: true,
        deletedAt: null,
      },
      select: { id: true },
    });
    return customer?.id ?? null;
  }

  private async resolveProductId(input: SyncMaterializerInput) {
    const productId = firstUuid(input.payload, [
      "productId",
      "productServerId",
    ]);
    if (productId == null) {
      return null;
    }
    const product = await input.tx.product.findFirst({
      where: {
        id: productId,
        companyId: input.context.company.id,
        deletedAt: null,
      },
      select: { id: true },
    });
    return product?.id ?? null;
  }

  private async findCashSession(input: SyncMaterializerInput) {
    const cashSessionId = firstUuid(input.payload, [
      "cashSessionId",
      "cashSessionServerId",
    ]);
    if (cashSessionId != null) {
      return input.tx.cashSession.findFirst({
        where: { id: cashSessionId, companyId: input.context.company.id },
      });
    }

    const localUuid = firstIdentity(input.payload, [
      "cashSessionUuid",
      "cashSessionLocalId",
    ]);
    if (localUuid == null) {
      return null;
    }
    return input.tx.cashSession.findUnique({
      where: {
        companyId_localUuid: {
          companyId: input.context.company.id,
          localUuid,
        },
      },
    });
  }

  private saleLookupPayload(input: SyncMaterializerInput) {
    return {
      entityLocalId: input.event.entityLocalId,
      entityServerId: input.event.entityServerId,
      saleId: firstString(input.payload, ["saleId", "saleServerId"]),
      saleUuid: firstIdentity(input.payload, ["saleUuid", "saleLocalId"]),
    };
  }

  private paymentType(input: SyncMaterializerInput) {
    const value = firstString(input.payload, ["paymentType", "saleType"]);
    return value === "fiado" ? "fiado" : "vista";
  }

  private paymentMethod(input: SyncMaterializerInput) {
    return (
      firstString(input.payload, ["paymentMethod"]) ??
      (this.paymentType(input) === "fiado" ? "fiado" : "dinheiro")
    );
  }

  private saleStatus(input: SyncMaterializerInput) {
    const status = firstString(input.payload, ["status", "state"]);
    return status === "canceled" || status === "cancelada"
      ? "canceled"
      : "active";
  }

  private authorizeSale(input: SyncMaterializerInput) {
    const createPermission = requireSyncPermission(
      input,
      "sales.create",
      "Voce nao tem permissao para criar venda.",
    );
    if (createPermission != null) {
      return createPermission;
    }

    if (this.saleStatus(input) === "canceled") {
      return requireSyncPermission(
        input,
        "sales.cancel",
        "Voce nao tem permissao para cancelar venda.",
      );
    }

    return null;
  }

  private async convertExistingSaleOrder(
    input: SyncMaterializerInput,
    saleId: string,
  ): Promise<SyncMaterializerResult | null> {
    const operationalOrder =
      await this.operationalOrderMaterializer.findOrder(input);
    if (operationalOrder == null) {
      return null;
    }

    const conflict = this.orderConversionConflict(operationalOrder, saleId);
    if (conflict != null) {
      return conflict;
    }

    if (operationalOrder.convertedSaleId === saleId) {
      return null;
    }

    const converted = await input.tx.operationalOrder.update({
      where: { id: operationalOrder.id },
      data: {
        status: "converted",
        closedAt: operationalOrder.closedAt ?? new Date(),
        convertedSaleId: saleId,
      },
    });

    return {
      outcome: "accepted",
      entityServerId: saleId,
      materializedAt: converted.updatedAt,
    };
  }

  private orderConversionConflict(
    order: {
      id: string;
      localUuid: string;
      status: string;
      cancelledAt: Date | null;
      convertedSaleId: string | null;
    },
    saleId?: string,
  ): SyncMaterializerResult | null {
    if (
      order.cancelledAt != null ||
      ["canceled", "cancelled"].includes(order.status)
    ) {
      return this.orderImmutableConflict(
        order,
        "Pedido operacional cancelado nao pode virar venda.",
      );
    }

    if (
      order.status === "converted" &&
      (saleId == null || order.convertedSaleId !== saleId)
    ) {
      return this.orderImmutableConflict(
        order,
        "Pedido operacional convertido nao pode ser alterado.",
      );
    }

    if (order.convertedSaleId != null && order.convertedSaleId !== saleId) {
      return this.orderImmutableConflict(
        order,
        "Pedido operacional ja foi convertido em outra venda.",
      );
    }

    return null;
  }

  private orderImmutableConflict(
    order: {
      id: string;
      localUuid: string;
      status: string;
      convertedSaleId: string | null;
    },
    message: string,
  ): SyncMaterializerResult {
    return {
      outcome: "conflict",
      code: "OPERATIONAL_ORDER_IMMUTABLE",
      message,
      payload: {
        operationalOrderId: order.id,
        operationalOrderLocalId: order.localUuid,
        status: order.status,
        convertedSaleId: order.convertedSaleId,
      },
    };
  }
}
