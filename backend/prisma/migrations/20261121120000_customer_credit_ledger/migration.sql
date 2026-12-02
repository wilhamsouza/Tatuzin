-- No historical balance is inferred: accounts start uninitialized.
CREATE TABLE "CustomerCreditAccount" (
  "id" TEXT NOT NULL,
  "companyId" TEXT NOT NULL,
  "customerLocalUuid" TEXT NOT NULL,
  "state" TEXT NOT NULL DEFAULT 'UNINITIALIZED',
  "balanceCents" INTEGER NOT NULL DEFAULT 0,
  "revision" INTEGER NOT NULL DEFAULT 0,
  "initializedAt" TIMESTAMP(3),
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "updatedAt" TIMESTAMP(3) NOT NULL,
  CONSTRAINT "CustomerCreditAccount_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "CustomerCreditAccount_state_check" CHECK (
    ("state" = 'UNINITIALIZED' AND "initializedAt" IS NULL AND "balanceCents" = 0 AND "revision" = 0)
    OR ("state" = 'ACTIVE' AND "initializedAt" IS NOT NULL AND "balanceCents" >= 0 AND "revision" >= 1)
  ),
  CONSTRAINT "CustomerCreditAccount_customer_fkey" FOREIGN KEY ("companyId", "customerLocalUuid")
    REFERENCES "Customer"("companyId", "localUuid") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE UNIQUE INDEX "CustomerCreditAccount_companyId_id_key" ON "CustomerCreditAccount"("companyId", "id");
CREATE UNIQUE INDEX "CustomerCreditAccount_companyId_customerLocalUuid_key" ON "CustomerCreditAccount"("companyId", "customerLocalUuid");
CREATE TABLE "CustomerCreditEntry" (
  "id" TEXT NOT NULL,
  "companyId" TEXT NOT NULL,
  "accountId" TEXT NOT NULL,
  "operationId" TEXT NOT NULL,
  "kind" TEXT NOT NULL,
  "deltaCents" INTEGER NOT NULL,
  "balanceBeforeCents" INTEGER NOT NULL,
  "balanceAfterCents" INTEGER NOT NULL,
  "accountRevision" INTEGER NOT NULL,
  "actorUserId" TEXT NOT NULL,
  "deviceId" TEXT NOT NULL,
  "reason" TEXT,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "CustomerCreditEntry_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "CustomerCreditEntry_balance_check" CHECK (
    "balanceBeforeCents" >= 0 AND "balanceAfterCents" >= 0 AND "accountRevision" >= 1
    AND "balanceBeforeCents"::bigint + "deltaCents"::bigint = "balanceAfterCents"::bigint
  ),
  CONSTRAINT "CustomerCreditEntry_account_fkey" FOREIGN KEY ("companyId", "accountId")
    REFERENCES "CustomerCreditAccount"("companyId", "id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE UNIQUE INDEX "CustomerCreditEntry_companyId_operationId_key" ON "CustomerCreditEntry"("companyId", "operationId");
CREATE UNIQUE INDEX "CustomerCreditEntry_companyId_accountId_accountRevision_key" ON "CustomerCreditEntry"("companyId", "accountId", "accountRevision");
CREATE INDEX "CustomerCreditEntry_companyId_accountId_createdAt_idx" ON "CustomerCreditEntry"("companyId", "accountId", "createdAt");
