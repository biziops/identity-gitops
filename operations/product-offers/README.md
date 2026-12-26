# Live catalog registration for #565

Run the manual Live product catalog workflow on main. Inspect is read-only
apart from obtaining the PayPal OAuth token. Use the platform-specific results
to confirm product identities before registration. Confirm seller authorization
for each service before selecting register. No prices or checkout links are
created. Registration alone cannot grant service access.

| Service | Current Catalog meter | Source |
| --- | --- | --- |
| 8iops/agent-runtime.v1 | CNY 0.01 per successful call | [tariff](../migrations/eighti-services-v1/tariff.sql) |
| 8iops/tool-catalog.v1 | CNY 0.01 per successful call | [tariff](../migrations/eighti-services-v1/tariff.sql) |
| platform/application.ledger.v1 | CNY 0.01 per instance hour | [installation](../../sql/066_billing_ledger_service.sql) |

Existing Credit contracts remain unchanged. An independent seller-approved
cash tariff, subscription admission, provider routing, metering isolation and
verified fulfillment are required before opening checkout. Never reuse Siren
entitlements or its price for these services.

The two providers run independently. The operation is not atomic across
provider calls. On interruption, inspect both catalogs before retrying the
affected provider. Reuse the same IDs. Leave unpriced records dormant if
registration is paused. Avoid deleting records referenced by payments.

Run `python3 -B -m unittest discover` in this directory for offline tests.

## First batch

REACHIEVE LLC sells separate USD 5 one-time top-ups. No automatic reload.
Each successful 8i API call consumes one cent of its own balance. A Ledger
instance-hour consumes one cent, accumulated in seconds. Neither the Siren
monthly subscription nor its cap applies. Three Stripe dashboard products
already have fixed one-time prices, so even register only reads those prices.
PayPal Orders use the matching catalog SKU. Do not create a subscription plan.
If Stripe reports 403 for the restricted key, verify the three pinned prices
in the merchant dashboard. Do not create replacements.
