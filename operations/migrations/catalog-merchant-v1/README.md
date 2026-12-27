# Merchant supplier prebinding

Use the [native MCP supplier lifecycle](../catalog-native-mcp-v1/README.md)
for the independent `re8ch` tenant. Do not transfer the admin workspaces.
The reviewed native service references are `service://re8ch/merchant-a` and
`service://re8ch/merchant-b`. Each has its own resolver, installation and
account-specific control scope, `merchant.a.control` or `merchant.b.control`.
These control scopes cover the signed-in workspace's launcher operations.
OpenAPI uses its own provider and per-operation scopes.

The supplier must verify the active manager, issuer, audience, exact account,
managed exposure, running image digest, delegated access and account isolation.
The native host is derived from the BiziOps Catalog service reference
`re8ch/merchant/merchant-<slot>`. A working private ClusterIP alone cannot
prove the managed exposure or invocation resolver. Do not submit a pending
installation or reuse an unrelated OAuth binding.

Use `prebind.sql` through the reviewed Billing supplier delivery with the
verified installation receipt. The psql inputs are `slot` (a or b), reserved
`server_id`, `ready_binding`, `resolver_ref`, `image_digest` (sha256 prefix)
and `revision_digest` (PostgreSQL JSONB definition digest without prefix).
The transaction uses the existing Catalog migrator role. It only creates a
binding for Commerce submission. A false result means an exact replay.
Existing approval, registration, activation and withdrawal rules still apply.

Run `python3 operations/migrations/catalog-public-v1/verify_local.py` for the
isolated PostgreSQL fixtures. They roll back all example installation data.
