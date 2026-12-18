CREATE TABLE ferux_accounts (
    account_id TEXT PRIMARY KEY NOT NULL,
    card_last_four TEXT CHECK (
        card_last_four IS NULL OR card_last_four GLOB '[0-9][0-9][0-9][0-9]'
    ),
    include_in_available INTEGER NOT NULL DEFAULT 1 CHECK (
        include_in_available IN (0, 1)
    )
);
