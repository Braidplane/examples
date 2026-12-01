# Move one scheduled PostgreSQL sync to Braidplane

Rehearse replacing an existing sync while keeping its scheduler. The legacy SQL and Braidplane pipeline read the same synthetic source and write to separate schemas in one PostgreSQL database.

## Setup

Use a disposable Braidplane project and enabled environment, its Git backend, and a matching CLI and server. The local rehearsal used Core revision `f08680b5d731f4c1021b3baf3611b0c28f6be454`. Install Bash, jq, and the PostgreSQL client tools.

1. Create a fresh database named `migration_305_sync`. Set `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER`, and `PGSSLMODE`. Supply the password separately.
2. Run `psql -X -f setup.sql` from this directory. It creates the source fixture and both destination schemas.
3. Create two PostgreSQL connections to that database. Set `READ_SOURCE` to the read-only connection with schema usage and select on `migration_source.orders`. Set `WRITE_SOURCE` to the writable connection with schema usage and select, insert, and update on `migration_candidate.orders`. Keep credentials outside Git. For loopback, use an isolated local deployment with private hosts enabled and opt in on each connection. The local rehearsal used the fixture-only `ALLOW_PLAINTEXT_CONNECTORS=true` setting.
4. Set `BRAIDPLANE_SERVER_URL`, `BRAIDPLANE_ORG`, `BRAIDPLANE_PROJECT`, and `BRAIDPLANE_ENVIRONMENT`. Authenticate with the CLI using the [setup guide](../../GUIDE.md#prerequisites).
5. Commit [the pipeline spec](scheduled-sync-migration.pipeline.json) to your project's configured Git branch under `pipelines/`. Preserve any existing specs. Import, bind, validate, and deploy the pipeline.

```bash
braidplane pipeline validate --local --file scheduled-sync-migration.pipeline.json
braidplane pipeline apply --dir pipelines --pipeline scheduled-sync-migration
braidplane data-source-binding bind orders-source --pipeline scheduled-sync-migration --data-source "$READ_SOURCE"
braidplane data-source-binding bind orders-destination --pipeline scheduled-sync-migration --data-source "$WRITE_SOURCE"
braidplane pipeline validate --file scheduled-sync-migration.pipeline.json
export BRAIDPLANE_SPEC_HASH=$(braidplane pipeline get scheduled-sync-migration | jq -er .current_version_spec_hash)
braidplane pipeline deploy scheduled-sync-migration --spec-hash "$BRAIDPLANE_SPEC_HASH" --confirm-environment "$BRAIDPLANE_ENVIRONMENT"
```

Use a project operator for setup and checkpoint bootstrap. Give the scheduler credential permission to start the pipeline and read its runs. Run one instance at a time and leave Braidplane schedules and triggers disabled for this pipeline.

## Rehearse cutover and rollback

Run [rehearse.sh](rehearse.sh) once against the fresh fixture, with a unique run-slug prefix.

```bash
./rehearse.sh rehearsal-01
```

1. **Compare.** The legacy SQL and Braidplane backfill both read `(0, 3]`. An older row and a newer row both fall outside the window. Verify three matching rows in each schema. Replay the backfill and verify the same three rows. Backfills leave the normal checkpoint untouched.
2. **Cut over.** Pause the scheduler entry and drain its active job. Record legacy watermark `3` and confirm the candidate covers it. Bootstrap the deployed Braidplane source at `3`, change the entry to call `./run-candidate.sh UNIQUE-RUN-SLUG`, and resume it. The fixture verifies that the first incremental run picks up change IDs `4` and `5` and that the legacy checkpoint stays at `3`.
3. **Check a failure.** The fixture makes PostgreSQL reject the write for change `6`. The candidate command exits nonzero, its checkpoint stays at `5`, and its destination still matches the expected four rows. After a timeout, inspect the original run and destination before retrying. The run can continue after the scheduler stops waiting.
4. **Roll back.** Pause the entry and check that the candidate attempt has reached a terminal state. Restore the legacy command. In the fixture, run `psql -X -v upper=6 -f legacy-sync.sql` to catch up from legacy watermark `3`. Verify five rows and watermark `6` before resuming the legacy path.

[verify.sql](verify.sql) compares keys and values against the same source window and rejects missing, unexpected, or duplicate rows. See the [expected results](expected.json) and [local rehearsal evidence](execution.json). For a real source, confirm how it handles ties, late rows, and deletes before choosing a cutoff.

## Cleanup

Stop the scheduler entry and wait for its runs to finish. Revoke the test credential and remove the test project, its connections, and its Git fixture. Drop only the disposable `migration_305_sync` database and fixture roles.
