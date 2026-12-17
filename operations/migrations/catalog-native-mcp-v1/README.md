# Organization-owned Streamable HTTP MCP

The billing release installs two supplier functions without creating tenant data.
For a new service the billing migrator calls stage_native_mcp with the
verified tenant and manager, slug, managed origin, immutable image digest,
required scope and the existing scoped resolver. Omit expected_plan for
preview. Pass the exact returned planSha256 for application. An exact
replay returns the same pending binding while all records remain pending.
This does not approve an audience or mark an installation ready.

After the supplier verifies installation and activation of the provider,
use the separate prebinding step. The registration
transaction runs under re8ch_catalog_migrator at serializable isolation.

Before calling prebind_native_mcp, match the authenticated organization's
managed exposure to its live service, verify the running image digest, and
exercise the approved resolver with the organization's delegated identity.
Check the MCP tool schemas and audience against the reviewed publication.
The database cannot perform these network checks.

Supply the tenant, reserved server reference, slug, Ready binding reference,
verified resolver reference and canonical PostgreSQL definition digest. The
published revision must identify its HTTPS origin as providerAudience and
its exact /mcp URL as endpoint, with protocol streamable-http and a sha256
image digest as upstreamRevision. The service and tool references use the
same organization and slug. Only an existing installed MCP can be prebound.

A true result creates a public submission binding. False means exact replay.
Neither result activates tools. Use Commerce for submission and review, then
verify discovery and a read-only invocation from the target organization.

Run python3 operations/migrations/catalog-public-v1/verify_local.py for the
disposable PostgreSQL regression.
