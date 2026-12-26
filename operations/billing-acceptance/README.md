# Native isolated Billing acceptance

`native_fixture.py` runs the actual compiled Billing HTTP server and PostgREST
against a purpose-tagged disposable PostgreSQL database with the canonical native GnuCash SQL book.
It creates three ordinary native IdP accounts, obtains their own sessions, keeps
credentials in memory and exposes only a private operator Unix socket. Shutdown
logs out, verifies refresh-token revocation, deletes accounts and stops children.
A 30-minute deadline provides the same cleanup on an abandoned run.

The operator supplies approved IdP binding references and non-secret endpoint
intent in a private profile, builds the reviewed server once, and extracts the
locked existing PostgREST artifact. No production business rows may be copied.
`apply_migrations.py` uses the authorized host's local PostgreSQL peer operator;
SQL and source digests commit atomically. It accepts only the reviewed 076–082
migration set and the explicit Billing/disposable database boundary. Reapplying
an unchanged digest is a no-op; a changed applied source is rejected.

Run the repeatable native cases on that host:

```sh
sudo python3 native_scenarios.py --root "$FIXTURE_ROOT" --output "$PRIVATE_REPORT"
```

The cases use actual ordinary-account HTTP authentication for business actions.
Exact-rational regressions cover large bundle ceil, signed-bigint FX floor,
original fee allocation and the final partial-refund atom. Pool tests cover
owner-only liquidity return, replay, overdraw denial and each-unit reconciliation.
Unit registration and genesis are explicitly isolated setup, not cash-payment
or official-provider evidence. Reports record per-case outcomes and must be
published in the owning Issue with exact source/artifact digests. They must not
be checked into the repository or promoted into customer accepted-state.

External-provider tests must use an official test endpoint and test credentials.
WeChat Pay APIv3 currently publishes no independent sandbox; see its
[official safety guidance](https://pay.wechatpay.cn/doc/v3/merchant/4012073699).
Local signed callback fixtures do not qualify as official-provider acceptance.

Online authority is now the serializable PostgreSQL native-book adapter, not
the desktop engine per API request. Every post commits native transactions and
splits with domain state. Native GnuCash engine read-back checks an isolated
snapshot; desktop concurrent production writes are never enabled. Real migration
backups/restore rehearsals are private and separate from schema-only API fixtures.

### GnuCash authority cutover

`gnucash_backup_rehearsal.py` takes a consistent private custom-format backup,
restores it without replaying extension balance triggers, reconciles every old
balance and source fingerprint, applies 081/082 in that closed restore, and
opens/exports/reopens the resulting native book with GnuCash 5.14. It never
starts an HTTP service for restored customer data. Keep its archive and evidence
on the authorized host; publish only aggregate success flags.

Apply 081 to production, register the verified private backup witness in
`billing.gnc_migration_backup`, then apply 082 with `apply_migrations.py`.
082 rejects a witness for a different ledger fingerprint or SQL revision.
The transaction freezes the old writer and switches the existing RPC signatures
together. If the fingerprint changed, repeat the backup rehearsal. Do not bypass
the guard. Release the Billing-only PostgREST cache revision independently, then
run the ordinary-account public API probes and a fresh native snapshot check.

Native positions use the symmetric signed range ±9223372036854775807 atoms;
the issuance counter-position must also remain representable by GnuCash.
`gnucash_snapshot.py` labels the exported root as a private verified snapshot;
this metadata change is confined to the disposable engine copy. Production
positions, identifiers, source keys and posting dates are never rewritten by the
snapshot validator. Desktop writes into the live database are not supported.

### Existing Re8ch wallet compatibility consumer

083 exposes native wallet positions through a dedicated read-only Billing view.
084 replaces only the existing Identity `credits_wallets` read RPC with a private
`postgres_fdw` projection. PG Identity checks the real user and the current active
organization; balances and identifiers are read from GnuCash. No old ledger is a
fallback, and no financial rows are changed. The existing frozen shared runtime
is not redeployed. New consumers use the native HTTP APIs directly.

`install_wallet_projection.py` applies the reviewed sources on the authorized
local database host, provisions a constrained reader with a memory-only random
password held in PostgreSQL's private FDW user mapping, verifies the remote view
before committing the Identity handoff, and stores the old RPC definition in a
new private evidence directory. The connection is local and SSL-required. The
reader has no write or native-table privileges. Keep source hashes with the
supplier migration ledgers and verify ordinary callers and the live Re8ch tool.

The adopted PostgreSQL local HBA authenticates members of `dbrole_readonly`.
The dedicated reader joins it with both INHERIT and SET disabled, so this
authentication membership does not convey the group's data privileges. Do not
broaden HBA or grant raw native-table access to make this projection connect.
