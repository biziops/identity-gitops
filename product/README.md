# biziops identity and billing product

Supplier-owned source: `functions/re8ch-auth-gateway`,
`functions/payment-registry-api`, `functions/commerce-api`, their shared packages,
API contracts and versioned SQL. `source-import.json` preserves immutable origin
hashes; the historical Go module path and public subject identifiers remain
compatible during custody transfer.

`clusters/re8ch` is the existing installation consuming RE8CH metal/cluster
resources. It is not a PG Identity logical tenant named biziops. PG Identity is
the identity authority for the Re8ch plugin as well as customer applications.
Customer subjects, organizations, active sessions and ledger history are not
renamed or recreated by a source/authority handoff.

The identity gateway Deployment is now in the supplier installation source.
Use the exact auth release only for its handoff; do not replay the full legacy
cohort. Existing immutable images remain pinned until the independent supplier
build has passed validation. Source import does not assert runtime completion.

Normal publication/replay is limited to auth, PG Identity, PG Billing, commercial
APIs and identity telemetry. Other legacy mixed-domain contracts are frozen;
their presence is historical custody, not permission to republish them.
`bootstrap/retired-backend-writers.yaml` preserves only audit reads for retired
backend identities. This delegation is applied once during the handoff.
