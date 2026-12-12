# Bifurcate quota and Measurement model

The normative Lean source is `formal/bifurcate/Measurements.lean`; the finite
invariant inventory and pinned model digest are in `bifurcate-model.json`.
This extends the Billing structure contract without adding a ledger, a runtime
code evaluator or a second authority for physical resource measurements.

## Exact quantities and quota admission

A model declares its provider, meter and exact measurement unit. A consumer quota
binds that model/meter, consumer wallet, resource, time window and capacity. Lean
uses integer atoms at scale `10^9`. The native parser must reject inputs with more
than nine decimal places instead of silently rounding them; monetary Credit atoms
remain a separate integer quantity in an explicitly named internal asset.

`record` is an executable decision function. It checks exact quota/model/meter/
wallet/resource/unit binding and current authority before its quota-scoped event
lookup. Only the consumer, an explicitly delegated model provider, or a platform
collector bound to that resource may submit. A fresh event must be positive,
within quota and time bounds, and have a correctly shaped evidence commitment.
The event must fit remaining capacity atomically. The function returns accepted,
replay, conflict or denied; HTTP transport success alone cannot replace this result.

The compiled transition proofs establish that accepted consumption preserves a
valid quota state, capacity accounting is conserved, and unauthorized, revoked,
expired, over-capacity or wrong-unit new admissions are rejected. Identical full
payload replay does not consume again. A changed payload under the same scoped
key returns conflict without changing the quota or journal. Seven Measurement-specific synthetic,
kernel-reduced executable cases also exercise these decisions directly, including
`1234.567890123` represented as `1234567890123` atoms.

A quota admission is different from an observation. Platform-observed resource
capacity must come from an authenticated collector bound to that resource;
ordinary consumers/providers cannot turn declarations into physical evidence by
selecting an enum or providing a hash. Late or rejected observations must remain
in the implementation's separate observation/audit stream with their rejection or
pending status; they do not become admitted consumption or charges. The model
rejects new admissions after closure/expiry but permits authorized exact replay
of an existing receipt without effect.

## Credit budget, settlement and compensation

A billable quota needs consumer consent, immutable price/rate references, exact
Credit unit and a budget held in that quota's distinct escrow account. Budget
state separates reserved, gross settled and released atoms. Their sum remains the
original approved total. `settle` moves only a positive amount within the remaining
reserve. The provider/platform legs sum to exactly that charge. `close` releases
only the unused reserve and never clears gross settlement history.

Rating must refer to an already admitted Measurement in the same quota and
consumer wallet (`RatedChargeAdmissible`). Charge uniqueness is the pair
`(quota, measurement)`, not a caller's ability to choose a fresh source identifier.
The `once` journal algebra supports charge, refund and exchange key spaces:
current authentication is checked before lookup; exact replay and conflicting
payloads leave both financial state and original journal unchanged. Serializable
SQL and the implementation's unique constraints must refine that atomic algebra.

A refund binds original settlement, Measurement, consumer wallet and Credit unit.
Its positive cumulative amount cannot exceed the original gross charge. It updates
compensation state while retaining the original charge identity and gross amount.
Refunds append financial compensation entries; they never delete the original
posting or restore physical quota consumption. Provider/refund authorization and
allocation-specific available balances must be verified by the native service;
the refund arithmetic model is not a grant for a consumer to refund itself.

## Multiple Credit units and the cash pool boundary

Internal ledgers use named `CreditUnit` values. Budget, charge and refund stay in
one exact unit; neither a normal Measurement nor its settlement accepts external
cash or performs implicit exchange. The existing Billing `AssetUnit` likewise now
has only `credit(code)`; its `PoolCash` is a distinct boundary type.

Cross-Credit exchange requires an immutable quote, positive rational rate and an
explicit rounding policy. The modeled policy is floor, computed by `quotedExchange`; the compiled example
checks `101 × 3 / 2 = 151` internal atoms. Source customer→pool and
target pool→customer are two separate unit-bound legs; each conserves its own
asset. The source customer and target pool cannot be overdrawn. There is no
cross-ledger transfer whose debit and credit silently use different units.
External cash conversion may enter or leave only through the funds-pool interface.
A different rounding or exchange policy must extend the model and replace or add
its proofs in the same review; it cannot be inferred from a display currency name.

## Extension and acceptance gates

Run from repository root:

