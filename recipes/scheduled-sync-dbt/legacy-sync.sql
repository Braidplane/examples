\set ON_ERROR_STOP on
BEGIN;
LOCK TABLE migration_legacy.checkpoint IN EXCLUSIVE MODE;
INSERT INTO migration_legacy.orders (id, change_id, amount)
SELECT id, change_id, amount FROM migration_source.orders
WHERE change_id > (SELECT watermark FROM migration_legacy.checkpoint)
  AND change_id <= :'upper'::bigint
ON CONFLICT (id) DO UPDATE
SET change_id = EXCLUDED.change_id, amount = EXCLUDED.amount
WHERE migration_legacy.orders.change_id < EXCLUDED.change_id;

UPDATE migration_legacy.checkpoint
SET watermark = GREATEST(watermark, COALESCE((SELECT max(change_id) FROM migration_legacy.orders), 0));
COMMIT;
