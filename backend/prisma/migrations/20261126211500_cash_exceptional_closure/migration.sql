ALTER TABLE "CashClosureRequest"
  DROP CONSTRAINT "CashClosureRequest_status_check",
  ADD CONSTRAINT "CashClosureRequest_status_check"
    CHECK ("status" IN ('PENDING_SYNC', 'REVIEW_REQUIRED', 'CLOSED', 'SUPERSEDED', 'CLOSED_WITH_PENDING_RECONCILIATION')) NOT VALID;

ALTER TABLE "CashClosureRequest" VALIDATE CONSTRAINT "CashClosureRequest_status_check";
