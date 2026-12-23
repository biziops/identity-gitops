# Supplier installation proposal

These objects are disconnected from the live roots. No RoleBinding, migration
workload or installation is included. The successor installation authority must
review and bind each phase separately. Retired writers stay disabled.

1. Confirm the dedicated installer, workload admission controls and authority
   over the existing migration ServiceAccount and secret references. Kubernetes
   name-scoped RBAC alone cannot constrain a Job's contents. Only allow the exact
   reviewed Pod template, pinned image and immutable SQL. Do not grant general
   create, Secret access, Pod exec or log access. Use the existing approved
   observation channel. Stop if workload or observation controls are unavailable.
2. Approve only the preflight pair. This reuses the supplier migrator's privileged
   login. Read-only mode is set at connection and transaction level, with a
   rollback. No credential value or connection string is queried or printed.
   Reject unexpected targets and any ambiguity about the database or role bindings.
3. Compare role candidates against approved PostgREST installation metadata.
   PostgreSQL membership or session presence cannot prove which URI is configured.
   The predicates report object markers, not a complete migration digest audit.
   Resolve partial installs with the database owner before authorizing migration.
4. Keep the migration Role unbound until a separate reviewed migration payload,
   backup and rollback evidence, and approved bounded delivery contract exist.
   Remove temporary grants after each phase. Never extend a retired platform role.
