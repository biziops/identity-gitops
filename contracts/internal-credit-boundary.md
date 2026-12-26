# Internal Credit and funds-pool boundary

biziops/identity-gitops owns identity, Billing and Bifurcate. Customer infrastructure
supplies resources; it does not own supplier identity or the supplier release.

Every named internal Credit unit has its own immutable OmniLedger ledger.
Integer atoms, measurement quantities and exchange rates travel as exact decimal
strings. Ordinary posting requires one ledger/unit, a positive signed-bigint
amount, stable account locks, Serializable execution, exact source idempotency,
and admissible resulting balances. Only the dedicated issuance account can
have a debit balance. Issuance is a privileged funds operation, never Measurement
authority or an ordinary user's capability.

A model revision binds its provider wallet/Credit unit, measurement unit, bundle
quantity and atom price. A consumer explicitly grants capacity, a time window,
provider-reporting permission and a Credit budget. Reserving the budget moves
Credit into a dedicated quota escrow account. Measurements retain source,
reporting identity, evidence hash and exact quantity. They commit budget;
settlement atomically posts provider/platform portions at the captured fee
policy. A refund compensates the original portions and cannot exceed the
original settled charge. Refunds do not erase usage or restore quota capacity.
Closing rejects pending settlements and releases only unspent escrow.

Currency exchange uses an expiring explicit rational quote and two same-unit
funds-pool legs in one transaction. Output rounds down; insufficient output
liquidity rolls back the input leg. No ordinary cross-ledger posting is allowed.
External cash custody/evidence is separate from internal Credit. An external
provider receipt alone cannot mint Credit or pay a model. Cash exchange must
bind a funds pool and verified provider evidence; direct cash topup/order
creation endpoints return `410 cash_exchange_requires_funds_pool`.

Platform resource observations are independent of consent to charge. Exact
collector service authentication is required; source provenance is server-set.
Used capacity may exceed declared capacity and remains an observable fact.
Unattributed observations stay private and are not guessed into an organization.
The existing durable collector outbox delivers resource observations separately
from raw usage events. Namespace-to-organization attribution is explicit intent.

Normative models: [Billing](billing-model.md), [Bifurcate](bifurcate-model.md).
The checked Lean sources constrain structural changes; compilation is not a
proof that SQL, extensions, transport or production deployment refine the model.
Each service and customer revision needs its own functional acceptance evidence.
