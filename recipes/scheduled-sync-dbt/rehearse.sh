#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

prefix=${1:?Give this rehearsal a unique run-slug prefix}
: "${PGHOST:?Set the PostgreSQL host}" "${PGPORT:?Set the PostgreSQL port}"
: "${PGUSER:?Set the PostgreSQL user}"
[[ ${PGDATABASE:-} == migration_305 ]] || { echo 'Use a fresh disposable migration_305 database' >&2; exit 2; }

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

./job.sh legacy "$prefix-legacy" 3
./job.sh shadow "$prefix-shadow"
check_run shadow succeeded backfill skipped
verify legacy 3
verify candidate 3
verify shadow_reporting 3
verify reporting 3

./job.sh shadow "$prefix-replay"
check_run replay succeeded backfill skipped
verify candidate 3

braidplane pipeline bootstrap scheduled-sync-dbt --request-slug "$prefix-cutover" \
    --confirm-environment "$BRAIDPLANE_ENVIRONMENT" --seeds-json '{"read-orders":{"value":3}}'

sql <<'SQL'
UPDATE migration_source.orders SET change_id = 4, amount = 125 WHERE id = 'order-a';
INSERT INTO migration_source.orders VALUES ('order-d', 5, 400);
SQL
./job.sh candidate "$prefix-first"
check_run first succeeded incremental committed
verify candidate 5
verify reporting 5
[[ $(sql -Atc 'SELECT watermark FROM migration_legacy.checkpoint') == 3 ]]

# Force a real sink rejection after the source reads change 6.
sql <<'SQL'
INSERT INTO migration_source.orders VALUES ('order-e', 6, 500);
ALTER TABLE migration_candidate.orders ADD CONSTRAINT rehearsal_rejection CHECK (change_id < 6);
SQL
failure_log=$(mktemp)
trap 'rm -f "$failure_log"' EXIT
if ./job.sh candidate "$prefix-failure" >"$failure_log" 2>&1; then
    cat "$failure_log"
    echo 'Expected the candidate sync to fail' >&2
    exit 1
fi
cat "$failure_log"
if grep -q '^Starting dbt ' "$failure_log"; then
    echo 'The failed sync invoked dbt' >&2
    exit 1
fi
check_run failure failed incremental blocked
verify candidate 5
[[ $(sql -Atc 'SELECT watermark FROM migration_legacy.checkpoint') == 3 ]]

# Restore the scheduler's legacy path and catch it up from its own watermark.
./job.sh legacy "$prefix-rollback" 6
verify legacy 6
[[ $(sql -Atc 'SELECT watermark FROM migration_legacy.checkpoint') == 6 ]]
verify reporting 6
sql -c 'ALTER TABLE migration_candidate.orders DROP CONSTRAINT rehearsal_rejection'
