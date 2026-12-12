# Billing structural model contract

This is a normative extension contract for biziops PG Billing. The checked Lean
source is [Structure.lean](../formal/billing/Structure.lean); its implementation
mapping and outstanding refinement obligations are
[billing-model.json](billing-model.json). It complements the arithmetic posting
model in `formal/api/Accounting.lean` and the API conformance standard. It is not
a second ledger or a runtime theorem-evaluation service.

## Required extension procedure

A change to Billing accounts, ledgers, units, posting identity, settlement,
refunds, pricing bindings or their authorization MUST:

1. Update the relevant model definitions and preserve existing theorems, or name
   the intentional invariant change and replace its proof in the same review.
2. Update the SQL/API mapping, source digests and explicit refinement obligations.
   Every new root SQL migration must be classified. An Identity filename does not
   exempt a migration that introduces Billing or OmniLedger schema references.
3. Compile all normative Lean sources with the pinned compiler and run the
   structural contract gate. Do not add unproved assumptions or proof escapes to
   silence failed obligations. New `axiom`, `sorry`, `admit`, `unsafe`,
   `native_decide` and kernel-check bypass declarations are rejected in model
   source. Standard Lean kernel foundations are the existing trusted base.
4. Add implementation refinement tests for the changed relation: real database
   transaction behavior, API authority and state changes, exact units, concurrency
   and reversal/reconciliation as applicable. Existing tests and native acceptance
   remain independently required. A changed SHA-256 is a traceability update, not
   a refinement proof.
5. Keep each implementation status `refinement-required` in this model manifest.
   Validated runtime claims belong to scoped execution receipts with evidence,
   implementation revision, schema digest and environment. A future formal SQL
   refinement certificate needs its own reviewed format and verifier; renaming
   this field to `proved` cannot certify production.

Run from the repository root:

```sh
python3 formal/billing/check.py
python3 -m unittest discover -s formal/billing -p 'test_*.py'
```

`check.py` verifies the exact root SQL inventory, structural source and Lean
file digests, referenced model declarations and refinement status, rejects common
proof escapes, then invokes Lean 4.19.0 with warnings treated as errors. It uses
only the Python standard library. It is a repository conformance check, not a
sandbox for hostile Lean metaprograms; model source and compiler changes remain
reviewed code. Ordinary Identity-only SQL edits do not change locked Billing
source digests. New migrations require an explicit scope decision.

## Structural requirements and current implementation mapping

