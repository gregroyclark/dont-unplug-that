-- Opaque completion receipts let a device retry a lost deletion response after
-- the user/session rows are gone. No account identifiers or tokens are retained.
CREATE TABLE account_deletion_receipts (
  receipt_hash TEXT PRIMARY KEY,
  completed_at_ms INTEGER NOT NULL
);
