# Supplier installation proposal

Only the preflight pair is packaged. No RoleBinding, migration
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

## First-install evidence

`verify.py --rw ROLE --ro ROLE` reads the four unmodified psql JSON rows from
standard input. Obtain both login names independently from the approved
installation owner. Keep the observation and role mapping outside Git. Do not
pass connection strings. The verifier checks the reviewed #602 files and
requires a shared database with no existing Siren markers. Split layouts,
partial installations and previously created event roles require independent
review. A successful comparison cannot attest the provenance or freshness of
the input, authorize a grant, or confirm that the live Pod matches the template.

The previous supplier handoff is documented in
[platform #5558](https://github.com/re8ch/service-backend/issues/5558) and
[supplier #511](https://github.com/biziops/identity-gitops/issues/511).
That approval covered only the named inbox objects. For Siren require an
independent installation review, exact access receipt and closure of the
temporary installation window before supplier publication. Inspect the
approved subject and workload admission separately from these database facts.

For an authorized preflight, the scoped contract is
`contracts/siren-preflight/identity-access-domain-supabase-pg-re8ch.yaml`.
It renders the normal migration inventory plus the two pinned objects. Only
those two can be submitted by the scoped executor. Use the explicit
`siren_preflight_only` input with a separately approved signed digest from
the very same main revision. The ordinary contract retains the original
inventory, including for previews. After a scoped installation, accepted
state may point to that scoped digest. Never replay a one-shot preflight
through a generic rollback.
