# Resource tree release

`release.py` renders `sql/140_identity_resource_tree.sql` as the Job `supabase-resource-tree-v1`.
Merging does not run it. The migration only adds one read-only function.

## Install

1. The executor needs `get` and `patch` on the ConfigMap and Job `supabase-resource-tree-v1` and
   `supabase-resource-tree-rollback-v1` in `supabase-identity`: profile `initial-resource-tree-access`
   in re8ch/service-backend.
2. On main, run `static-release` for `contracts/identity-access-domain-supabase-identity.yaml` with `publish`,
   then again with `execute`, `reuse_digest` and `reuse_source_commit` from the first run. The release also
   applies anything else merged for this namespace since the last one, so review that difference first.
3. The release reports success before the Job ends. Confirm that the Job has `succeeded: 1`. A failed Job
   leaves the database unchanged, because the SQL is one transaction.

## Roll back

Run `python operations/migrations/resource-tree-v1/release.py --rollback`, then
`python operations/releases/compile_domain.py`, merge, and release as above. The Job is
`supabase-resource-tree-rollback-v1`. It drops the function and touches no data. Callers must fall back to
`api.bifurcate_resource_quotas()` first. To install again, use a new Job name.
