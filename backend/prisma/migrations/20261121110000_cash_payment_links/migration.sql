-- Additive: do not infer links for existing financial records.
CREATE UNIQUE INDEX "FinancialEvent_companyId_id_key" ON "FinancialEvent"("companyId", "id");
CREATE UNIQUE INDEX "CashEvent_companyId_id_key" ON "CashEvent"("companyId", "id");
CREATE TABLE "CashPaymentLink" (
    "id" TEXT NOT NULL,
    "companyId" TEXT NOT NULL,
    "financialEventId" TEXT NOT NULL,
    "cashEventId" TEXT NOT NULL,
    "actorUserId" TEXT NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT "CashPaymentLink_pkey" PRIMARY KEY ("id"),
    CONSTRAINT "CashPaymentLink_companyId_financialEventId_fkey"
      FOREIGN KEY ("companyId", "financialEventId") REFERENCES "FinancialEvent"("companyId", "id") ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT "CashPaymentLink_companyId_cashEventId_fkey"
      FOREIGN KEY ("companyId", "cashEventId") REFERENCES "CashEvent"("companyId", "id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE UNIQUE INDEX "CashPaymentLink_companyId_financialEventId_key" ON "CashPaymentLink"("companyId", "financialEventId");
CREATE UNIQUE INDEX "CashPaymentLink_companyId_cashEventId_key" ON "CashPaymentLink"("companyId", "cashEventId");
