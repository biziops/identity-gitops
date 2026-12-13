# Resource cost and service revenue

The operator can run `sudo python3 -I price_nodes.py NAMESPACE CONFIGMAP` on a customer control plane with k3s, Python and PyYAML. The output contains tenant-level information and belongs in customer custody. Append the authorized occupancy source reference to persist the report in the operator's billing database instead of printing it. Use only a source bound to this cluster. This is an on-demand snapshot. Compare the observation timestamp with the intended reporting period.

The NodeCostCatalog supplies the annual cost and CPU/RAM weights. Live allocatable capacity and tenant CPU/RAM usage come from the installed collector's VictoriaMetrics queries. Confirmed annual cost divided by 8,760 yields an hourly rate. Included equipment adds no new cost. Missing labels and idle capacity stay unattributed. Pending and unlisted equipment use the median of at least three confirmed comparable per-unit rates as a separate estimate. Neither series posts Credits. Never add a snapshot rate to a measured duration or infer a historical placement from the current node.

Use `bifurcate_metering.effective_occupancy` for disjoint intervals per tenant, resource and meter. Keep earlier coverage, prorate the raw gauge over the remaining interval and preserve the raw evidence. Requests and consumption remain separate.

## Application fee

1. The provider registers an immutable tariff with authenticated `POST /v1/bifurcate/models`. Use the provider wallet, a service name, revision, meter such as `app.calculation`, unit, exact bundle quantity, price in wallet atoms and visibility. A published catalog service uses `catalog.calculation` and the service reference as name, with a matching organization wallet. Independent app identities use the model UUID, never the display name.
2. Read `GET /v1/bifurcate/models/{id}`. Show the buyer the exact price, unit, rounding and revision. Use the returned quota_resource as resource_ref. Registration exposes a quota template automatically. The buyer must approve the wallet, capacity, period, budget and provider reporting on `POST /v1/bifurcate/quotas` with a stable Idempotency-Key.
3. Bind the approved quota to the authenticated buyer in the service. Persist an operation ID, timestamps, evidence hash and quantity in the application's durable outbox. Report each successful operation with `POST /v1/bifurcate/measurements`, then POST to `/v1/bifurcate/measurements/{id}/settle`. Retry both with identical input. Never accept an arbitrary quota from an end user or retry with a fresh operation ID. A tariff change requires new consent.
4. The provider reads observations on its model endpoint. Buyers can read their own quota and reconciliation. Refunds reverse financial amounts without erasing measured activity. Infrastructure costs are independent of software revenue.

See [the native calculator check](../live/service_check.py) and [OpenAPI](../../openapi/bifurcate-credit-ledger.json). The check uses isolated HOTCHECK Credits and closes the book on exit.
