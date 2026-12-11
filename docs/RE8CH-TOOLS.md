# RE8CH tools for GitOps agents

This is navigation guidance, not a grant or a tool inventory. Read `AGENTS.md`
and discover the schemas in the current authenticated session.

## Before operating

1. Use `tenant_organization_context_list` to identify the active organization.
   Re8ch Admin and Re8ch are separate organizations. Organization selection is
   account-wide; do not switch it merely to make an operation succeed.
2. Use `tenant_self_service_capabilities` for tenant resources, Ready namespaces
   and provider status. Use `dynamic_skill_search` and `dynamic_skill_load` for
   published procedures; guidance does not grant additional permission.
3. Use the currently published typed tools and their actual input schemas.
   Bounded platform reads use `platform_kubernetes_resource_read` or the current
   `platform_kubectl_exec` argv schema. Database governance starts with
   `platform_database_governance_inventory` and the reviewed SQL preview/apply
   protocol. The retired `platform_tool_catalog` / `platform_tool_call` bridge
   must not be invented when it is absent.
4. Inspect complete results and audit references. A transport success, Ready Pod
   or declared tool name is not business acceptance. Static changes still use
   this repository's reviewed GitOps writer; tool availability does not create
   an alternative runtime writer.

## Missing tools and publication boundaries

PG Identity authenticates callers and owns identity/organization/session rules.
PostgreSQL Catalog owns service registration, revisions, audiences and discovery;
its business ownership is documented in [DOMAIN-OWNERSHIP.md](DOMAIN-OWNERSHIP.md).
An identity database dependency does not make every consuming service an Identity
implementation.

Resolve missing discovery to the independent service owner, endpoint, active
Catalog revision/audience and opaque binding. Do not turn that gap into a shared
tenant-api/tenant-mcp image rollout or restore a legacy adapter. Existing static
platform tools retain their reviewed owner and authorization. Report an actual
missing operation or denied permission without substituting another organization,
local kubeconfig, SSH credentials or unlisted backend tools.

A canonical migration must prove real-consumer authentication and tool calls,
permission denial, reconnection, metadata/callback routes and explicit
writer/accepted-state handoff. Do not replace a REST capabilities endpoint with
an MCP URL. Editing this guidance cannot enable a tool or complete a migration.
