# Customer status reporting (livehook)

Status: **RE8CH reporting** since 2026-12-14 (install bundle
`customers/livehook/install/re8ch.yaml`, key pinned in `customers.json`); every
other customer stays `reporting off` until it opts in. Any number of customers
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
   connection. It runs the stock pinned `python:3.13-alpine` image with its
   stdlib-only code mounted from ConfigMap `livehook-code`, so there is no
   vendor image to trust or pull.
   On first start it creates its own 32-byte Ed25519 seed in Secret
   `biziops-livehook/livehook-signing-key`; the private half never leaves the
   cluster. `GET /public-key` returns the public half for pinning.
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

1. Add `customers/livehook/install/<id>.json` (customer id, the releases
   granted in `deploy/state-reader.yaml`, optional `nodeSelector` and route) and
   run `python3 customers/livehook/render.py`. The rendered
   `install/<id>.yaml` holds everything: namespace, ServiceAccount, RBAC,
   config, code, Deployment, Service and optional HTTPRoute. It has no Secret.
2. As the customer's cluster admin, apply that one file at a reviewed commit:
   `kubectl apply --server-side --field-manager=biziops-livehook -f https://raw.githubusercontent.com/biziops/identity-gitops/<commit>/customers/livehook/install/<id>.yaml`.
3. Read the public key from inside the cluster
   (`kubectl get --raw /api/v1/namespaces/biziops-livehook/services/livehook:8080/proxy/public-key`)
   and check the route returns the same key.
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
