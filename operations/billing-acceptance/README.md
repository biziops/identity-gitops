# Native isolated Billing acceptance

`native_fixture.py` runs the actual compiled Billing HTTP server and PostgREST
against a purpose-tagged disposable PostgreSQL database with real OmniLedger.
It creates three ordinary native IdP accounts, obtains their own sessions, keeps
credentials in memory and exposes only a private operator Unix socket. Shutdown
logs out, verifies refresh-token revocation, deletes accounts and stops children.
A 30-minute deadline provides the same cleanup on an abandoned run.

The operator supplies approved IdP binding references and non-secret endpoint
intent in a private profile, builds the reviewed server once, and extracts the
locked existing PostgREST artifact. No production business rows may be copied.
`apply_migrations.py` uses the authorized host's local PostgreSQL peer operator;
SQL and source digests commit atomically. It accepts only the reviewed 076–080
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
