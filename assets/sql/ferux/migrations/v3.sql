CREATE TABLE ferux_transactions (
    transaction_id TEXT PRIMARY KEY NOT NULL,
    currency_code TEXT NOT NULL,
    original_amount REAL NOT NULL CHECK (original_amount > 0),
    estimated INTEGER NOT NULL DEFAULT 0 CHECK (estimated IN (0, 1))
);
