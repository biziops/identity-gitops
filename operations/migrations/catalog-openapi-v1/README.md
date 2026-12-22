# Public OpenAPI operations

Apply the billing tool publication authority, audience v3, notifications v1, updated public v1 and this migration in order. Use the BiziOps billing release path. Both fixture scripts require a disposable database.

After catalog-provider-v1, apply the incremental catalog-direct-v1 migration. New supplier bindings select the direct Catalog endpoint. Existing bindings retain their approved endpoint and revision. The reviewed plugin binding pins exactly https://db-rw.re8ch.com/catalog/v1/mcp or the legacy https://tools.service.re8ch.com/tenant-plugin/mcp and upstreamRevision to sha256 plus a colon and the immutable provider revision digest. Each oas_ name selects a matching operationId and exact JSON schema. The provider URL comes only from the approved OpenAPI 3.1 document. Only fixed GET without arguments and POST with inline JSON object input are supported. ToolHive handles upstream MCP protocols.

Use the existing Commerce Catalog lifecycle. Check status after activation and verify an actual delegated invocation. A disabled public binding, mismatched service instance or withdrawn registration must deny the next invocation even before the notification is processed. Re-enable only after checking the installed revision, audience and scopes.

Run python3 operations/migrations/catalog-public-v1/verify_local.py with PyYAML and PostgreSQL server binaries available. The service-backend consumer test uses this same publish.sql in a transaction before opening its session.
