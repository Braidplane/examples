#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

prefix=${1:?Give this rehearsal a unique run-slug prefix}
: "${PGHOST:?Set the PostgreSQL host}" "${PGPORT:?Set the PostgreSQL port}"
: "${PGUSER:?Set the PostgreSQL user}"
[[ ${PGDATABASE:-} == migration_305_sync ]] || { echo 'Use a fresh disposable migration_305_sync database' >&2; exit 2; }

sql() { psql -X -v ON_ERROR_STOP=1 "$@"; }
verify() { sql -v "raw_schema=migration_$1" -v "upper=$2" -f verify.sql; }
check_run() {
    braidplane pipeline run get "$prefix-$1" -o json |
        jq -e --arg status "$2" --arg mode "$3" --arg checkpoint "$4" '
          .metadata | select(.status == $status and .incremental.mode == $mode
                             and .incremental.checkpoint_status == $checkpoint) |
          {run_slug, status, pipeline_version_spec_hash, incremental}
        '
}

sql -v upper=3 -f legacy-sync.sql
./run-candidate.sh "$prefix-shadow" backfill
check_run shadow succeeded backfill skipped
verify legacy 3
verify candidate 3

./run-candidate.sh "$prefix-replay" backfill
check_run replay succeeded backfill skipped
verify candidate 3

braidplane pipeline bootstrap scheduled-sync-migration --request-slug "$prefix-cutover" \
    --confirm-environment "$BRAIDPLANE_ENVIRONMENT" --seeds-json '{"read-orders":{"value":3}}'

sql <<'SQL'
UPDATE migration_source.orders SET change_id = 5, amount = 125 WHERE id = 'order-a';
SQL
./run-candidate.sh "$prefix-first"
check_run first succeeded incremental committed
verify candidate 5
[[ $(sql -Atc 'SELECT watermark FROM migration_legacy.checkpoint') == 3 ]]

# Force a real sink rejection after the source reads change 6.
sql <<'SQL'
INSERT INTO migration_source.orders VALUES ('order-e', 6, 500);
ALTER TABLE migration_candidate.orders ADD CONSTRAINT rehearsal_rejection CHECK (change_id < 6);
SQL
if ./run-candidate.sh "$prefix-failure"; then
    echo 'Expected the candidate sync to fail' >&2
    exit 1
fi
check_run failure failed incremental blocked
verify candidate 5
[[ $(sql -Atc 'SELECT watermark FROM migration_legacy.checkpoint') == 3 ]]

# Restore the scheduler's legacy path and catch it up from its own watermark.
sql -v upper=6 -f legacy-sync.sql
verify legacy 6
[[ $(sql -Atc 'SELECT watermark FROM migration_legacy.checkpoint') == 6 ]]
sql -c 'ALTER TABLE migration_candidate.orders DROP CONSTRAINT rehearsal_rejection'
