import type { Prisma } from '@prisma/client';

export async function confirmedFiadoBalance(
  db: Pick<Prisma.TransactionClient, '$queryRaw'>,
  companyId: string,
  saleId: string,
  originalCents: number,
) {
  return (await confirmedFiadoSnapshot(db, companyId, saleId, originalCents)).confirmedOpenCents;
}

/** Read payments and their financial and cash evidence in one database snapshot. */
export async function confirmedFiadoSnapshot(
  db: Pick<Prisma.TransactionClient, '$queryRaw'>,
  companyId: string,
  saleId: string,
  originalCents: number,
) {
  const [ledger] = await db.$queryRaw<Array<{ paid: bigint; revision: bigint; verified: boolean }>>`
    WITH payments AS (
      SELECT * FROM "FiadoPayment" WHERE "companyId" = ${companyId} AND "saleId" = ${saleId}
    ), financial AS (
      SELECT * FROM "FinancialEvent"
      WHERE "companyId" = ${companyId} AND "saleId" = ${saleId} AND "eventType" = 'fiado_payment'
    ), reversals AS (
      SELECT * FROM "FinancialEvent"
      WHERE "companyId" = ${companyId} AND "saleId" = ${saleId} AND "eventType" = 'fiado_payment_reversal'
    ), adjustments AS (
      SELECT * FROM "FinancialEvent"
      WHERE "companyId" = ${companyId} AND "saleId" = ${saleId} AND "eventType" = 'audited_debt_adjustment'
    )
    SELECT ((SELECT COALESCE(SUM("amountCents"), 0) FROM payments)
          + (SELECT COALESCE(SUM("amountCents"), 0) FROM reversals)
          - (SELECT COALESCE(SUM("amountCents"), 0) FROM adjustments)) AS paid,
      ((SELECT COUNT(*) FROM payments) + (SELECT COUNT(*) FROM reversals) + (SELECT COUNT(*) FROM adjustments)) AS revision,
      NOT EXISTS (
        SELECT 1 FROM payments p FULL JOIN financial f ON f."localUuid" = p."localUuid"
        WHERE p.id IS NULL OR f.id IS NULL OR f."amountCents" <> p."amountCents"
          OR f."paymentType" IS DISTINCT FROM p."paymentMethod"
          OR NOT EXISTS (
            SELECT 1 FROM "CashPaymentLink" l
            JOIN "CashEvent" c ON c."companyId" = l."companyId" AND c.id = l."cashEventId"
            WHERE l."companyId" = ${companyId} AND l."financialEventId" = f.id
              AND c."eventType" = 'recebimento_fiado' AND c."amountCents" = p."amountCents"
              AND c."paymentMethod" = p."paymentMethod"
          )
      ) AND NOT EXISTS (
        SELECT 1 FROM reversals r LEFT JOIN payments p ON r."localUuid" = 'fiado-reversal:' || p.id
        WHERE p.id IS NULL OR r."amountCents" <> -p."amountCents" OR
          (
            r."paymentType" IN ('pix', 'cartao') AND r.metadata->>'refundMethod' = r."paymentType" AND
            r.metadata->>'refundConfirmed' = 'true' AND length(r.metadata->>'refundReference') > 0
            AND r.metadata->>'originalPaymentUuid' = p."localUuid"
          ) IS NOT TRUE AND NOT EXISTS (
            SELECT 1 FROM "CashPaymentLink" l
            JOIN "CashEvent" c ON c."companyId" = l."companyId" AND c.id = l."cashEventId"
            WHERE l."companyId" = ${companyId} AND l."financialEventId" = r.id
              AND c."eventType" = 'estorno_recebimento_fiado' AND c."amountCents" = r."amountCents"
              AND c."paymentMethod" = r."paymentType"
          )
      ) AS verified`;
  const valid = ledger.verified && ledger.paid >= 0n && ledger.paid <= BigInt(originalCents);
  return {confirmedOpenCents: valid ? originalCents - Number(ledger.paid) : null,
    confirmedLedgerRevision: Number(ledger.revision)};
}
