# Identity domain ownership and change routing

This is a source inventory, not evidence that a contract, migration or runtime version has been applied. The machine-readable [inventory](../api/ownership.json) pins source revisions, component evidence, schema/migration references, declared ReleaseContracts and field managers. Namespace and physical database names do not define business ownership.

Identity owns canonical users, organizations, memberships, sessions and authentication/credential policy. Identity GitOps owns reviewed identity contracts and desired-state projections. API implementation and migrations remain in their producer product repositories. The application auth-gateway and User Hub binary writers remain the service-backend exact runtime contracts; this repository must not add their Deployments.

`pg-identity` is logical identity storage: auth/core/api/audit include canonical identities and organization policy, but also declared Agent directory, federation and presence models. Those Agent models are cross-domain dependencies, not automatically Identity business ownership. Physical PostgreSQL operations remain with their storage authority.

`pg-billing` is mixed-domain data. Commerce, payment and billing models retain their product owners. Agent operation journals/runtime state retain their runtime model owner. MCP tool/catalog registration, revisions, audience publication and outbox business contracts route to **8iops/agent-gitops**, which already owns the Agent core catalog; Identity may currently be the migration custodian and PostgREST desired-state publisher. Neither role transfers business ownership. Data permissions and staged schema migration handoff are tracked item by item in [service-backend#4388](https://github.com/re8ch/service-backend/issues/4388); no move is represented as completed.

The payments contract also declares commercial Catalog runtime. Its BFF producer is re8ch-business/catalog; it is distinct from dynamic MCP catalog authority. Egress/DNS/access transport, sandbox proxy, Secretary, ledger/graph/dataspace and application services currently appear in Identity contracts but require their business owners to review any separation. Preserve each current field manager and contract until a reviewed cutover establishes a replacement writer.

## Changes

- Identity user/org/session/privacy API or DDL: change the pinned cloud-functions producer first, run its contracts and migration tests, then project reviewed API bytes here.
- MCP tool/catalog DDL or Agent runtime state: route business-contract review to 8iops/agent-gitops and route through the existing migration custodian; do not infer ownership from the billing connection or Identity namespace.
- Desired state: change the existing declared ReleaseContract through this repository's bounded publisher. Binary ownership outside this repository remains outside it.
- Candidate catalog-audience-v3 and catalog-notifications-v1 migrations are staged source. They are not production cohort/application evidence.

## API coverage and acceptance

[Scalar](../api/identity/index.html) presents three separate byte-exact OpenAPI contracts from cloud-functions `4a03121c52ffbec1abf2f7160cb106a2b5d56630`. Schema namespaces are not merged. Source hashes and vendored Scalar hashes are checked locally and in CI. Documentation performs no background authentication and persists no credentials.

The source-required `identity-api-contract` gate installs Schemathesis 4.29.1 explicitly, runs the real Go gateway tests with isolated provider fixtures and verifies that TestPlatformUsersSchemathesis actually passed without skipping. This is genuine users stateful HTTP protocol testing against the Go implementation, not a replacement mock API or unauthorized-only probe. The organization OpenAPI describes SQL/PostgREST `/rpc/*` operations, not the Go `/v2/organizations` facade. The existing Go organization tests cover that separate facade’s RO/RW/session routing and do not verify this RPC schema. Privacy tests cover transport and redirect refusal, not full privacy schema lifecycle. Complete organization RPC and privacy schema-driven lifecycle gates remain gaps. [Per-operation coverage](../api/identity/coverage.json) records the distinction. Producer fixture server URLs are preserved verbatim, not advertised as production endpoints; absent servers do not imply the documentation host implements the API.

The separate required disposable-integration job runs producer bootstrap PostgreSQL/CAS/RLS and real PostgreSQL + GoTrue + PostgREST CRUD/Schemathesis fixtures. These isolated dependencies do not attest production migrations, production credentials, runtime image versions, or all tenant/provider APIs. Missing local Docker/PostgreSQL dependencies must be reported rather than converted to passing acceptance. Current live DDL application and full organization/privacy Schemathesis lifecycle coverage remain unverified.

Generated-test success does not prove that every operation reached valid positive state-space. Independent CRUD and explicit denial assertions remain necessary alongside schema generation. This batch does not claim exhaustive positive lifecycle coverage.

## Producer source access

The two API contract CI jobs read the fixed private producer revision using `IDENTITY_PRODUCER_READ_KEY`, an independent deploy key registered read-only on `re8ch/cloud-functions` only. Checkout keeps `persist-credentials: false`. This credential permits source reading for verification; it grants no runtime, database, publishing or release authority and must not reuse a production or personal token. Credential provisioning and rotation remain with the authorized GitHub credential custodian. Fork workflows without that secret fail closed rather than skipping the required tests.
