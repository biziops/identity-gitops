# biziops identity and billing authority

`biziops/identity-gitops` owns PG Identity, PG Billing, their API implementation,
versioned SQL, API contracts, installation intent and product delivery. The Re8ch
plugin authenticates through this IdP; its brand, current endpoints and physical
placement do not make service-backend the identity authority.

RE8CH supplies metal/cluster resources and is the sole currently declared
Identity customer. Supplier custody is not a logical organization created inside
PG Identity. Customer subject IDs, organizations, sessions, OAuth issuers and
ledger history remain stable during authority transfer. Atlantic is not enrolled
as an Identity customer.

The product source is in `functions`, `pkg`, `sql` and `openapi`; its immutable
import provenance is recorded in `product/source-import.json`. The historical Go
module name and public identity identifiers remain compatibility contracts.
`api/identity/source-lock.json` verifies projections against the owned `openapi`
source; contract CI uses the same checkout and no private external producer key.
`api/ownership.json` lists only current supplier-owned intent. The former mixed
inventory is archived at `api/history/ownership-mixed-installation.json` and
never authorizes customer patch or peer-product publication.

PG Identity owns authentication, canonical users/organizations, memberships,
sessions, OAuth applications and credential issuance policy. PG Billing owns
commercial registration, usage, Credits, corrections/refunds and reconciliation.
Agent tool Catalog/runtime state and application business projections retain
their product owners even when currently stored in the same physical database.
Do not transfer a mixed database wholesale or create a second Catalog authority.

`clusters/re8ch` records the existing installation. Auth gateway and Supabase
runtime intent belongs here; service-backend's former build/release contracts
are to be retired as part of the explicit writer handoff. `static-release` is
limited to its selected contract. Do not use full legacy cohort replay to adopt
unrelated networking, storage or application objects.

A source import or passing contract test is not a completed runtime handoff.
Acceptance requires exact effective authorization and writer inventory, fresh
release evidence, real OAuth/CLI calls, preserved sessions, cross-organization
denial, usage replay safety and ledger reconciliation. Customer data and secret
values remain outside public source and CI artifacts.

ToolHive is an agent/tool runtime, not an Identity component. Its OAuth client
installation and Catalog canary are customer/agent integration concerns. Identity
provides the standard IdP/OAuth contract; it does not deploy ToolHive or include
ToolHive session initialization in product readiness or acceptance. Metering may
classify its namespace as an observed consumer without owning that workload.