```sh
python3 formal/bifurcate/check.py
python3 -m unittest discover -s formal/bifurcate -p 'test_*.py'
python3 formal/billing/check.py
```

The first command checks the locked model, invariant declarations and forbidden
proof escapes, then requires Lean 4.19.0 compilation with warnings as errors.
Its static `verify()` has no compiler dependency so ordinary test jobs can reject
stale declarations without installing Lean. The accounting-model job must invoke
the command itself; skipping compilation cannot satisfy model acceptance.

Changes to the API's quantity/unit, identity/binding, quota window, delegation,
consent, price/rate snapshot, escrow, idempotency key, refund relationship or pool
exchange policy must update this model, its invariant inventory and native SQL/API
refinement tests together. Update source mappings only against reviewed stable
implementation source. A new digest proves traceability, not implementation
correctness. The parent implementation under #222 is intentionally not locked
while it is changing.

## Proof boundary

The compiled model proves its explicit integer state transitions and rejection
consequences. It does not prove the IdP verifies a caller, a collector observes
physical truth, a hash matches real evidence, PostgreSQL serializes concurrent
transactions, native APIs implement the predicates, a finite-width amount fits
SQL, or a payment provider moved money. `Context` is supplied by the verified
service authority; it must never be trusted caller JSON. Actual implementations,
concurrent/idempotent native requests, resource observations, database roles,
per-unit reconciliation and provider/pool boundaries require independent scoped
execution receipts. `implementationRefinement` stays `required-separately`.

## Exact arithmetic at large integer boundaries

`measurementPrice` is the single normative per-Measurement price calculation;
`pricedCharge` uses it and `platformFee` directly. Its ceil is mathematical
negative-floor (`-((-numerator) / denominator)`), using exact Lean integer division.
The admissible domain is nonnegative price/quantity and a strictly positive bundle.
The existing `quotedExchange` remains the exchange operation. `partialRefundDelta`
computes the difference from the cumulative floor, so successive partial refunds
carry the remainder rather than rounding each leg independently.

Kernel-reduced vectors exercise those operations themselves, without a second
floating or decimal test oracle:

| Operation | Inputs | Exact result |
| --- | --- | --- |
| Measurement ceil / constructed Charge | `(200000000000000000001 × 1) / 100000000000000000000` | `3` atoms |
| Existing quoted exchange floor | `9223372036854775807 × 1 / 2` | `4611686018427387903` atoms |
| Platform fee floor | `9223372036854775807 × 1000 / 10000` | `922337203685477580` atoms |
| First partial allocation refund | Gross `9223372036854775807`, allocation `922337203685477580`, refund `9223372036854775806` | `922337203685477579` atoms |
| Final partial allocation refund | Same gross/allocation, previous gross refund `9223372036854775806`, next refund `1`, previous allocation returned `922337203685477579` | `1` atom |

A database `numeric` division that rounds before `ceil` or `floor` does not refine
these definitions, even if ordinary small values pass. The SQL implementation may
use exact quotient/remainder arithmetic, but must preserve these mathematical
results and native API idempotency. Finite PostgreSQL `bigint` output bounds remain
an explicit implementation admission requirement; Lean `Int` itself is unbounded.

## Owner-bound Credit pool withdrawals

A withdrawal is an internal Credit transfer from a pool to a wallet. It reuses the
existing `creditPoolLeg` algebra, rather than implementing another posting oracle.
`WithdrawAdmissible` requires valid nonnegative initial balances, distinct accounts,
a positive liquid amount, the same exact Credit unit, and **equal destination and
pool owners**. Equality includes the owner constructor and reference: an organization
pool cannot withdraw to an administrator's personal wallet.

`treasuryCanManage` accepts the verified personal owner or the organization's
`owner`/`admin` membership. A `billing` membership is not treasury authority.
`requestWithdrawal` is the executable gated operation: denied requests retain the
original state; admitted requests preserve valid balances, owner/unit binding and
pool-plus-wallet total. The proof and concrete cases cover organization-to-personal
rejection, billing-only rejection, insufficient liquidity without mutation, and
an authorized 40-atom withdrawal producing pool 60 and wallet 40.

The native implementation must derive `TreasuryContext` from the real IdP and
validate wallet/pool ownership independently of caller fields. Read-only pool and
reconciliation visibility may use broader organization read permission; that does
not imply withdrawal authority. This operation never converts or pays external cash.
