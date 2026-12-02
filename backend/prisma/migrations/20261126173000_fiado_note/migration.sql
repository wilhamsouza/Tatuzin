-- CreateTable
CREATE TABLE "FiadoNote" (
    "companyId" TEXT NOT NULL,
    "localUuid" TEXT NOT NULL,
    "saleId" TEXT NOT NULL,
    "saleUuid" TEXT NOT NULL,
    "customerUuid" TEXT NOT NULL,
    "openingUuid" TEXT NOT NULL,
    "originalCents" INTEGER NOT NULL,
    "dueAt" TEXT NOT NULL,
    "openedAt" TEXT NOT NULL,
    "sourceDeviceId" TEXT NOT NULL,
    "sourceEventId" TEXT NOT NULL,

    CONSTRAINT "FiadoNote_pkey" PRIMARY KEY ("companyId","localUuid")
);

-- CreateIndex
CREATE UNIQUE INDEX "FiadoNote_companyId_saleId_key" ON "FiadoNote"("companyId", "saleId");

-- CreateIndex
CREATE UNIQUE INDEX "FiadoNote_companyId_openingUuid_key" ON "FiadoNote"("companyId", "openingUuid");

-- CreateIndex
CREATE UNIQUE INDEX "FiadoNote_companyId_saleUuid_key" ON "FiadoNote"("companyId", "saleUuid");

-- CreateIndex
CREATE UNIQUE INDEX "Sale_companyId_id_key" ON "Sale"("companyId", "id");

-- AddForeignKey
ALTER TABLE "FiadoNote" ADD CONSTRAINT "FiadoNote_companyId_saleId_fkey" FOREIGN KEY ("companyId", "saleId") REFERENCES "Sale"("companyId", "id") ON DELETE CASCADE ON UPDATE CASCADE;

-- AddForeignKey
ALTER TABLE "FiadoNote" ADD CONSTRAINT "FiadoNote_companyId_customerUuid_fkey" FOREIGN KEY ("companyId", "customerUuid") REFERENCES "Customer"("companyId", "localUuid") ON DELETE CASCADE ON UPDATE CASCADE;

-- Historical openings require verified source-device evidence; this migration only creates the schema.