| Requirement | Normative model | Current authority / refinement obligation |
| --- | --- | --- |
| Ledger and exact unit | `Ledger`, `AssetUnit`, `accepted_same_unit` | SQL 055 `billing.omni_ledgers`, `billing.omni_accounts` and OmniLedger account ledger identity. The structural type admits only named internal `credit(code)` units. External `PoolCash` is a separate pool-boundary type and cannot be an ordinary Billing ledger unit. Existing SQL 055's single `CREDITS` constraint is implementation debt, not the product requirement. Distinct Credit units require an explicit quoted exchange with separately balanced source/target pool legs; no transfer implicitly crosses ledgers. |
| Owner and account kind | `WellFormedAccount` | Wallet owners are personal subjects or organizations; issuance, escrow and platform revenue are separate system owners. `WellFormedAccount` requires both `AccountShape` and `BalancePolicy`: every nonissuance account already has a nonnegative balance before admission; issuance retains its explicit negative-balance exception. SQL 055 `ensure_omni_account` grants debit-over-credit policy only to system issuance. |
| Posting admission | `Admissible`, `admitted_entry_positive`, closed-account rejection | Positive integer amount, nonempty source/business identity, distinct counterparties, same ledger/unit and both accounts open. Model admission must be refined to SQL 055 `omni_post` and extension account policy; application callers cannot supply proof objects to bypass database checks. |
| Conservation and valid-state closure | `balanced`, `nonissuance_debit_nonnegative`, `debit_result_well_formed`, `credit_result_well_formed`, `posting_preserves_valid_account_states` | Debit and credit move the same amount. Admission requires both original account states to be valid; afterward both counterparties retain their identity/ledger/ownership/kind shape and balance policy. A previously negative nonissuance credit account is rejected, rather than hidden by an incoming credit. `admitted_results_remain_open` also preserves both open-account flags. Lean `Int` is unbounded; PostgreSQL `bigint` overflow/rounding bounds require actual implementation tests. |
| Serializable admission | `nonserial_execution_rejected` | SQL 055 requires a Serializable transaction and configures PostgREST login roles accordingly. The model assumes an authenticated execution context; it does not establish database isolation or network retry correctness. |
| Authorized counterparties | `Authorized`, `BusinessEdge`, `explicit_business_edge_authorizes` | Wallet-owner reservation is scoped to that owner. Other operations require a context-issued edge bound to business reference, posting kind and exact debit/credit account IDs. SQL/API role, membership, service-owner and provider validation must establish that context. Caller-provided JSON is never a trusted edge. |
| Immutable journal and idempotency | `entryOf`, `commit`, append/replay/conflict theorems | SQL 055 `billing.omni_transfer_refs.source_ref`, transfer IDs, kind, counterparties and amount; SQL 057 wallet/key quote uniqueness and conflict validation. The immutable journal entry excludes mutable account balance snapshots. Actual application-role mutation denial and concurrent linearization remain implementation obligations. |
| Purchase-linked cumulative refund | `Purchase`, `Refund`, `AdmissibleRefund` and refund theorems | SQL 048 `topups`, `topup_refunds` and `post_refunded_topup`; SQL 064 native WeChat payment binding. Currency, wallet and purchase must match; cumulative external money and reversed Credits cannot exceed the original. The cumulative floor conversion formula, callback signature and exact provider/payment correspondence require implementation refinement tests. |
| Supplier/platform split | `RevenueSplit`, `allocateRevenue`, conservation and bounded-leg theorems | SQL 059 `allocate_revenue` and `revenue_allocations`: provider organization wallet receives its leg and system revenue receives the platform leg. This supersedes interpreting SQL 055's earlier platform-revenue-only quote finish as the final marketplace model. The effective basis-point fee is frozen by the operation's price/time policy; zero legs produce no posting. |

## Legal cross-organization settlement

Supplier payment is intentionally a cross-owner operation. Customer wallet or
reserved escrow may pay an organization supplier wallet and platform revenue
through separately bound business edges. The model does not require debit and
credit owners to be equal. It requires authenticated business authority and exact
counterparty/reference binding in addition to structural admission. An arbitrary
foreign wallet transfer cannot become a provider settlement merely by choosing
`kind = settle`.

Provider contribution Credits are also distinct from collected customer cash:
future issuance needs a reviewed capacity/usage evidence reference, policy/rate
revision, exact recipient and unique source key. Neither the `issuance` account
kind nor a successful theorem licenses arbitrary minting by an ordinary caller.

## Proof boundary

The compiled proofs establish the declared integer model's admission consequences,
posting conservation, nonnegative nonissuance state before admission and preservation of both debit and credit account validity,
closed/mismatched-ledger rejection, explicit business-edge authorization,
sequential append/replay/conflict behavior, purchase-linked refund bounds and
provider/platform split arithmetic. Some admissibility invariants are premises
represented by proof-bearing structures; their presence does not prove the
implementation constructs those structures correctly.

They do not prove the deployed SQL, OmniLedger extension binary, real IdP/IAM,
serializable database scheduler, provider signatures, fee-floor conversion,
finite-width arithmetic, successful external payment, cash settlement, or concurrent
journal behavior. The manifest enumerates those remaining obligations. No
production financial state or credential is read or mutated by this model change.

## Internal Credit and external cash boundary

Credit ledgers may represent multiple named internal assets. A measurement consumes
its approved quota and Credit budget in the exact agreed unit. It cannot mint Credit,
cash out, or implicitly exchange currencies. External cash conversion belongs only
to the funds-pool interface. Cross-Credit exchange binds a quote, rational rate and
rounding policy, and uses one balanced transfer in each unit through its pool account.
The Bifurcate model in `formal/bifurcate/Measurements.lean` formalizes those separate
pool legs. Historical purchase/refund fields in this model describe the pool boundary;
they do not make cash a general `AssetUnit`.
