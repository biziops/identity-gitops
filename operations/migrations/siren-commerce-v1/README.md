# Siren migration review

Run `operations/migrations/siren-commerce-v1/test.sh` with PostgreSQL 18 tools on
PATH as a non-root user. It creates two temporary clusters using private Unix
sockets, exercises separate and shared database layouts and removes both.
The fixture uses a non-superuser with schema ownership and CREATEROLE.
Confirm those privileges independently before considering delivery.

`release.py` renders SQL to stdout and has no database client. Review the
source pins with every change. The billing bundle contains 124, 126, 128 and 133.
The payment bundle contains 122, 123, 125, 127 and 129–132. Each bundle is
one atomic statement with a local revision ledger. There is no distributed
transaction. A digest mismatch or untracked pre-existing object requires
inspection before retry. Keep checkout disabled until both sides are verified.

## Delivery boundary

The approved supplier Job pattern uses `re8ch_billing`. The additional name
`re8ch_payment_fixture` is reserved for the disposable split test. Confirm the
actual databases, primary, backups, prior migrations and distinct payment
read/write and read-only authenticator role names from authorized inventory.
Pass only those non-secret role names as `--rw` and `--ro`. Never infer a
database or login from a service name. Confirm that only the intended
authenticator can assume the event writer role.

Release requires separate review of the supplier's exact ConfigMap and Job
authority in `operations/releases` and the approved delivery contract. This
directory adds no release objects and grants no runtime authority. Do not use
the retired platform Billing route or expand the historical host peer migration
allowlist. After authorized delivery, compare each schema's
`siren_schema_revisions` rows with `sources.sha256`, verify effective role
permissions and exercise each consumer through the intended PostgREST adapter.

## Provider configuration upgrade

After verifying the backup and the existing payment installation, render only
migration 134 with `python3 operations/migrations/siren-commerce-v1/release.py
provider-config --database re8ch_billing`. This checks the eight payment
source hashes in the installed ledger and requires no login or role changes.
Rehearse the approved statement inside a transaction ending in ROLLBACK.
After application verify the new ledger digest, refresh the PostgREST schema
cache on both listeners and probe the read-only RPC with the service identity.
Keep checkout disabled pending verified merchant, app and webhook identifiers.

## Shared settlement upgrade

Render `python3 operations/migrations/siren-commerce-v1/release.py settlement --database re8ch_billing`.
It requires both original revision ledgers (122 through 134), an atomic
PostgreSQL 16+ session under the verified installer, a current protected
backup and a rollback rehearsal before commit. The same command can be
replayed. A different source digest aborts. Checkout switches remain separate.

The approved provider must exist and be enabled in
`bifurcate_metering.siren_merchants`. Bind the PayPal merchant and app from
verified protected provider settings with the installer-only
`payment.configure_siren_paypal`. The two non-secret destinations are locked
to the reviewed provider evidence. No client can update provider routing.
Ensure the buyer's CREDITS account and Siren's public zero-atom measurement
model are provisioned. The signed cash meter is `software.siren.request`
with revisions `siren-monthly-v1` and `siren-usage-v1`. Keep the separate
`catalog.siren.request` tariff at its published Credit rate. Existing model
revisions are immutable. Never use a model charging Credits for cash metering.

After signature verification the contract approver calls
`payment.siren_enroll` with the signed reference, evidence hash, tenant,
payer, provider, merchant, provider customer and revision. The monthly plan
also requires the matching unclaimed approval. Only verified paid events open
monthly windows. Pure usage enrollment returns the obligation for the wallet.
Use the current obligation returned by wallet status after a calendar rollover.

