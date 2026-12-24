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
