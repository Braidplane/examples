\set ON_ERROR_STOP on
BEGIN;
CREATE SCHEMA migration_source;
CREATE SCHEMA migration_legacy;
CREATE SCHEMA migration_candidate;
CREATE TABLE migration_source.orders (
    id text PRIMARY KEY,
    change_id bigint NOT NULL UNIQUE,
    amount integer NOT NULL CHECK (amount >= 0)
);
CREATE TABLE migration_legacy.orders (LIKE migration_source.orders INCLUDING ALL);
CREATE TABLE migration_candidate.orders (LIKE migration_source.orders INCLUDING ALL);

INSERT INTO migration_source.orders VALUES
    ('outside-window', 0, 900),
    ('order-a', 1, 100),
    ('order-b', 2, 200),
    ('order-c', 3, 300),
    ('order-d', 4, 400);

-- Keep a separate legacy checkpoint even while the candidate is active.
CREATE TABLE migration_legacy.checkpoint (watermark bigint NOT NULL);
INSERT INTO migration_legacy.checkpoint VALUES (0);
COMMIT;
