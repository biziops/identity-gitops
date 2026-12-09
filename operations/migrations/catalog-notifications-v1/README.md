# Catalog commit notifications

Apply `migration.sql` once to `re8ch_billing` through the existing reviewed
`postgres_admin_sql` migration workflow. `resources.yaml` carries the identical
SQL for the existing bounded delivery path. No table columns, credentials,
identity grants, OAuth registrations or per-tool migrations are added.

Each committed Catalog mutation sends a tenant fingerprint on
`re8ch_mcp_catalog`. Every gateway replica re-queries its existing authority
view for matching active sessions. Notifications carry no tool definitions or
authority. Rollback sends no signal. Duplicate notifications in one transaction
coalesce. Immutable revision mutation rules remain unchanged.

Deploy this migration before the gateway listener image. Older gateways keep
using the outbox. New gateways retain one-second snapshot reconciliation until
the trigger exists, then use notifications with a 30-second reconciliation and
snapshot after reconnect. The listener needs a direct or session-pooled
PostgreSQL connection; transaction pooling cannot maintain LISTEN state.

Rollback the gateway image first; triggers may remain installed. Removing the
triggers/function is optional cleanup, through the same reviewed workflow.
Do not change AuthHub or ToolHive routing as part of this migration.

Local regression (Docker Desktop, disposable PostgreSQL 16):

```sh
uv run --with pyyaml --with 'psycopg[binary]' python operations/migrations/catalog-notifications-v1/verify_local.py
```

Set `CATALOG_NOTIFICATION_GO_ROOT` to the matching service-backend task checkout
to also run its old-session integration and commit-to-call p50/p95 measurement.
The verifier creates and removes only its uniquely named local container.
Production acceptance must use the existing organization session, reconcile
revision/schema metadata, invoke a published tool, and prove revoked/cross-org
calls fail before any ToolHive route switch. Pod readiness is insufficient.
