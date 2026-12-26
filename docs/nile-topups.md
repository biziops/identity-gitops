# Nile top-ups in Commerce

The optional usdt_tron_nile channel quotes one test USDT for 100 test credits.
Only the isolated adapter reconciles receipts and records sandbox credits.
Commerce has no signing role. This channel cannot fund the production wallet,
exchange cash, or initiate payouts.

## Release prerequisites

Keep COMMERCE_NILE_SANDBOX unset until the installation has all of the following.

- An isolated Nile adapter and test ledger with receipt reconciliation. Terminate
  TLS at nile-api.payments.svc.cluster.local on port 8080 with a certificate
  trusted by Commerce. Restrict connectivity to the intended workload.
- A non-admin COMMERCE_NILE_TENANT and COMMERCE_NILE_PAYER_UUID matching the
  adapter's payer. Set distinct COMMERCE_NILE_SENDER and COMMERCE_NILE_RECEIVER
  as lowercase TRON hex addresses including the 41 prefix.
- A reviewed, self-contained checkout mounted read-only at
  /run/nile-checkout/index.html with its lowercase COMMERCE_NILE_CHECKOUT_SHA256.
  Use LF line endings, one inline script and one inline style. The page is public
  when enabled and must contain no secrets. Verify that the displayed address,
  QR code and token match the adapter and bindings before enabling.

Set COMMERCE_NILE_SANDBOX=true only in that installation. Removing the flag
disables new API access. Continue reconciling outstanding orders separately.

## Client contract

Payment Registry exposes GET /payment/v1/sandbox/topup-channels to the configured
payer. Bind PAYMENT_NILE_TENANT and PAYMENT_NILE_PAYER_UUID to the same values
as Commerce. Set PAYMENT_NILE_SANDBOX=true only after verifying Commerce.
Disable Registry discovery first when pausing the channel. Use a bearer token
and select X-RE8CH-Tenant when multiple memberships are available. Registry
returns links only. Never put the bearer token in a URL.

Before showing a payment action, verify eligibility with GET /commerce/v1/crypto/channels using a bearer token.
Only show the checkout link returned for the active payer. A disabled channel
returns 404. The checkout login page requires no session. All order operations
require a bearer token and an active tenant membership.

Create with an empty JSON object and reuse the same Idempotency-Key on retries.
Use the returned transfer id for status and receipt submission. Submit the
transaction hash and zero-based event index once. A successful submission only
acknowledges the receipt. Check state for confirmation and stop payment on
expiry or review. Never infer settlement from the browser or retry a transfer
after an ambiguous response.
