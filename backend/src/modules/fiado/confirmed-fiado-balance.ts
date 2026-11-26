import type { Prisma } from '@prisma/client';

/** Read payments and their financial and cash evidence in one database snapshot. */
export async function confirmedFiadoBalance(
  db: Pick<Prisma.TransactionClient, '$queryRaw'>,
  companyId: string,
  saleId: string,
  originalCents: number,
): Promise<number | null> {
  const [ledger] = await db.$queryRaw<Array<{ paid: bigint; verified: boolean }>>`
    WITH payments AS (
      SELECT * FROM "FiadoPayment" WHERE "companyId" = ${companyId} AND "saleId" = ${saleId}
    ), financial AS (
      SELECT * FROM "FinancialEvent"
      WHERE "companyId" = ${companyId} AND "saleId" = ${saleId} AND "eventType" = 'fiado_payment'
    )
    SELECT (SELECT COALESCE(SUM("amountCents"), 0) FROM payments) AS paid,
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
      ) AS verified`;
  if (!ledger.verified || ledger.paid < 0n || ledger.paid > BigInt(originalCents)) return null;
  return originalCents - Number(ledger.paid);
}
