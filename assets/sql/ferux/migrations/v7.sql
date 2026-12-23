-- v6 did not retain the currency codes. Mark reconstructed units explicitly.
CREATE TABLE ferux_snapshot_prices_v7 (
    snapshot_id TEXT NOT NULL,
    security_id TEXT NOT NULL,
    price REAL NOT NULL CHECK (price > 0),
    rate REAL NOT NULL CHECK (rate > 0),
    security_currency TEXT NOT NULL,
    account_currency TEXT NOT NULL,
    currencies_inferred INTEGER NOT NULL DEFAULT 0 CHECK (currencies_inferred IN (0, 1)),
    PRIMARY KEY (snapshot_id, security_id)
);

INSERT INTO ferux_snapshot_prices_v7
    (snapshot_id, security_id, price, rate, security_currency, account_currency, currencies_inferred)
SELECT p.snapshot_id, p.security_id, p.price, p.rate, s.currencyId, a.currencyId, 1
FROM ferux_snapshot_prices p
JOIN holdingSnapshots h ON h.snapshotID = p.snapshot_id AND h.securityID = p.security_id
JOIN accountSnapshots snap ON snap.id = h.snapshotID
JOIN accounts a ON a.id = snap.accountID
JOIN securities s ON s.id = h.securityID;

DROP TABLE ferux_snapshot_prices;
ALTER TABLE ferux_snapshot_prices_v7 RENAME TO ferux_snapshot_prices;
