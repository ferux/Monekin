CREATE TABLE ferux_transaction_links (
    child_id TEXT PRIMARY KEY NOT NULL,
    parent_id TEXT NOT NULL CHECK (parent_id <> child_id)
);

CREATE INDEX ferux_links_by_parent ON ferux_transaction_links(parent_id);

CREATE TRIGGER ferux_link_depth BEFORE INSERT ON ferux_transaction_links
WHEN EXISTS (SELECT 1 FROM ferux_transaction_links WHERE child_id = NEW.parent_id)
  OR EXISTS (SELECT 1 FROM ferux_transaction_links WHERE parent_id = NEW.child_id)
BEGIN
    SELECT RAISE(ABORT, 'Transaction groups have one level');
END;

CREATE TABLE ferux_snapshot_prices (
    snapshot_id TEXT NOT NULL,
    security_id TEXT NOT NULL,
    price REAL NOT NULL CHECK (price > 0),
    rate REAL NOT NULL CHECK (rate > 0),
    PRIMARY KEY (snapshot_id, security_id)
);
