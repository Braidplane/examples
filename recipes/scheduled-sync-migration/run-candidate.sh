#!/usr/bin/env bash
set -euo pipefail

run=${1:?Give this attempt a unique run slug}
: "${BRAIDPLANE_SERVER_URL:?Set the API base URL}" "${BRAIDPLANE_ORG:?Set the organization}"
: "${BRAIDPLANE_PROJECT:?Set the project}" "${BRAIDPLANE_ENVIRONMENT:?Set the environment}"
: "${BRAIDPLANE_SPEC_HASH:?Set the deployed spec hash}"
pipeline=scheduled-sync-migration
flags=(--run-slug "$run" --confirm-environment "$BRAIDPLANE_ENVIRONMENT")
case "${2:-incremental}" in
    incremental) ;;
    backfill)
        flags+=(--backfill-json '{"source_windows":{"read-orders":{"lower_bound":{"value":0},"upper_bound":{"value":3}}}}')
        ;;
    *) echo 'Use incremental or backfill' >&2; exit 2 ;;
esac

braidplane pipeline run start "$pipeline" "${flags[@]}" -o json | jq -e '.metadata | {run_slug, status}'
braidplane pipeline run watch "$run" --timeout-seconds 120 >&2
braidplane pipeline run get "$run" -o json |
    jq -e --arg run "$run" --arg pipeline "$pipeline" --arg env "$BRAIDPLANE_ENVIRONMENT" \
        --arg hash "$BRAIDPLANE_SPEC_HASH" '
      .metadata | select(.run_slug == $run and .pipeline_slug == $pipeline
                         and .environment_slug == $env and .pipeline_version_spec_hash == $hash
                         and .status == "succeeded") |
      {run_slug, status, pipeline_version_spec_hash}
    '
