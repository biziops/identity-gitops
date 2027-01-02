# Disposable marketplace contract

`marketplace.sql` and `marketplace_cancel.sql` are optional isolated integration-test installations. Production compose does not load them. The private Unix-socket PostgreSQL cluster in `tests/check.sh` opts in using `marketplace.disposable_test=on` and is destroyed on exit. Do not install these contracts into an existing ledger.

Only the installer may invoke these functions. Actor and tenant arrays are trusted caller inputs, not JWT verification. Never grant these routines to authenticated or anonymous roles. Explicit test account allowlists restrict both payer and provider. Prices use versioned CNY minor amounts with an immutable explicit numerator/denominator conversion into CREDITS; rounding is upward. Subscription rows retain price, rate and native transfer references. Cancellation disables entitlement without refunding settled funds.

This validates native fixed-price test settlement only. Catalog routes, production subscription management and P1 metering integration are not implemented by this fixture.
