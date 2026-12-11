# biziops Identity GitOps

<!-- gitops-status:start -->
[![Reconcile](https://github.com/biziops/identity-gitops/actions/workflows/identity-access-reconcile.yml/badge.svg?branch=main)](https://github.com/biziops/identity-gitops/actions/workflows/identity-access-reconcile.yml?query=branch%3Amain)
[![Contract validation](https://github.com/biziops/identity-gitops/actions/workflows/validate.yml/badge.svg?branch=main)](https://github.com/biziops/identity-gitops/actions/workflows/validate.yml?query=branch%3Amain)

A badge reports its latest workflow, not whole-domain health. Inspect the run's
declared scope, accepted digest, SSA result and separate runtime observation.
<!-- gitops-status:end -->

This repository owns the biziops PG Identity and PG Billing product source,
API contracts and service delivery. RE8CH supplies metal/cluster resources and
consumes the independent IdP; service-backend is not the product publisher.

## Supplier and customer-data boundary

biziops owns this Identity supplier; RE8CH is its declared customer.
Source and execution custody are moving here while preserving historical
artifact provenance, customer identities, sessions and ledger history.
[Supplier declaration](contracts/supplier.json) · [Data and migration contract](docs/SUPPLIER-BOUNDARY.md).
No Atlantic Identity subscription is declared.

## Authority

- `clusters/re8ch` is the production root.
- GitHub Actions and the bounded cloud SSA executor are the only delivery path.
- Secret payloads, private identity mappings and raw runtime evidence do not
  belong in Git, public Issues, Discussions, Wiki, Pages or Actions artifacts.

## Delivery

Reviewed changes compile deterministic, signed release artifacts. `publish`
creates a new artifact; `reconcile` verifies and replays an already accepted
digest without rebuilding it. Blocked or suspended releases fail closed. The reconcile workflow accepts an
optional `release_id` restricted to a declared contract, allowing bounded recovery
verification without replaying unrelated profiles. Attempt IDs stay in durable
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

[API reference](api/identity/index.html) · [Domain ownership](docs/DOMAIN-OWNERSHIP.md) · [Machine-readable inventory](api/ownership.json). These pinned projections are not production migration or runtime attestations.
