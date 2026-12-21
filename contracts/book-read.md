# Book read contract (v1, draft)

Issue: biziops/identity-gitops#514. Consumer: biziops/catalog#75 (Catalog book area).
Chart and perspective rules: biziops/account-books#8. Examples: `book-read.examples.json`.

Catalog reads the native GnuCash book only through these five Identity PostgREST RPCs,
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
- **Account ids** are opaque strings. In the distributor scope they are native 32-hex
  GUIDs. In a participant scope v1 uses `p:wallet:<wallet>`, `p:quota:<quota>`, group
  placeholders (`p:assets`, `p:wallets`, `p:quotas`, `p:equity`, `p:income-root`,
  `p:expense-root`) and derived accounts qualified by unit (`p:consumption:CREDITS`,
  `p:income:…`, `p:fee:…`, `p:refunds:…`, `p:source:…`, `p:payout:…`, `p:exchange:…`,
  `p:other:…`). Clients must not parse them. Placeholders have `unit: null`.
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
Amounts are the account's own, excluding children; `subtotal` additionally gives the
closing balance including descendants (or `null` when descendants use different units),
which the client may also compute. `register` is false for placeholders.

## `book_register(p_scope, p_account, p_start, p_end, p_filter, p_cursor, p_limit)`

GnuCash-style register. `p_account` is a `register` account from `book_accounts`, or
`null` to search the whole scope. Newest first. `p_filter` is an object:
`q` matches description, number, source reference and counterparty label
(case-insensitive substring, at most 100 characters); `kinds` filters by transaction
kind (`purchase`, `reserve`, `release`, `settle`, `refund`, `usage`, `adjustment`,
`exchange`, `posting`); `reconcile` is a subset of `n`, `c`, `y`. `p_cursor` is `null`
for the first page, then the previous `next`. `p_limit` defaults to 50, at most 200.
Each item is one split: `tx`, `split`, `posted`, `num`, `kind`, `description` (a short label
for the kind), `sourceRef` (the posting's source reference), `account`, `other` (the counterparty: `id` or
`null`, `label`, `type`, and `count` of other splits; a multi-split transaction shows
`count > 1` and the label `多个科目`), `debit`, `credit`, `unit`, `scale`, `reconcile`.
`balance` is the running balance after the row over the whole account, not the
filtered page, and is `null` in a scope-wide search. `count` is the number of rows
matching the filter.

## `book_transaction(p_transaction)`

One transaction with all its splits. Splits outside the caller's scope have
`account.id = null` and only a category `label`; their amounts remain visible because
they are the same Credit and the transaction must visibly balance per unit.
`evidence` carries the Bifurcate measurement (meter, quantity, unit, model revision,
measurement window, producer) when the transaction came from metering. `links` connect
an original and its refunds, the quota, the Catalog order and the service.

## `book_report(p_scope, p_kind, p_start, p_end, p_pivot)`

`p_kind`: `income`, `balance`, `cash`, `trial`, `ledger`. v1 implements `income`,
`balance` and `trial`; `cash` and `ledger` are refused with SQLSTATE `0A000` until
implemented, never returned empty. `p_pivot` (`account` or
`service`) applies to `income`. Reports are computed in the database from the same
splits as `book_accounts`. Every kind returns one generic table so the client renders
all of them alike:

`{kind, pivot, scope, start, end, columns:[{key,label}], rows:[{id?, code?, name,
depth, role, unit, scale, values:{<column key>: atoms|null}}], checks:[{label, ok}],
notes:[...], status:{estimate, pending, unpriced, gaps}, next}`

`role` is `section`, `account`, `subtotal` or `total`. Rows of different units are
never summed into one total; each unit gets its own subtotal and total rows. `checks`
carry the reconciliations (trial debits equal credits per unit; balance ties to
income). `status.estimate` is true when settlements are pending, devices are unpriced
or cost coverage has gaps. `cash` covers only funds-pool receipts and payments;
internal Credit movement is not cash. `ledger` (general ledger) lists per account the
opening, each posting and the closing, paginated with `next`.

## `book_quotas(p_scope, p_filter, p_cursor, p_limit)`

Directory of Bifurcate quotas visible in a scope, so Catalog can list every quota
instead of only the ones a browser has opened. `personal` and `organization` list
quotas funded by a wallet in scope (`side: consumer`) and quotas on a model owned by a
wallet in scope (`side: provider`); `distributor` lists all (`side: distributor`).
`p_filter`: `{q, state, side}`; `state` is `active`, `expired` (past `ends_at`, not yet
closed) or `closed`; `q` matches resource ref, model name, revision and meter.
`p_limit` 1–200 (default 50), newest first, `next` is an opaque cursor.

`{count, next, items:[{id, side, status, state, account, model:{id, name, revision,
meter, measurementUnit, ownerWallet}, consumerWallet, resourceRef, capacity, consumed,
available, startsAt, endsAt, allowProvider, feeBasisPoints, budget, committed, settled,
released, held, unit, scale, createdAt}]}`

Quantities are exact decimal strings; `budget`…`held` are atom strings of `unit`.
`account` is the `p:quota:<id>` register id on the consumer and distributor side and
null for providers (the escrow is not the provider's account). Actions on a quota
(read, close, reconcile) stay on the existing `bifurcate_quota_*` RPCs.

## Acceptance (SQL tests)

Cross-scope reads are refused; another organization's wallet never appears as a
counterparty id; pages are stable under concurrent posting; `trial` debits equal
credits per unit; `balance` ties to `income` per unit; results above 3,000 splits are
complete; every participant row maps back to exactly one native split.
