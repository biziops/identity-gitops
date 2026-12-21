# Book read contract (v1, draft)

Issue: biziops/identity-gitops#514. Consumer: biziops/catalog#75 (Catalog book area).
Chart and perspective rules: biziops/account-books#8. Examples: `book-read.examples.json`.

Catalog reads the native GnuCash book only through these four Identity PostgREST RPCs,
`POST https://db-rw.re8ch.com/identity/rest/v1/rpc/<name>`, with the User Hub bearer
session. They are read-only. The current `billing_wallets` and `my_journal` stay until
Catalog has moved; the new RPCs do not change any posting path.

## Shared rules

- **Scope** `p_scope`: `personal` (the caller's own wallets), `organization` (the
  caller's *active* organization from `my_tenant_runtime_contexts`; a browser cannot
  name another one) or `distributor` (the platform book; only platform operators of
  the `re8ch` organization). Anything else is `403`.
- **Perspective.** The native book is the distributor's book: customer wallets are its
  liabilities. `personal` and `organization` scopes are shown from the participant's own
  side, following the role table below. The same split is never copied; it is
  presented with the participant's account type and sign. This is the Bifurcate rule:
  one standard resource forks into purposes whose contexts are asymmetric.
- **Amounts** are integer atom strings with the unit's `scale`. Different units are never
  added, converted or valued implicitly. Every amount object carries its `unit`.
- **Debit/credit** use the perspective's own sign: for a participant, money arriving in
  its available Credit is a debit to an asset.
- **Account ids** are opaque strings. Real native accounts use their 32-hex GUID;
  participant accounts that group several native accounts use `p:<role>[:<ref>]`.
  Clients must not parse them.
- **Counterparties.** A split outside the caller's scope is shown only as a category
  label (for example `服务消耗 · Strata 存储`), never as another party's wallet id.
- **Time.** Timestamps are UTC ISO strings. `p_start` is inclusive, `p_end` exclusive.
  Period presets (day, month, quarter, year) are computed by the client in
  Asia/Shanghai and sent as explicit bounds.
- **Errors.** `401`/`403` session or scope; `400` with `code` `22023` for invalid
  arguments. An error is never returned as a short but complete-looking result; a
  truncated list always carries `next`.

## Participant role table

| Native role (distributor book) | Distributor shows | Participant shows (code, type) |
|---|---|---|
| `consumer-wallet` | 2110 liability | P1110 Credit 可用, asset |
| `quota-escrow` (per quota) | 2120 liability | P1120 配额预留 · <model>, asset |
| `subscription-deferred` | 2130 liability | P1130 订阅预付, asset |
| `provider-proceeds` (the provider's wallet receiving settlement) | 2210 liability | P1110 Credit 可用, asset; the settling leg is P4110 服务收入, income |
| `platform-fee` | 4210 income | P5210 平台费, expense (provider side) |
| `issuance` | 3200 equity | P3100 Credit 购入/发放, equity-like source (shown as 充值来源) |
| consumption on settle | escrow → proceeds/fee | P5110 服务消耗 · <service>, expense (consumer side) |
| refund | reverses the original | P4910 退款 (provider) / P5110 negative (consumer), linked to the original |

A participant who is both consumer and provider sees both sides in one tree.

## `book_accounts(p_scope, p_start, p_end)`

Account tree with balances for the period. Returns every account in scope, including
placeholders, ordered parent before child. `opening` is the balance before `p_start`,
`debit`/`credit` the period movement, `closing` the balance before `p_end`.
`subtotal` is the closing balance including descendants, or `null` when descendants
use different units. `register` is false for placeholders.

## `book_register(p_account, p_start, p_end, p_query, p_kinds, p_cursor, p_limit)`

GnuCash-style register of one account (from `book_accounts`, any `register` account).
Newest first. `p_query` matches description, number, source reference and counterparty
label (case-insensitive substring, at most 100 characters). `p_kinds` filters by
transaction kind (`purchase`, `reserve`, `release`, `settle`, `refund`, `usage`,
`adjustment`, `exchange`, `posting`). `p_cursor` is `null` for the first page, then the
previous `next`. `p_limit` defaults to 50, at most 200. `balance` is the running
balance after the row, computed over the whole account, not the filtered page.
`count` is the number of rows matching the filter. `reconcile` is GnuCash's `n`, `c` or `y`.

## `book_transaction(p_transaction)`

One transaction with all its splits. Splits outside the caller's scope have
`account.id = null` and only a category `label`; their amounts remain visible because
they are the same Credit and the transaction must visibly balance per unit.
`evidence` carries the Bifurcate measurement (meter, quantity, unit, model revision,
measurement window, producer) when the transaction came from metering. `links` connect
an original and its refunds, the quota, the Catalog order and the service.

## `book_report(p_scope, p_kind, p_start, p_end, p_pivot)`

`p_kind`: `income`, `balance`, `cash`, `trial`, `ledger`. `p_pivot` (`account` or
`service`) applies to `income`. Reports are computed in the database from the same
splits as `book_accounts`; they are grouped per unit (`sections`) and never sum
across units. `status` reports pending settlements, unpriced devices and missing cost
coverage; when any are present the report is an estimate and says so.
`cash` covers only funds-pool receipts and payments; internal Credit movement is not
cash. `ledger` is the general ledger: per account, opening, each posting and closing,
paginated with `next` like the register.

## Acceptance (SQL tests)

Cross-scope reads are refused; another organization's wallet never appears as a
counterparty id; pages are stable under concurrent posting; `trial` debits equal
credits per unit; `balance` ties to `income` per unit; results above 3,000 splits are
complete; every participant row maps back to exactly one native split.
