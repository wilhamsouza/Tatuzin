import { fiadoNoteV1 } from "./sale.materializer";
import { asRecord } from "./payload-utils";
import { requireSyncPermission } from "./sync-authorization";
import type { SyncMaterializerInput, SyncMaterializerResult } from "./materializer.types";

export async function recoverFiadoOpening(input: SyncMaterializerInput): Promise<SyncMaterializerResult> {
  const { tx, context, payload, event } = input;
  const denied = requireSyncPermission(input, "sales.create", "Sem permissão para conferir venda.");
  if (denied) return denied;
  const companyId = context.company.id;
  const deviceId = input.sourceDeviceId ?? context.device.id;
  const conflict = { outcome: "conflict", code: "FIADO_OPENING_REVIEW_REQUIRED",
    message: "A abertura histórica requer conferência administrativa." } as const;
  // Deferred materialization must retain the original session, including legacy nulls.
  const sessionId = input.sourceSessionId === undefined ? context.originSessionId : input.sourceSessionId;
  if (!sessionId) return conflict;
  const evidence = asRecord(payload.fiadoNote);
  if (evidence.companyId !== undefined && evidence.companyId !== companyId) return conflict;
  const parsed = fiadoNoteV1.safeParse({...evidence, companyId});
  if (!parsed.success || event.operation !== "create" || parsed.data.localUuid !== event.entityLocalId ||
      typeof payload.originEventId !== "string") return conflict;
  const {version, ...note} = parsed.data;
  const origin = await tx.syncEvent.findUnique({where: {companyId_deviceId_eventId:
    {companyId, deviceId, eventId: payload.originEventId}}});
  if (!origin || origin.originSessionId !== sessionId || origin.status !== "ACCEPTED" || !origin.entityServerId || origin.entity !== "sale" ||
      origin.operation !== "create" || origin.entityLocalId !== note.saleUuid) return conflict;
  await tx.$queryRaw`SELECT "id" FROM "Sale" WHERE "companyId"=${companyId} AND "id"=${origin.entityServerId} FOR UPDATE`;
  const original = asRecord(origin.payload);
  const sale = await tx.sale.findFirst({where:{id:origin.entityServerId,companyId},include:{customer:true,fiadoNotes:true}});
  if (!sale || original.fiadoNote !== undefined || original.uuid !== note.saleUuid ||
      original.saleType !== "fiado" || original.customerUuid !== note.customerUuid ||
      original.finalCents !== note.originalCents || original.soldAt !== note.openedAt ||
      !sale.receiptNumber || sale.receiptNumber !== original.receiptNumber ||
      sale.paymentType !== "fiado" || sale.status !== "active" || sale.totalAmountCents !== note.originalCents ||
      sale.customer?.companyId !== companyId || sale.customer.localUuid !== note.customerUuid) return conflict;
  const existing = sale.fiadoNotes[0];
  if (existing) {
    if (Object.entries(note).every(([k,v]) => existing[k as keyof typeof existing] === v)) {
      return {outcome:"duplicate",entityServerId:sale.id};
    }
    return conflict;
  }
  // Only accepted receipt events can replay a historical payment on a fresh device.
  const ambiguous = await tx.$queryRaw<Array<{id:string}>>`
    SELECT p.id FROM "FiadoPayment" p WHERE p."companyId"=${companyId} AND p."saleId"=${sale.id}
    AND NOT EXISTS (SELECT 1 FROM "SyncEvent" e WHERE e."companyId"=p."companyId"
      AND e.entity='fiadoReceipt' AND e.status='ACCEPTED' AND e."entityServerId"=p.id)
    UNION ALL
    SELECT f.id FROM "FinancialEvent" f WHERE f."companyId"=${companyId} AND f."saleId"=${sale.id}
      AND f."eventType"='fiado_payment' AND NOT EXISTS (SELECT 1 FROM "FiadoPayment" p
        WHERE p."companyId"=f."companyId" AND p."saleId"=f."saleId" AND p."localUuid"=f."localUuid"
          AND p."amountCents"=f."amountCents" AND p."paymentMethod"=f."paymentType") LIMIT 1`;
  if (ambiguous.length) return conflict;
  const collision = await tx.fiadoNote.findFirst({where:{companyId,OR:[
    {localUuid:note.localUuid},{openingUuid:note.openingUuid},{saleUuid:note.saleUuid}]}});
  const otherSale = await tx.sale.findUnique({where:{companyId_localUuid:{companyId,localUuid:note.saleUuid}}});
  if (collision || (otherSale && otherSale.id !== sale.id)) return conflict;
  await tx.fiadoNote.create({data:{...note,saleId:sale.id,sourceEventId:event.eventId,sourceDeviceId:deviceId}});
  return {outcome:"accepted",entityServerId:sale.id};
}
