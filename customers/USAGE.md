# Opt-in customer status reporting

Status: **proposed, reporting off**. The README/site usage badge shows
`reporting off` until a customer opts in. This follows the
[pillars-infra network-gitops model](https://github.com/pillars-infra/network-gitops/blob/main/customers/USAGE.md):
biziops pulls a coarse summary with a dedicated read-only identity; nothing runs
in the customer's cluster and no vendor credential is stored there.

## Data flow

1. A delivery run (`static-release`, `identity-access-reconcile`) already writes
   one `ssa-state-<release>` ConfigMap per release in the customer cluster,
   atomically with each successful apply.
2. A `customer-usage` workflow in this repository runs after delivery and every
   six hours. It requests a GitHub OIDC token for the customer's own audience and
   reaches the customer's Kubernetes API with it. It first proves the identity is
   read-only (listed denials below) before reading anything.
3. It reads `get /version`, `list nodes` and `get` of the exact
   `ssa-state-<release>` ConfigMaps, reduces them **in memory** to the allowlist
   below, and uploads only `runtime.json` and `report.json` as a seven-day
   Actions artifact. Raw objects are never printed, logged or written.
4. The Pages build accepts artifacts only from that main-branch workflow,
   re-validates every field and renders `customer-status/<id>-native.json` and
   `<id>-usage.json` for the README and site badges.

## Public fields

| Field | Example | Excluded |
| --- | --- | --- |
| installed version | release tag whose artifact digest equals the accepted digest | CI HEAD standing in for the installed version |
| native `outcome` | `applied` when every declared release has an accepted, unblocked state | readiness, traffic or health inferred from apply |
| `observedHour` | accepted-state time truncated to the hour | minutes, seconds |
| `kubernetes.minor` / `distribution` | `1.33` / `k3s` | patch and build |
| `scale.nodes` | `4-10` | exact count, names |

Never published: IPs, hostnames, node names, namespaces beyond the release
contracts already in this repository, inventories and object references from
the state ConfigMaps, digests of private bundles, identity mappings, Secret
values, logs, metrics or events.

## Opt in (customer admin)

1. Map a **dedicated** GitHub OIDC identity on the customer's API server:
   issuer `https://token.actions.githubusercontent.com`, audience
   `https://kube-api.<customer>/biziops-customer-report-<id>`, pinned to
   `job_workflow_ref` `biziops/identity-gitops/.github/workflows/customer-usage.yml@refs/heads/main`,
   username `biziops-customer-report:<id>`. Never reuse a delivery identity.
2. Apply `customers/access/overlays/<id>` once. It grants only `get /version`,
   `list nodes` and `get` of the five named `ssa-state-*` ConfigMaps. No list of
   ConfigMaps, no Pods, Secrets, writes or impersonation.
3. In this repository's `release-customer-report-<id>` environment, store
   encrypted `CUSTOMER_KUBE_API_SERVER`, optional `CUSTOMER_KUBE_API_TLS_NAME`
   and `KUBE_API_CA_PEM`.
4. Add a `usage` entry for the customer in `customers.json`.

## Status meaning and opting out

- **native reconcile applied**: a recent successful apply. It goes `stale`
  after the declared window even if the collector keeps running.
- **usage**: the allowlisted platform summary with the actual installed version.
- **reporting off** / **not reporting**: no opt-in, or no valid recent report.
  A failed collector never produces success.

Delete the RoleBindings and ClusterRoleBinding from step 2 and revoke the OIDC
mapping to opt out; published badges turn stale after the declared window.
