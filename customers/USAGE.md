# Customer status reporting (livehook)

Status: **proposed, reporting off for every customer**. Any number of customers
can opt in; each one is a single entry in `customers.json` and appears
automatically in the README and site table. The badges follow the
[pillars-infra network-gitops](https://github.com/pillars-infra/network-gitops/blob/main/docs/delivery.md)
layout: *Last successful native apply* and *Usage*.

## How it works

1. **Livehook in the customer cluster** (`customers/livehook/`): one small
   read-only Deployment in namespace `biziops-livehook`. With its own
   ServiceAccount it reads `/version`, the node list and the exact
   `ssa-state-<release>` ConfigMaps that every delivery already writes. It
   reduces them **in memory** to the allowlist below, signs the result with the
   customer's own Ed25519 key and serves it at `GET /status.json`. It never logs
   requests or raw objects, holds no biziops credential and makes no outbound
   connection.
2. **The customer publishes that one path** through its existing ingress, for
   example `https://status.<customer-domain>/biziops/status.json`. Nothing else
   in the cluster is exposed.
3. **biziops Pages** fetches each declared `statusUrl` hourly, verifies the
   signature against the customer's declared `publicKey`, checks the customer
   id and freshness, re-validates every field, and renders
   `customer-status/<id>-native.json` and `<id>-usage.json`. A missing, invalid
   or stale report renders `not reporting` or `stale`, never success.

No API-server access is granted to biziops, no OIDC mapping is needed and no
backend service is added. The customer can stop publishing at any time.

## Public fields (allowlist, `customers/livehook/report.py`)

| Field | Example | Excluded |
| --- | --- | --- |
| `native.outcome` | `applied`, `blocked`, `incomplete` | readiness, traffic or health inferred from apply |
| `native.appliedHour` | newest accepted-state time, to the hour | minutes, seconds, per-release times |
| `native.releases` | `5` | release inventories, object references |
| `version` | `suite+3f9a2c1` (hash of applied bundle digests) | raw digests, bundle references |
| `kubernetes.minor` / `distribution` | `1.33` / `k3s` | patch and build |
| `scale.nodes` | `4-10` | exact count, node names, labels |
| `observedHour` | `2026-12-14T12:00Z` | precise time |

Never published: IPs, hostnames inside the cluster, node names, namespaces
beyond the release contracts in this repository, Secret values, identity
mappings, logs, metrics or events.

## Opt in (customer admin)

1. Generate a signing key in the cluster and keep the private half there:
   a 32-byte Ed25519 seed in Secret `biziops-livehook/livehook-signing-key`.
2. Apply `customers/livehook/deploy/` (ServiceAccount, read-only RBAC) and the
   livehook Deployment and Service (published as a pinned image after approval).
3. Route the single `/status.json` path through the customer's ingress.
4. Open a pull request adding to the customer's `reporting` entry in
   `customers.json`: `statusUrl` and `publicKey` (base64 raw public key), and
   optionally `usageStaleAfterHours`.

## Status meaning and opting out

- **native reconcile applied**: every declared release has an accepted,
  unblocked state; goes `stale` after `nativeStaleAfterHours`.
- **blocked** / **incomplete**: a release is blocked or missing its state.
- **usage**: `version · k8s minor distribution · node bucket` from a fresh,
  verified report.
- **reporting off** / **not reporting**: no opt-in, or no valid fresh report.

Delete namespace `biziops-livehook` and the `biziops-livehook*` RBAC objects
to opt out; remove `statusUrl` and `publicKey` from `customers.json`.
