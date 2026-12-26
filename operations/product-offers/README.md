# Product pricing

[prices.json](prices.json) records the reviewed [#565](https://github.com/biziops/identity-gitops/issues/565)
checkout offers. Each plan identifies terms `<plan>.1`. Preserve old rows and
add a version for changes. Include the matching database migration and tests.
Published SQL and provider records still govern settlement. A row alone does
not enable checkout or guarantee fulfillment.

Amounts are integer cents (USD) or fen (CNY). `checkout_usd_minor` funds
a prepaid wallet or pays the monthly fee. `usd_minor` applies to one bundle
of raw units after included usage. Siren caps extra usage charges per period,
excluding the monthly fee. Ledger bundles 3,600 seconds per instance hour.
`cny_catalog_minor` is a separate Catalog tariff per bundle. Never convert
between these fields or charge a request already settled in Credits.

Run [audit.sql](audit.sql) with read-only Billing access to inventory every
non-retired Catalog service, including paused or unhealthy entries. Review
non-ok rows with the owner before publication. Future prices are excluded.
This query checks structure only and does not reconcile provider payments.

## Live catalog registration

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

## Platform tariff review

[platform.csv](platform.csv) preserves migration 055's initial CNY prices
in fen per bundle. These are historical reference amounts. Do not apply
them over newer production prices. To compare all 28 platform meters and
the three application Catalog meters, run from this directory with an
approved read-only Billing connection selected in the environment.

```sh
set -o pipefail
psql -X -v ON_ERROR_STOP=1 --csv -f audit.sql | python3 -B reconcile.py
```

Exit 1 means review required. Check the source and effective date in the
audit output before accepting a changed tariff. Untracked entries include
fixed or free services outside this baseline. Missing entries can reflect
retirement or an incomplete export. No finding automatically changes prices.

## Cross-check settlement terms

On an installation with the product wallet migration, run
`psql -X --csv -v ON_ERROR_STOP=1 -f terms.sql` in a read-only supplier
session. Compare the wallet plan, meter and units per cent with prices.json.
For a subscription, compare each provider separately. The usage rows show
distinct non-revoked production terms, not customer counts or payment proof.
The model rows cover active public models only. A zero Credit price may be a
cash guard. Never infer that a service is free from that field.

Divide amount_minor by 10^scale for the price per quantity in the specified
unit. The cap is incremental usage in minor units. Never add provider options
together or mix Credits, CNY and USD. Keep exports out of Git.