The existing measurement RPC records successful calls. It debits prepayment
atomically with the successful measurement. Rollback releases the entire
operation. Reuse the original event ID. Never submit failed requests.
The default approved automatic amount is 500 USD cents. Changes to
`payment.siren_settings` cannot exceed the customer's authorized maximum.
The worker must poll `siren_wallet_due` with the provider's merchant.
It also closes fully settled windows and carries subminimum charges forward.
Unclaimed or ambiguous orders require reconciliation if no response was
recorded in the five-hour dispatch window. Never replay with a new order ID.
Do not collect these periods with the legacy usage importer. Enrolled USD
windows have one collector. Keep evidence of mandate, route, agreement and
provider event IDs with the accounting audit.

## Self-service checkout upgrade (#565)

Render the authenticated checkout path separately. `python3 operations/migrations/siren-commerce-v1/release.py self-checkout --database re8ch_billing` checks both ledgers through 138 and installs 141. The release does not enable either channel. Review the exact bundle hash against the approved commit. The owner-authorized PostgreSQL installer needs schema ownership or transaction-local CREATE rights for payment and payment_api, and ownership of the original claim function. Leave no new login or persistent schema grants. The previous installation window is closed.

1. Keep new checkout requests disabled. Verify the primary, both immutable cash revisions, current grants, backup and protected archive readback. Rehearse the rendered statement in a transaction ending in ROLLBACK. Verify the old claim remains callable and the new order table is absent. Apply the identical statement, restore any temporary privileges in the same transaction and independently verify the 141 hash and RPC grants. Replaying the bundle checks the ledger and role boundary again.
2. Validate the restricted Stripe account and price, PayPal merchant, app and plan, and signed deliveries to both callback routes per provider. The existing provider verification job checks PayPal app binding but does not consume the merchant ID. Compare the independently verified IDs before enabling either channel. For first activation, use transaction-local settings `siren.stripe_account`, `siren.paypal_merchant` and `siren.paypal_app` bound by the installer, then execute `merchant-enable.sql` inside that transaction. This requires both providers to be disabled and no existing agreements or self-service orders. Rehearse with ROLLBACK and review the result before applying. Never send credentials to PostgreSQL. Independently read back the two enabled routes and their verified identifiers.
3. The payment function validates the authenticated tenant, spending authority and explicit terms before calling `siren_self_checkout`. Use the reference as the provider idempotency key and bind the returned hosted ID before redirecting. If a bound checkout exists, fetch it with the original provider. Resume only a matching open order. A different pending selection requires reconciliation, even after the local deadline. Only a verified terminal unpaid response may release it through `siren_self_expire`. Never release an order based on browser cancellation, timeout, a failed provider read, or a paid subscription cancellation. A verified monthly claim and paid event are separate operations. For prepaid orders verify the capture against `siren_self_lookup` and call `siren_self_prepaid` with the actual customer, amount and charge. No auto-topup or off-session authority is granted.
4. Roll back before commit with ROLLBACK. After commit, disable new checkout admission first. If the application entry point cannot be disabled independently, the installer can temporarily `revoke execute on function payment_api.siren_self_checkout(text,text,text,text,text) from payment_app_rw` and verify denial for payment_pgrst. Restore that exact grant to payment_app_rw only after repair. Preserve existing bindings, webhook processing, quota and refund handling. Do not deactivate merchant rows or restore a stale archive over received transactions. Reconcile every issued payment link before removing any code or schema. Keep the old contract flow available.

## Prepaid wallet discovery

After 141, render `python3 operations/migrations/siren-commerce-v1/release.py prepaid-discovery --database re8ch_billing` and follow the same protected backup, rollback rehearsal and independent readback steps. Check both the original wallet function owner and the installer's CREATE privilege on payment and payment_api before applying. The private original wallet function is no longer callable by the payment runtime. Only payment_pgrst may invoke the public wrapper.

A signed-in payer can query prepaid status with empty contract and provider fields. A refunded wallet with zero remaining balance is still discoverable. Reuse a nonempty pending_key for the current USD 5 top-up. When reconciliation_required is returned, do not send the payer to a new checkout. Resolve any conflicting orders or let the settlement worker advance the billing window. Discovery never opens a billing window, charges a customer or enables automatic top-ups.
