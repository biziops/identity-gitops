# Catalog audience v3 review candidate

Related: re8ch/service-backend#3403, #3422, #3540.

This directory is a staged migration candidate, deliberately absent from the
production Kustomization and release cohort. Merging it does not dispatch a Job.
It reuses the existing billing migrator ServiceAccount, approved credential
references and pinned PostgreSQL image. The new Job name avoids mutating the
completed v2 Job's immutable template. No audience is inferred or backfilled:
legacy revisions without explicitly reviewed audience rows remain invisible.
The active view also requires a published registration, so registration revocation
immediately removes its tools from authority reads.

## Local verification

Run `uv run --with pyyaml python operations/migrations/catalog-audience-v3/verify_local.py`.
Docker must be running. This creates and removes its own PostgreSQL container,
applies the checked-in old v2 SQL, upgrades twice, publishes a sealed revision,
checks exact audience and cross-tenant exclusion, revokes it, repeats the upgrade,
and verifies the runtime cannot read the audience base table.

## Production approval proposal

1. Through the governed Admin inventory/read interface, record database
   `re8ch_billing`, exact current view/function definitions, active revisions,
   pending outbox and effective runtime grants. Require a reviewed recovery point.
2. Review SHA-256 of `migration.sql` and the packaged ConfigMap bytes; require
   equality. Preview the exact SQL through the existing governed database tool,
   binding inventoryHash, approvalId, planHash and idempotencyKey. No raw SQL
   credential export, root executor or concurrent rollout is required.
3. After separate execution approval, use that bounded plan once. Alternatively,
   explicitly review exact v3 ConfigMap/Job create RBAC and Cloud SSA ownership
   before publishing `resources.yaml`; do not dispatch the existing requireExisting
   release hoping it can create new names. These are alternative execution paths,
   never concurrent writers.
4. Read back audience table, view audience column, submit/claim/ack RPCs, hashes,
   exact role privileges and transaction outcome. Existing revision audiences need
   explicit owner review and new sealed publication; do not fabricate audiences.
5. Promote one already-built attested runtime digest only after those readbacks.
   Verify direct Catalog discovery, real invocation, revoked invocation rejection
   and cross-organization denial using dedicated approved canary state.
6. Keep the existing ToolHive shadow publication. Verify direct/shadow schema
   digests and actual calls from fresh authenticated consumer session B. Keep
   session A open during publication and prove refresh or explicit stale/reconnect.
7. Only after those gates approve a separate exact ToolHive aggregate change from
   tenant-api-backend to re8ch-catalog-runtime-backend. Verify observed generation,
   both sessions and revoke behavior. Static OpenOAuth tools require their own
   descriptor comparison; dynamic Catalog activation does not publish static tools.
8. Measure activation commit to first successful authenticated call over repeated
   canary revisions, record p50/p95, sample count, errors, session type and layer
   epochs. Pod Ready, HTTP 200 and empty Catalog success are insufficient.

Rollback: retain the prior runtime and ToolHive selection/digest until canary
acceptance. On migration failure the serializable transaction rolls back. After
success prefer forward repair or revoke only canary state; never remove audience
checks or restore an audience-free view to regain availability. Source v2 remains
unchanged for forensic comparison, not automatic replay.
