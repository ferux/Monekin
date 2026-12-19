ALTER TABLE ferux_accounts ADD COLUMN is_card INTEGER NOT NULL DEFAULT 0
    CHECK (is_card IN (0, 1));
UPDATE ferux_accounts SET is_card = 1 WHERE card_last_four IS NOT NULL;

CREATE TABLE ferux_vacations (
    tag_id TEXT PRIMARY KEY NOT NULL,
    start_date TEXT NOT NULL CHECK (date(start_date, '+0 days') IS start_date),
    end_date TEXT NOT NULL CHECK (date(end_date, '+0 days') IS end_date),
    CHECK (start_date <= end_date)
);
