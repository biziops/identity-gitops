# biziops Identity GitOps

<!-- gitops-status:start -->
[![Identity](https://img.shields.io/endpoint?url=https%3A%2F%2Fbiziops.github.io%2Fidentity-gitops%2Fcustomer-status%2Fidentity.json)](customers/customers.json)
[![Billing](https://img.shields.io/endpoint?url=https%3A%2F%2Fbiziops.github.io%2Fidentity-gitops%2Fcustomer-status%2Fbilling.json)](customers/customers.json)

Two products, each with independently scoped deployment receipts. Bifurcate
connects Identity and Billing; it is an integration component with its own
reconcile and acceptance, not a third product badge. [Reconcile runs](https://github.com/biziops/identity-gitops/actions/workflows/identity-access-reconcile.yml)
and [contract checks](https://github.com/biziops/identity-gitops/actions/workflows/validate.yml)
remain separate evidence.
<!-- gitops-status:end -->

This repository owns the biziops PG Identity and PG Billing product source,
API contracts and service delivery. RE8CH supplies metal/cluster resources and
consumes the independent IdP; service-backend is not the product publisher.

## Customer deployments

| Customer | Identity deployment | Billing deployment | Bifurcate deployment |
| --- | --- | --- | --- |
| RE8CH | [Gateway / OAuth](https://github.com/biziops/identity-gitops/actions/runs/48908387281) · [database APIs / Studio](https://github.com/biziops/identity-gitops/actions/runs/48908374773) | [Billing](https://github.com/biziops/identity-gitops/actions/runs/48977986469) · [native payments](https://github.com/biziops/identity-gitops/actions/runs/48977982009) | [Usage / integration runtime](https://github.com/biziops/identity-gitops/actions/runs/48974242629) |

Each cell keeps its own execution receipts and dated runtime observations in
[installation parameters](customers/customers.json). RE8CH is one customer
installation. These are snapshots, not live monitoring or an aggregate verdict.
Physical observations never charge. Model measurements require an explicit
quota and internal Credit budget; currency exchange uses the funds pool.
Direct cash checkout is disabled.

## Independent reconciliation and success

- Supplier reconcile runs only in `biziops/identity-gitops`, with its own
  accepted artifacts, state, executor identity and workflow result. It selects
  only the five supplier-owned Identity/Billing/payments/metering release contracts.
- RE8CH/backend, Pillars and other suppliers reconcile their own inventories.
  Their checks, readiness and workflow conclusions do not enter this supplier's
  success condition; this supplier's conclusion does not define theirs.
- Reconcile success means authorized replay of the exact accepted artifact and
  successful SSA. Read-only health observations are separate evidence and never
  rewrite execution receipts or gate reconciliation. API/consumer acceptance is
  separately scoped; an apply alone cannot establish it.
- A shared Kubernetes API and bounded writer fence serialize conflicting writes
  for safety. They grant no cross-product ownership or health-success dependency.
- Product build, contract validation, customer delivery and current health are
  separate signals. There is no aggregate badge claiming all are successful.

## Supplier and customer-data boundary

biziops owns this Identity supplier; RE8CH is its declared customer.
Source and execution custody are owned here while preserving historical
artifact provenance, customer identities, sessions and ledger history.
[Supplier declaration](contracts/supplier.json) · [Data and migration contract](docs/SUPPLIER-BOUNDARY.md).
No Atlantic Identity subscription is declared.

## Product boundary

The active root contains only supplier-owned services. RE8CH commercial UI,
customer OAuth client presets, agent extensions, networking, mail and shared
application-database configuration are not published or reconciled by biziops.
Customers may maintain their own overlays and integrations; their patch lifecycle
and deployment status never become supplier acceptance criteria.

Historical mixed inputs are archived under `operations/releases/legacy-installation`.
They are provenance, not an alternate installation or publication path.

## Authority

- `clusters/re8ch` is the production root.
- GitHub Actions and the bounded cloud SSA executor are the only delivery path.
- Secret payloads, private identity mappings and raw runtime evidence do not
  belong in Git, public Issues, Discussions, Wiki, Pages or Actions artifacts.

## Delivery

Reviewed changes compile deterministic, signed release artifacts. `publish`
creates a new artifact; `reconcile` verifies and replays an already accepted
digest without rebuilding it. Blocked or suspended releases fail closed. The reconcile workflow requires one exact `release_id`. Scheduling dispatches
independent executions without waiting for or aggregating peer outcomes. Missing,
blocked or unusable accepted-state fails that service’s targeted run. Attempt IDs stay in durable
operation receipts; resource audit metadata remains stable.

Generated domain contracts partition the production root by namespace. Runtime
contracts cannot write RBAC, bind, escalate or impersonate. Adoption requires
each declared object to exist and uses its resource version as a concurrency
precondition; missing or changed objects fail closed. One-shot Jobs and
platform-owned bootstrap resources remain outside replay ownership.

An SSA result proves delivery execution, not application health. A separate
read-only observation records `healthy`, `degraded` or `unknown` without
changing accepted state or triggering an automatic rollback.

## Evidence and context

Public evidence follows the shared
[privacy contract](https://github.com/re8ch/service-backend/blob/main/contracts/public-evidence-privacy/README.md):
publish coarse signed claims and randomized commitments, not the private
witness. Restricted observations belong in the private
[Identity GitOps Observations Project](https://github.com/orgs/re8ch/projects/5)
or an approved evidence system.

Cross-organization references use `owner/repository#number` or full URLs. See
[`docs/CROSS-ORG-CONTEXT.md`](docs/CROSS-ORG-CONTEXT.md), the
[sanitized context site](https://biziops.github.io/identity-gitops/) and
[`docs/RE8CH-TOOLS.md`](docs/RE8CH-TOOLS.md).

## Identity API and ownership

[Runnable OpenAPI reference](https://biziops.github.io/identity-gitops/api/) · [Identity API reference](api/identity/index.html) · [Domain ownership](docs/DOMAIN-OWNERSHIP.md) · [Machine-readable inventory](api/ownership.json). These pinned projections are not production migration or runtime attestations.
