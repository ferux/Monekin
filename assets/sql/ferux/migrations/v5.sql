CREATE TABLE ferux_card_aliases (
    account_id TEXT NOT NULL REFERENCES ferux_accounts(account_id) ON DELETE CASCADE,
    position INTEGER NOT NULL CHECK (typeof(position) = 'integer' AND position >= 0),
    card_last_four TEXT NOT NULL CHECK (
        typeof(card_last_four) = 'text'
        AND instr(card_last_four, char(0)) = 0
        AND card_last_four GLOB '[0-9][0-9][0-9][0-9]'
    ),
    PRIMARY KEY (account_id, position),
    UNIQUE (account_id, card_last_four)
);
