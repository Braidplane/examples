# Move one scheduled PostgreSQL sync to Braidplane and keep dbt

Use one scheduler entry to call [job.sh](job.sh). The example represents the existing sync with [legacy-sync.sql](legacy-sync.sql) and the existing dbt project with [dbt project](dbt/dbt_project.yml). All three job modes run the same `dbt build`. The shadow job reads the candidate raw schema and builds in a separate reporting schema. Cutover and rollback use the original reporting schema.

## Set up the rehearsal

You need a disposable Braidplane project and enabled environment, a Git backend, a CLI and server built from the same Core revision, and one disposable PostgreSQL database. The local rehearsal uses Core revision `f08680b5d731f4c1021b3baf3611b0c28f6be454`. You also need Bash, jq, PostgreSQL client tools, Python 3.12 and dbt.

Use a project operator to configure connections, Git, bindings, deployment and checkpoint bootstrap. Give the scheduler credential permission to start the pipeline and read its runs in the selected environment. The scheduler must run one instance of this job at a time. Leave Braidplane schedules and triggers disabled for this pipeline.

1. Create a fresh database named `migration_305`. Set `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER` and `PGSSLMODE` for this database and supply the password through the process environment.
2. Run `psql -X -f setup.sql` from this directory. It creates the source data and both raw schemas with a primary key on `id`.
3. Configure two PostgreSQL connections to the same database. Grant the read role schema usage and select on `migration_source.orders`. Set its connection to read-only. Grant the write role schema usage and select, insert and update on `migration_candidate.orders`. Set its connection to writable. The rehearsal database owner uses `psql` to change the fixture and runs dbt. Keep connection credentials outside Git. For loopback, use an isolated local deployment with private hosts enabled and opt in on each connection. The local rehearsal used plaintext PostgreSQL with the fixture-only `ALLOW_PLAINTEXT_CONNECTORS=true` setting.
4. Configure `BRAIDPLANE_SERVER_URL`, `BRAIDPLANE_ORG`, `BRAIDPLANE_PROJECT` and `BRAIDPLANE_ENVIRONMENT`. Authenticate with the CLI using the [setup guide](../../GUIDE.md#prerequisites).
5. Copy [scheduled-sync-dbt.pipeline.json](scheduled-sync-dbt.pipeline.json) to the Git backend's `pipelines/` directory and commit it on the configured branch. Preserve any other specs in that directory. Import the commit and bind both logical references. The spec contains both SQL operations.

```bash
braidplane pipeline validate --local --file scheduled-sync-dbt.pipeline.json
braidplane pipeline apply --dir pipelines --pipeline scheduled-sync-dbt
braidplane data-source-binding bind orders-source --pipeline scheduled-sync-dbt --data-source "$READ_SOURCE"
braidplane data-source-binding bind orders-destination --pipeline scheduled-sync-dbt --data-source "$WRITE_SOURCE"
braidplane pipeline validate --file scheduled-sync-dbt.pipeline.json
export BRAIDPLANE_SPEC_HASH=$(braidplane pipeline get scheduled-sync-dbt | jq -er .current_version_spec_hash)
braidplane pipeline deploy scheduled-sync-dbt --spec-hash "$BRAIDPLANE_SPEC_HASH" --confirm-environment "$BRAIDPLANE_ENVIRONMENT"
```

Set `READ_SOURCE` and `WRITE_SOURCE` to the connection slugs before running these commands. On a protected environment, supply its exact slug to bootstrap and run the pipeline. Install the tested dbt versions in an environment on your PATH.

```bash
python3.12 -m venv /tmp/migration-dbt
source /tmp/migration-dbt/bin/activate
pip install dbt-core==1.10.15 dbt-postgres==1.9.1
```

## Verify the handoff and bounded window

Run the [rehearsal](rehearse.sh) once against the fresh fixture. Use a unique prefix for its run slugs. Launch it manually as the test scheduler invocation.

```bash
./rehearse.sh rehearsal-01
```

The legacy and Braidplane jobs both read `(0, 3]`. Each writes three records to its own schema. [verify.sql](verify.sql) compares each schema against the same source window, including keys and values. It fails on missing or unexpected rows or duplicate keys. The five dbt tests run on the same project for both targets. Replaying the bounded run leaves three rows. Bounded runs leave the normal checkpoint untouched. See the [expected results](expected.json) and [local rehearsal evidence](execution.json).

The candidate job starts a run with an explicit slug, waits up to 120 seconds, and gets the persisted status for that slug. Only a verified success for the expected deployed version starts dbt. The rehearsal forces a PostgreSQL constraint violation and checks the failed run, blocked checkpoint, unchanged candidate rows and absence of a dbt invocation. After a timeout or unknown response, inspect the original run and destination before retrying. The run can continue after the scheduler stops waiting. If dbt itself fails after a successful sync, retry the dbt step against the verified destination. The sync has already committed its checkpoint.

## Cut over and roll back

1. Pause the existing scheduler entry and drain its active job before changing routes. Record the legacy watermark `3`. Confirm that the candidate already covers all records through that watermark.
2. Bootstrap `read-orders` at `3` on the deployed version. The rehearsal runs the exact bootstrap command. Switch the scheduler entry to `./job.sh candidate UNIQUE-RUN-SLUG` and resume it. Keep the legacy SQL and its checkpoint for rollback.
3. Check that the first normal run commits its checkpoint and the new record and updated record both appear. The fixture moves one existing key to watermark `4` and adds another at `5`. The candidate now has four unique keys, and dbt uses the candidate data in the original reporting schema.
4. To roll back, pause the same entry and verify the candidate run has reached a terminal state. Restore `./job.sh legacy UNIQUE-RUN-SLUG 6`. The legacy path catches up from its own watermark `3` through the new upper watermark `6`. Check five unique keys and verify dbt has returned to the legacy data. Resume only the legacy path.

The fixture uses a strictly increasing change ID that is visible in commit order. Its source holds the current row per key and represents updates with a new change ID. For a real sync, confirm how the source handles ties, late records and deletes before choosing a cutoff or overlap. Reconcile any partial writes before rollback or replay. The checkpoint belongs to a deployed version and source identity, so recheck it before changing the deployment.

## Clean up

Stop the scheduler entry and wait for its runs to finish. Revoke the test credential and remove the test project, its connections and its dedicated Git fixture. Drop only the disposable `migration_305` database and fixture roles. Deleting the project does not remove PostgreSQL data.
