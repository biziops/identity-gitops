# Reconcile occupancy

Apply 085 through the Billing migration operator, then the installation-specific source grant under the database owner. Only the reviewed Kubernetes collector identity may submit observations. Use one source per installation. The receiver checks canonical IDs, quantities, origin and units. It has no settlement path. Keep the original receiver history read-only.

Run audit.py on the operator to compare the durable queue with customer legacy receipts, rated usage, charge IDs, native measurements and physical quota snapshots. Use --after to compare persisted JSON and read classification totals. Acknowledged SQLite rows may age out. PostgreSQL facts remain.

Use occupancy_reconciliation by tenant, resource, meter and period. Separate namespace and claim requests, which can describe the same reservations at different scopes. Workload usage is an independent integral, not a second charge for a reservation. Any partially overlapping window requires review before aggregation. No estimated fill for gaps, guessed price, retroactive authorization or automatic conversion to commercial Measurements. To bill going forward, require an explicit model, customer authorization, active quota and unique measurement identity.

## Resource cost and service revenue

The operator can run `sudo python3 -I price_nodes.py NAMESPACE CONFIGMAP` on a customer control plane with k3s, Python and PyYAML. The output contains tenant-level information and belongs in customer custody. Append the authorized occupancy source reference to persist the report in the operator's billing database instead of printing it. Use only a source bound to this cluster. This is an on-demand snapshot. Compare the observation timestamp with the intended reporting period.

The NodeCostCatalog supplies the annual cost and CPU/RAM weights. Live allocatable capacity and tenant CPU/RAM usage come from the installed collector's VictoriaMetrics queries. Confirmed annual cost divided by 8,760 yields an hourly rate. Included equipment adds no new cost. Missing labels and idle capacity stay unattributed. Pending and unlisted equipment use the median of at least three confirmed comparable per-unit rates as a separate estimate. Neither series posts Credits. Never add a snapshot rate to a measured duration or infer a historical placement from the current node.

Use `bifurcate_metering.effective_occupancy` for disjoint intervals per tenant, resource and meter. Keep earlier coverage, prorate the raw gauge over the remaining interval and preserve the raw evidence. Requests and consumption remain separate.

## Application fee

1. The provider registers an immutable tariff with authenticated `POST /v1/bifurcate/models`. Use the provider wallet, a service name, revision, meter such as `app.calculation`, unit, exact bundle quantity, price in wallet atoms and visibility. A published catalog service uses `catalog.calculation` and the service reference as name, with a matching organization wallet. Independent app identities use the model UUID, never the display name.
2. Read `GET /v1/bifurcate/models/{id}`. Show the buyer the exact price, unit, rounding and revision. Use the returned quota_resource as resource_ref. Registration exposes a quota template automatically. The buyer must approve the wallet, capacity, period, budget and provider reporting on `POST /v1/bifurcate/quotas` with a stable Idempotency-Key.
3. Bind the approved quota to the authenticated buyer in the service. Persist an operation ID, timestamps, evidence hash and quantity in the application's durable outbox. Report each successful operation with `POST /v1/bifurcate/measurements`, then POST to `/v1/bifurcate/measurements/{id}/settle`. Retry both with identical input. Never accept an arbitrary quota from an end user or retry with a fresh operation ID. A tariff change requires new consent.
4. The provider reads observations on its model endpoint. Buyers can read their own quota and reconciliation. Refunds reverse financial amounts without erasing measured activity. Infrastructure costs are independent of software revenue.

See [the native calculator check](../live/native_rpc.py) and [OpenAPI](../../openapi/bifurcate-credit-ledger.json). The check uses isolated HOTCHECK Credits and closes the book on exit.

## Live ownership evidence

The collector supplies immutable resource observations but its namespace to
tenant map can be empty. OpenCost reports allocation, not ownership. The
customer control-plane operator reads current Tenant status, namespace UID,
controller labels and active Identity organizations every two minutes.
It records only matching owners and OpenCost coverage in native_ledger.
Personal organizations share the personal-standard runtime and have no Tenant
of their own. Their namespaces are matched through the TenantNamespace record
of the controller instead, including the namespace UID. Resources in the
namespace of an organization are never split between its members.
Run 097 as the administrative migration operator with SET LOCAL ROLE
re8ch_billing_owner immediately after BEGIN. Only index creation resets role.

The operator uses the existing Re8ch kubeconfig and local PG peer connection.
Install namespace_evidence.py under /etc/biziops-live and the adjacent service
and timer under /etc/systemd/system. Enable biziops-namespace-evidence.timer.
If confirmations stop for five minutes, derived access disappears. Reassignment
or namespace recreation starts a new evidence interval. Earlier unassigned
events remain unassigned. A missing OpenCost allocation is unknown. No balance
or journal is changed. ResourceQuota capacity and allocation are separate
dimensions and must never be added as two charges.
