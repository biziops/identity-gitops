# biziops service and resource boundary

[The supplier declaration](../contracts/supplier.json) identifies the independent
PG Identity, PG Billing and Open OAuth service owner. Their source, schemas,
configuration, API contracts, credentials policy and delivery belong to
`biziops/identity-gitops`. Re8ch tools authenticate through this IdP; branding,
existing endpoint names and physical placement do not transfer authority.

RE8CH supplies metal/cluster resources. `clusters/re8ch` is the supplier's
installation consuming those resources, not a customer-owned IdP deployment or
a logical PG Identity tenant called biziops. RE8CH is currently the sole declared
Identity customer. Atlantic has no Identity subscription. Customer integrations
consume versioned APIs and do not grant service-backend management or publishing
rights over the supplier.

The supplier owns product code, generic interfaces, its installation intent and
product tests. Customers retain their identities, business records and client
integration rights under the service contract. Protect operational configuration,
private mappings, user data and credentials in approved runtime/private/secret
custody. Public source contains no customer data or credential values. Tests use
synthetic records.

The old repository signer and immutable image references remain valid historical
provenance. Existing issuer, subject/organization IDs, sessions and ledger history
are preserved. Reusing an immutable historical artifact does not authorize its
former repository to publish or mutate the running product.

Normal supplier publication/replay is bounded to the owned service contracts.
Mixed legacy domains are frozen. Retired backend writer roles are audit-only;
backend product publication and bootstrap regrant paths are rejected. Operator
break-glass changes do not create a standing customer publisher.

Agent Catalog/runtime business models retain their own product authority even
when co-located in legacy databases. A schema or database name is not ownership.
Do not move a mixed database wholesale, duplicate canonical identity, create a
second Catalog, or erase history to disguise legacy coupling. Real consumer
checks, access denial, fresh runtime readback and explicit writer handoff are
required for acceptance.
