# Customer deployment records

`customers.json` records only declared service names, supplier/infrastructure
ownership, logical installation root, API contract and a scoped delivery receipt.
RE8CH is currently the only Identity customer. No logical biziops tenant is used.

Each service receipt links to its own immutable workflow run and source revision.
A peer build or documentation change cannot refresh that result. Runtime health
is a separately observed, dated snapshot; badges are not a live monitoring feed.
`operations/customers/deployment_badges.py` renders the README/site customer table
and the Pages badge endpoints from this file; run it with `--readme write` after
editing. Opt-in livehook status reporting is described in [USAGE.md](USAGE.md).
There is no aggregate installation success condition.

Reconcile, runtime health and real-customer API acceptance remain independent.
Never copy backend or another supplier's green/red status into these records.
Do not publish subject IDs, organizations' private mappings, database addresses,
credentials, resource counts, raw observations or precise observation timestamps.

Customer-specific application patches, OAuth client registrations and commercial
frontends remain customer-owned. They are not inputs to supplier reconciliation,
release cadence or success. Supplier records describe the API integration and
installation parameters only.
