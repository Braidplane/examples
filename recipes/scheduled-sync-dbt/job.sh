#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

mode=${1:?Use legacy, shadow or candidate}
run=${2:?Give this scheduler attempt a unique run slug}
pipeline=scheduled-sync-dbt
case "$mode" in
    legacy)
        upper=${3:?Supply the inclusive legacy upper watermark}
        psql -X -v "upper=$upper" -f legacy-sync.sql
        export DBT_RAW_SCHEMA=migration_legacy DBT_OUTPUT_SCHEMA=migration_reporting
        ;;
    shadow|candidate)
        : "${BRAIDPLANE_SERVER_URL:?Set the API base URL}" "${BRAIDPLANE_ORG:?Set the organization}"
        : "${BRAIDPLANE_PROJECT:?Set the project}" "${BRAIDPLANE_ENVIRONMENT:?Set the environment}"
        : "${BRAIDPLANE_SPEC_HASH:?Set the deployed spec hash}"
        flags=(--run-slug "$run" --confirm-environment "$BRAIDPLANE_ENVIRONMENT")
        if [[ "$mode" == shadow ]]; then
            flags+=(--backfill-json '{"source_windows":{"read-orders":{"lower_bound":{"value":0},"upper_bound":{"value":3}}}}')
        fi
        braidplane pipeline run start "$pipeline" "${flags[@]}" -o json | jq -e '.metadata | {run_slug, status}'
        braidplane pipeline run watch "$run" --timeout-seconds 120 >&2
        report=$(braidplane pipeline run get "$run" -o json)
        jq -e --arg run "$run" --arg pipeline "$pipeline" --arg env "$BRAIDPLANE_ENVIRONMENT" --arg hash "$BRAIDPLANE_SPEC_HASH" '
          .metadata | .run_slug == $run and .pipeline_slug == $pipeline
                        and .environment_slug == $env and .pipeline_version_spec_hash == $hash
                        and .status == "succeeded"
        ' <<< "$report" >/dev/null
        export DBT_RAW_SCHEMA=migration_candidate DBT_OUTPUT_SCHEMA=migration_reporting
        if [[ "$mode" == shadow ]]; then
            export DBT_OUTPUT_SCHEMA=migration_shadow_reporting
        fi
        ;;
    *)
        printf 'Unknown scheduler mode: %s\n' "$mode" >&2
        exit 2
        ;;
esac

printf 'Starting dbt for %s (%s)\n' "$run" "$DBT_RAW_SCHEMA"
export DBT_ENV_SECRET_PGPASSWORD=${PGPASSWORD:-}
export DBT_SEND_ANONYMOUS_USAGE_STATS=false
dbt build --project-dir dbt --profiles-dir dbt
