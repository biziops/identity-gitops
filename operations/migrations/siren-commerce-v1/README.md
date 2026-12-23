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
