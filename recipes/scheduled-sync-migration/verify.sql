\set ON_ERROR_STOP on
WITH expected AS (
    SELECT id, change_id, amount FROM migration_source.orders
    WHERE change_id > 0 AND change_id <= :'upper'::bigint
),
actual AS (
    SELECT id, change_id, amount FROM :"raw_schema".orders
),
missing AS (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual),
unexpected AS (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected),
duplicates AS (SELECT id FROM actual GROUP BY id HAVING count(*) > 1)
SELECT (SELECT count(*) FROM expected) AS expected_rows,
       (SELECT count(*) FROM actual) AS actual_rows,
       (SELECT count(*) FROM missing) AS missing,
       (SELECT count(*) FROM unexpected) AS unexpected,
       (SELECT count(*) FROM duplicates) AS duplicate_keys,
       NOT EXISTS (SELECT FROM missing UNION ALL SELECT FROM unexpected) AND
       NOT EXISTS (SELECT FROM duplicates) AS matched
\gset
\echo :raw_schema expected=:expected_rows actual=:actual_rows missing=:missing unexpected=:unexpected duplicate_keys=:duplicate_keys
\if :matched
\else
    SELECT 1 / 0 AS destination_mismatch;
\endif
