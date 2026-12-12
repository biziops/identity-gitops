import Std

set_option autoImplicit false
set_option warningAsError true

namespace Biziops.Bifurcate

/-- Internal assets are named Credit units. External money is not this type. -/
structure CreditUnit where
  code : String
  deriving DecidableEq

structure Model where
  id : String
  provider : String
  meter : String
  measurementUnit : String
  deriving DecidableEq

inductive EvidenceClass where
  | declared | providerAuthenticated | platformObserved
  deriving DecidableEq

structure Quota where
  id : String
  model : Model
  consumer : String
  wallet : String
  resource : String
  start : Int
  finish : Int
  capacity : Int
  consumed : Int
  active : Bool
  providerDelegated : Bool
  deriving DecidableEq

structure Measurement where
  quota : String
  event : String
  model : String
  meter : String
  wallet : String
  resource : String
  unit : String
  quantity : Int
  start : Int
  finish : Int
  evidence : String
  origin : EvidenceClass
  deriving DecidableEq

structure Context where
  actor : String
  now : Int
  platformResource : Option String
  deriving DecidableEq

/-- Quantities are integer atoms at scale 10^9; parsing must reject extra precision. -/
def Shape (q : Quota) : Prop :=
  q.id ≠ "" ∧ q.model.id ≠ "" ∧ q.model.meter ≠ "" ∧
  q.model.measurementUnit ≠ "" ∧ q.wallet ≠ "" ∧ q.resource ≠ "" ∧ q.start < q.finish

def Valid (q : Quota) : Prop :=
  Shape q ∧ 0 ≤ q.capacity ∧ 0 ≤ q.consumed ∧ q.consumed ≤ q.capacity

def Binding (q : Quota) (m : Measurement) : Prop :=
  m.quota = q.id ∧ m.model = q.model.id ∧ m.meter = q.model.meter ∧
  m.wallet = q.wallet ∧ m.resource = q.resource ∧ m.unit = q.model.measurementUnit

def Authorized (q : Quota) (c : Context) : Prop :=
  c.actor = q.consumer ∨
  (q.providerDelegated = true ∧ c.actor = q.model.provider) ∨
  c.platformResource = some q.resource

def EvidenceAllowed (q : Quota) (c : Context) (m : Measurement) : Prop :=
  m.origin ≠ .platformObserved ∨ c.platformResource = some q.resource

def Admissible (q : Quota) (c : Context) (m : Measurement) : Prop :=
  Valid q ∧ q.active = true ∧ (q.start ≤ c.now ∧ c.now < q.finish) ∧
  Binding q m ∧ Authorized q c ∧ EvidenceAllowed q c m ∧
  m.event ≠ "" ∧ m.evidence.length = 64 ∧
  (q.start ≤ m.start ∧ m.start < m.finish ∧ m.finish ≤ q.finish ∧ m.finish ≤ c.now + 300) ∧
  0 < m.quantity ∧ q.consumed + m.quantity ≤ q.capacity

instance (q : Quota) (m : Measurement) : Decidable (Binding q m) := by
  unfold Binding; infer_instance
instance (q : Quota) (c : Context) : Decidable (Authorized q c) := by
  unfold Authorized; infer_instance
instance (q : Quota) (c : Context) (m : Measurement) : Decidable (Admissible q c m) := by
  unfold Admissible Valid Shape Binding Authorized EvidenceAllowed; infer_instance

def consume (q : Quota) (m : Measurement) : Quota :=
  { q with consumed := q.consumed + m.quantity }

def remaining (q : Quota) : Int := q.capacity - q.consumed

theorem consumption_preserves_validity (q : Quota) (c : Context) (m : Measurement)
    (accepted : Admissible q c m) : Valid (consume q m) := by
  rcases accepted with ⟨valid, _, _, _, _, _, _, _, _, positive, fits⟩
  rcases valid with ⟨shape, capacity, consumed, _⟩
  refine ⟨shape, capacity, ?_, fits⟩
  simp only [consume]
  omega

theorem capacity_conserved (q : Quota) : remaining q + q.consumed = q.capacity := by
  simp [remaining]

def revoke (q : Quota) : Quota := { q with active := false }

theorem revoke_preserves_validity (q : Quota) (valid : Valid q) : Valid (revoke q) := valid

theorem revoked_rejects_new_admission (q : Quota) (c : Context) (m : Measurement) :
    ¬ Admissible (revoke q) c m := by
  intro accepted
  have bad := accepted.2.1
  simp [revoke] at bad

theorem expired_rejects_new_admission (q : Quota) (c : Context) (m : Measurement)
    (expired : q.finish ≤ c.now) : ¬ Admissible q c m := by
  intro accepted
  have current := accepted.2.2.1.2
  omega

theorem over_capacity_rejected (q : Quota) (c : Context) (m : Measurement)
    (over : q.capacity < q.consumed + m.quantity) : ¬ Admissible q c m := by
  intro accepted
  have fits := accepted.2.2.2.2.2.2.2.2.2.2
  omega

theorem untrusted_physical_claim_rejected (q : Quota) (c : Context) (m : Measurement)
    (physical : m.origin = .platformObserved)
    (unbound : c.platformResource ≠ some q.resource) : ¬ Admissible q c m := by
  intro accepted
  have evidence := accepted.2.2.2.2.2.1
  rcases evidence with notPhysical | bound
  · exact notPhysical physical
  · exact unbound bound

inductive Decision where
  | accepted | replay | conflict | denied
  deriving DecidableEq

structure State where
  quota : Quota
  journal : List Measurement
  deriving DecidableEq

/-- The journal lookup is quota-scoped. Replays do not consume capacity twice. -/
def record (s : State) (c : Context) (m : Measurement) : Decision × State :=
  if Binding s.quota m ∧ Authorized s.quota c then
    match s.journal.find? (fun old => old.quota == m.quota && old.event == m.event) with
    | some old => (if old = m then .replay else .conflict, s)
    | none => if Admissible s.quota c m then
        (.accepted, ⟨consume s.quota m, s.journal ++ [m]⟩) else (.denied, s)
  else (.denied, s)

theorem replay_no_effect (s : State) (c : Context) (m : Measurement)
    (permission : Binding s.quota m ∧ Authorized s.quota c)
    (existing : s.journal.find? (fun old => old.quota == m.quota && old.event == m.event) = some m) :
    record s c m = (.replay, s) := by simp [record, permission, existing]

theorem conflict_no_effect (s : State) (c : Context) (m old : Measurement)
    (permission : Binding s.quota m ∧ Authorized s.quota c)
    (existing : s.journal.find? (fun entry => entry.quota == m.quota && entry.event == m.event) = some old)
    (different : old ≠ m) : record s c m = (.conflict, s) := by
  simp [record, permission, existing, different]

theorem accepted_record_preserves_validity (s : State) (c : Context) (m : Measurement)
    (permission : Binding s.quota m ∧ Authorized s.quota c)
    (fresh : s.journal.find? (fun old => old.quota == m.quota && old.event == m.event) = none)
    (accepted : Admissible s.quota c m) : Valid (record s c m).2.quota := by
  simp only [record, if_pos permission, fresh, if_pos accepted]
  exact consumption_preserves_validity s.quota c m accepted

structure Budget where
  quota : String
  unit : CreditUnit
  wallet : String
  escrow : String
  priceVersion : String
  rateVersion : String
  consent : Bool
  active : Bool
  total : Int
  reserved : Int
  settled : Int
  released : Int
  deriving DecidableEq

def BudgetShape (b : Budget) : Prop :=
  b.quota ≠ "" ∧ b.unit.code ≠ "" ∧ b.wallet ≠ "" ∧ b.escrow ≠ "" ∧
  b.wallet ≠ b.escrow ∧ b.priceVersion ≠ "" ∧ b.rateVersion ≠ "" ∧ b.consent = true

def ValidBudget (b : Budget) : Prop :=
  BudgetShape b ∧ 0 ≤ b.reserved ∧ 0 ≤ b.settled ∧ 0 ≤ b.released ∧
  b.reserved + b.settled + b.released = b.total

structure Charge where
  quota : String
  measurement : String
  source : String
  unit : CreditUnit
  amount : Int
  platformFee : Int
  deriving DecidableEq

def ChargeAdmissible (b : Budget) (ch : Charge) : Prop :=
  ValidBudget b ∧ b.active = true ∧ ch.quota = b.quota ∧ ch.unit = b.unit ∧
  ch.measurement ≠ "" ∧ ch.source ≠ "" ∧ 0 < ch.amount ∧ ch.amount ≤ b.reserved ∧
  0 ≤ ch.platformFee ∧ ch.platformFee ≤ ch.amount

def settle (b : Budget) (ch : Charge) : Budget :=
  {b with reserved := b.reserved - ch.amount, settled := b.settled + ch.amount}

theorem settlement_preserves_budget (b : Budget) (ch : Charge)
    (accepted : ChargeAdmissible b ch) : ValidBudget (settle b ch) := by
  rcases accepted with ⟨valid, _, _, _, _, _, positive, fits, _, _⟩
  rcases valid with ⟨shape, reserve, settled, released, conserved⟩
  refine ⟨shape, ?_, ?_, released, ?_⟩ <;> simp only [settle] <;> omega

theorem settlement_split_conserved (ch : Charge) :
    (ch.amount - ch.platformFee) + ch.platformFee = ch.amount := by omega

theorem different_credit_unit_rejected (b : Budget) (ch : Charge)
    (different : ch.unit ≠ b.unit) : ¬ ChargeAdmissible b ch := by
  intro accepted
  exact different accepted.2.2.2.1

def close (b : Budget) : Budget :=
  {b with active := false, reserved := 0, released := b.released + b.reserved}

theorem close_preserves_budget (b : Budget) (valid : ValidBudget b) : ValidBudget (close b) := by
  rcases valid with ⟨shape, reserve, settled, released, conserved⟩
  refine ⟨shape, by simp [close], settled, ?_, ?_⟩ <;> simp only [close] <;> omega

theorem close_releases_only_unspent (b : Budget) :
    (close b).reserved = 0 ∧ (close b).released - b.released = b.reserved ∧
    (close b).settled = b.settled := by simp [close]; omega

structure Settlement where
  source : String
  measurement : String
  wallet : String
  unit : CreditUnit
  gross : Int
  refunded : Int
  deriving DecidableEq

structure Refund where
  source : String
  settlement : String
  measurement : String
  wallet : String
  unit : CreditUnit
  amount : Int
  deriving DecidableEq

def ValidSettlement (s : Settlement) : Prop :=
  0 ≤ s.gross ∧ 0 ≤ s.refunded ∧ s.refunded ≤ s.gross

def RefundAdmissible (s : Settlement) (r : Refund) : Prop :=
  ValidSettlement s ∧ r.source ≠ "" ∧ r.settlement = s.source ∧
  r.measurement = s.measurement ∧ r.wallet = s.wallet ∧ r.unit = s.unit ∧
  0 < r.amount ∧ s.refunded + r.amount ≤ s.gross

def compensate (s : Settlement) (r : Refund) : Settlement :=
  {s with refunded := s.refunded + r.amount}

theorem refund_preserves_validity (s : Settlement) (r : Refund)
    (accepted : RefundAdmissible s r) : ValidSettlement (compensate s r) := by
  rcases accepted with ⟨valid, _, _, _, _, _, positive, bound⟩
  rcases valid with ⟨gross, refunded, _⟩
  refine ⟨gross, ?_, bound⟩
  simp only [compensate]; omega

theorem refund_preserves_original_charge (s : Settlement) (r : Refund) :
    (compensate s r).gross = s.gross ∧ (compensate s r).source = s.source := by
  simp [compensate]

/-- Compensation does not erase physical consumption or original journal entries. -/
def compensateState (s : State) (_r : Refund) : State := s

theorem refund_does_not_restore_physical_quota (s : State) (r : Refund) :
    (compensateState s r).quota.consumed = s.quota.consumed ∧
    (compensateState s r).journal = s.journal := by simp [compensateState]

/-- Cash enters only the pool interface; it cannot inhabit ordinary Credit postings. -/
structure PoolCash where
  currency : String
  minor : Int
  deriving DecidableEq

structure ExchangeQuote where
  sourceUnit : CreditUnit
  targetUnit : CreditUnit
  numerator : Int
  denominator : Int
  sourceAtoms : Int
  targetAtoms : Int
  quoteRef : String
  rounding : String
  deriving DecidableEq

def ValidExchange (x : ExchangeQuote) : Prop :=
  x.sourceUnit ≠ x.targetUnit ∧ x.sourceUnit.code ≠ "" ∧ x.targetUnit.code ≠ "" ∧
  x.quoteRef ≠ "" ∧ x.rounding = "floor" ∧ 0 < x.numerator ∧ 0 < x.denominator ∧
  0 < x.sourceAtoms ∧ x.targetAtoms = x.sourceAtoms * x.numerator / x.denominator ∧
  0 < x.targetAtoms

def quotedExchange (source target : CreditUnit) (amount numerator denominator : Int)
    (reference : String) : ExchangeQuote :=
  ⟨source, target, numerator, denominator, amount,
    amount * numerator / denominator, reference, "floor"⟩

theorem quote_uses_explicit_floor (source target : CreditUnit)
    (amount numerator denominator : Int) (reference : String) :
    (quotedExchange source target amount numerator denominator reference).targetAtoms =
      amount * numerator / denominator := rfl

example : ValidExchange (quotedExchange ⟨"ACCEPT_A"⟩ ⟨"ACCEPT_B"⟩ 101 3 2 "quote") := by
  unfold ValidExchange quotedExchange
  decide

structure PoolLeg where
  unit : CreditUnit
  customerBefore : Int
  poolBefore : Int
  amount : Int
  deriving DecidableEq

def debitPoolLeg (leg : PoolLeg) : Int × Int :=
  (leg.customerBefore - leg.amount, leg.poolBefore + leg.amount)

def creditPoolLeg (leg : PoolLeg) : Int × Int :=
  (leg.customerBefore + leg.amount, leg.poolBefore - leg.amount)

theorem source_pool_leg_conserved (leg : PoolLeg) :
    (debitPoolLeg leg).1 + (debitPoolLeg leg).2 = leg.customerBefore + leg.poolBefore := by
  simp [debitPoolLeg]; omega

theorem target_pool_leg_conserved (leg : PoolLeg) :
    (creditPoolLeg leg).1 + (creditPoolLeg leg).2 = leg.customerBefore + leg.poolBefore := by
  simp [creditPoolLeg]; omega

/-- Exchange consists of two individually balanced, unit-bound pool legs. -/
def ExchangeBound (x : ExchangeQuote) (source target : PoolLeg) : Prop :=
  ValidExchange x ∧ source.unit = x.sourceUnit ∧ target.unit = x.targetUnit ∧
  source.amount = x.sourceAtoms ∧ target.amount = x.targetAtoms ∧
  source.amount ≤ source.customerBefore ∧ target.amount ≤ target.poolBefore

theorem exchange_never_overdraws (x : ExchangeQuote) (source target : PoolLeg)
    (accepted : ExchangeBound x source target) :
    0 ≤ (debitPoolLeg source).1 ∧ 0 ≤ (creditPoolLeg target).2 := by
  rcases accepted with ⟨_, _, _, _, _, sourceBound, targetBound⟩
  simp only [debitPoolLeg, creditPoolLeg]; omega

/-- An out-of-scope call cannot inspect or alter another quota journal. -/
theorem unauthorized_record_no_effect (s : State) (c : Context) (m : Measurement)
    (unbound : ¬ (Binding s.quota m ∧ Authorized s.quota c)) :
    record s c m = (.denied, s) := by simp [record, unbound]

theorem wrong_measurement_unit_rejected (q : Quota) (c : Context) (m : Measurement)
    (different : m.unit ≠ q.model.measurementUnit) : ¬ Admissible q c m := by
  intro accepted
  exact different accepted.2.2.2.1.2.2.2.2.2

theorem foreign_refund_rejected (s : Settlement) (r : Refund)
    (different : r.measurement ≠ s.measurement) : ¬ RefundAdmissible s r := by
  intro accepted
  exact different accepted.2.2.2.1

/-- Rating must bind the budget to an already admitted event, not a bare event name. -/
def RatedChargeAdmissible (s : State) (b : Budget) (ch : Charge) : Prop :=
  ChargeAdmissible b ch ∧ ch.quota = s.quota.id ∧ b.wallet = s.quota.wallet ∧
  ∃ m ∈ s.journal, m.event = ch.measurement ∧ Binding s.quota m

theorem rated_settlement_preserves_budget (s : State) (b : Budget) (ch : Charge)
    (accepted : RatedChargeAdmissible s b ch) : ValidBudget (settle b ch) :=
  settlement_preserves_budget b ch accepted.1

/-- Generic atomic journal algebra for charge/refund/exchange. Authentication is
    checked before lookup; state-dependent admission is checked only for new keys.
    Charge keys must be (quota, measurement), not a caller-chosen new source ID. -/
def once {S E K : Type} [DecidableEq E] [DecidableEq K]
    (key : E → K) (effect : S → E → S) (authorized admissible : Bool)
    (state : S) (journal : List E) (entry : E) : Decision × S × List E :=
  if authorized then
    match journal.find? (fun old => decide (key old = key entry)) with
    | some old => (if old = entry then .replay else .conflict, state, journal)
    | none => if admissible then (.accepted, effect state entry, journal ++ [entry])
        else (.denied, state, journal)
  else (.denied, state, journal)

theorem financial_replay_no_effect {S E K : Type} [DecidableEq E] [DecidableEq K]
    (key : E → K) (effect : S → E → S) (admissible : Bool)
    (state : S) (journal : List E) (entry : E)
    (existing : journal.find? (fun old => decide (key old = key entry)) = some entry) :
    once key effect true admissible state journal entry = (.replay, state, journal) := by
  simp [once, existing]

theorem financial_conflict_no_effect {S E K : Type} [DecidableEq E] [DecidableEq K]
    (key : E → K) (effect : S → E → S) (admissible : Bool)
    (state : S) (journal : List E) (entry old : E)
    (existing : journal.find? (fun previous => decide (key previous = key entry)) = some old)
    (different : old ≠ entry) :
    once key effect true admissible state journal entry = (.conflict, state, journal) := by
  simp [once, existing, different]

private def fixtureQuota : Quota :=
  ⟨"quota", ⟨"model", "provider", "tokens", "token"⟩,
    "consumer", "wallet", "resource", 0, 100, 2000000000000, 0, true, true⟩
private def fixtureContext : Context := ⟨"provider", 50, none⟩
private def fixtureMeasurement : Measurement :=
  ⟨"quota", "event", "model", "tokens", "wallet", "resource", "token",
    1234567890123, 1, 40,
    "0000000000000000000000000000000000000000000000000000000000000000",
    .providerAuthenticated⟩

-- Kernel-reduced concrete guard cases, using synthetic identities and exact atoms.
example : (record ⟨fixtureQuota, []⟩ fixtureContext fixtureMeasurement).1 = .accepted := by decide
example : (record ⟨revoke fixtureQuota, []⟩ fixtureContext fixtureMeasurement).1 = .denied := by decide
example : (record ⟨fixtureQuota, []⟩ ⟨"foreign", 50, none⟩ fixtureMeasurement).1 = .denied := by decide
example : (record ⟨fixtureQuota, []⟩ fixtureContext
    { fixtureMeasurement with quantity := 2000000000001 }).1 = .denied := by decide
example : (record ⟨fixtureQuota, [fixtureMeasurement]⟩ fixtureContext fixtureMeasurement).1 = .replay := by decide
example : (record ⟨fixtureQuota, [fixtureMeasurement]⟩ fixtureContext
    { fixtureMeasurement with quantity := 1 }).1 = .conflict := by decide
example : (record ⟨fixtureQuota, []⟩ fixtureContext
    { fixtureMeasurement with origin := .platformObserved }).1 = .denied := by decide

/-- Normative exact ceil: the negative of mathematical floor, not decimal division. -/
def ceilRatio (numerator denominator : Int) : Int := -((-numerator) / denominator)

/-- Quantity and bundle are both fixed-scale measurement atoms, so scales cancel. -/
def measurementPrice (quantity bundle price : Int) : Int :=
  ceilRatio (quantity * price) bundle

def platformFee (charged basisPoints : Int) : Int := charged * basisPoints / 10000

/-- A partial refund returns the change in cumulative floor, preserving the remainder. -/
def partialRefundDelta (previous next allocation charged alreadyReturned : Int) : Int :=
  (previous + next) * allocation / charged - alreadyReturned

/-- The ordinary Charge constructor uses the same normative operations as the vectors. -/
def pricedCharge (quota measurement source : String) (unit : CreditUnit)
    (quantity bundle price basisPoints : Int) : Charge :=
  let amount := measurementPrice quantity bundle price
  ⟨quota, measurement, source, unit, amount, platformFee amount basisPoints⟩

theorem priced_charge_computes_exact_fee (quota measurement source : String) (unit : CreditUnit)
    (quantity bundle price basisPoints : Int) :
    (pricedCharge quota measurement source unit quantity bundle price basisPoints).platformFee =
      platformFee (measurementPrice quantity bundle price) basisPoints := rfl

-- These reduce the actual normative operations. No floating/decimal oracle is introduced.
example : measurementPrice 200000000000000000001 100000000000000000000 1 = 3 := by decide
example : (pricedCharge "q" "m" "s" ⟨"A"⟩ 200000000000000000001
    100000000000000000000 1 1000).amount = 3 := by decide
example : (quotedExchange ⟨"A"⟩ ⟨"B"⟩ 9223372036854775807 1 2 "quote").targetAtoms =
    4611686018427387903 := by decide
example : platformFee 9223372036854775807 1000 = 922337203685477580 := by decide
example : partialRefundDelta 0 9223372036854775806 922337203685477580
    9223372036854775807 0 = 922337203685477579 := by decide
example : partialRefundDelta 9223372036854775806 1 922337203685477580
    9223372036854775807 922337203685477579 = 1 := by decide

inductive WalletOwner where
  | personal (subject : String)
  | organization (reference : String)
  deriving DecidableEq

inductive TreasuryRole where
  | owner | admin | billing | member
  deriving DecidableEq

structure TreasuryContext where
  actor : String
  memberships : List (String × TreasuryRole)
  deriving DecidableEq

/-- Only verified personal ownership or organization owner/admin can manage treasury. -/
def treasuryCanManage (owner : WalletOwner) (context : TreasuryContext) : Bool :=
  match owner with
  | .personal subject => context.actor == subject
  | .organization reference => context.memberships.any (fun membership =>
      membership.1 == reference && (membership.2 == .owner || membership.2 == .admin))

structure OwnedBalance where
  account : String
  owner : WalletOwner
  unit : CreditUnit
  balance : Int
  deriving DecidableEq

structure WithdrawalState where
  pool : OwnedBalance
  wallet : OwnedBalance
  deriving DecidableEq

def ValidBalance (balance : OwnedBalance) : Prop :=
  balance.account ≠ "" ∧ balance.unit.code ≠ "" ∧ 0 ≤ balance.balance

def ValidWithdrawalState (state : WithdrawalState) : Prop :=
  ValidBalance state.pool ∧ ValidBalance state.wallet ∧ state.pool.account ≠ state.wallet.account

def WithdrawAdmissible (state : WithdrawalState) (context : TreasuryContext) (amount : Int) : Prop :=
  ValidWithdrawalState state ∧ treasuryCanManage state.pool.owner context = true ∧
  state.wallet.owner = state.pool.owner ∧ state.wallet.unit = state.pool.unit ∧
  0 < amount ∧ amount ≤ state.pool.balance

instance (state : WithdrawalState) (context : TreasuryContext) (amount : Int) :
    Decidable (WithdrawAdmissible state context amount) := by
  unfold WithdrawAdmissible ValidWithdrawalState ValidBalance
  infer_instance

/-- Reuse the existing pool-to-customer transfer algebra; this is not cash-out. -/
def withdraw (state : WithdrawalState) (amount : Int) : WithdrawalState :=
  let leg := creditPoolLeg ⟨state.pool.unit, state.wallet.balance, state.pool.balance, amount⟩
  ⟨{state.pool with balance := leg.2}, {state.wallet with balance := leg.1}⟩

theorem withdrawal_conserved (state : WithdrawalState) (amount : Int) :
    (withdraw state amount).wallet.balance + (withdraw state amount).pool.balance =
      state.wallet.balance + state.pool.balance := by
  simpa [withdraw] using target_pool_leg_conserved
    ⟨state.pool.unit, state.wallet.balance, state.pool.balance, amount⟩

theorem withdrawal_preserves_validity (state : WithdrawalState) (context : TreasuryContext)
    (amount : Int) (accepted : WithdrawAdmissible state context amount) :
    ValidWithdrawalState (withdraw state amount) := by
  rcases accepted with ⟨⟨⟨poolId, poolUnit, poolBalance⟩,
    ⟨walletId, walletUnit, walletBalance⟩, distinct⟩, _, _, _, positive, liquid⟩
  refine ⟨⟨poolId, poolUnit, ?_⟩, ⟨walletId, walletUnit, ?_⟩, distinct⟩ <;>
    simp only [withdraw, creditPoolLeg] <;> omega

theorem withdrawal_foreign_owner_rejected (state : WithdrawalState) (context : TreasuryContext)
    (amount : Int) (different : state.wallet.owner ≠ state.pool.owner) :
    ¬ WithdrawAdmissible state context amount := by
  intro accepted
  exact different accepted.2.2.1

theorem withdrawal_foreign_unit_rejected (state : WithdrawalState) (context : TreasuryContext)
    (amount : Int) (different : state.wallet.unit ≠ state.pool.unit) :
    ¬ WithdrawAdmissible state context amount := by
  intro accepted
  exact different accepted.2.2.2.1

theorem billing_membership_is_not_treasury (actor reference : String) :
    treasuryCanManage (.organization reference) ⟨actor, [(reference, .billing)]⟩ = false := by
  simp [treasuryCanManage]

theorem insufficient_pool_rejected (state : WithdrawalState) (context : TreasuryContext)
    (amount : Int) (insufficient : state.pool.balance < amount) :
    ¬ WithdrawAdmissible state context amount := by
  intro accepted
  have liquid := accepted.2.2.2.2.2
  omega

/-- Native request semantics never apply the arithmetic transition after a denial. -/
def requestWithdrawal (state : WithdrawalState) (context : TreasuryContext) (amount : Int) :
    Decision × WithdrawalState :=
  if WithdrawAdmissible state context amount then (.accepted, withdraw state amount)
  else (.denied, state)

theorem withdrawal_request_preserves_validity (state : WithdrawalState)
    (context : TreasuryContext) (amount : Int) (valid : ValidWithdrawalState state) :
    ValidWithdrawalState (requestWithdrawal state context amount).2 := by
  unfold requestWithdrawal
  split
  · exact withdrawal_preserves_validity state context amount ‹_›
  · exact valid

theorem withdrawal_preserves_owner_and_unit (state : WithdrawalState)
    (context : TreasuryContext) (amount : Int) (accepted : WithdrawAdmissible state context amount) :
    (withdraw state amount).wallet.owner = (withdraw state amount).pool.owner ∧
    (withdraw state amount).wallet.unit = (withdraw state amount).pool.unit :=
  ⟨accepted.2.2.1, accepted.2.2.2.1⟩

theorem withdrawal_balances_nonnegative (state : WithdrawalState)
    (context : TreasuryContext) (amount : Int) (accepted : WithdrawAdmissible state context amount) :
    0 ≤ (withdraw state amount).pool.balance ∧ 0 ≤ (withdraw state amount).wallet.balance := by
  have valid := withdrawal_preserves_validity state context amount accepted
  exact ⟨valid.1.2.2, valid.2.1.2.2⟩

theorem partial_refund_keeps_cumulative_floor
    (previous next allocation charged alreadyReturned : Int) :
    alreadyReturned + partialRefundDelta previous next allocation charged alreadyReturned =
      (previous + next) * allocation / charged := by
  unfold partialRefundDelta
  omega

private def organizationPool : WithdrawalState :=
  ⟨⟨"pool", .organization "org", ⟨"A"⟩, 100⟩,
    ⟨"wallet", .organization "org", ⟨"A"⟩, 0⟩⟩

example : WithdrawAdmissible organizationPool ⟨"actor", [("org", .owner)]⟩ 40 := by
  unfold WithdrawAdmissible ValidWithdrawalState ValidBalance treasuryCanManage organizationPool
  decide
example : ¬ WithdrawAdmissible
    {organizationPool with wallet := ⟨"personal-wallet", .personal "actor", ⟨"A"⟩, 0⟩}
    ⟨"actor", [("org", .admin)]⟩ 40 := by
  unfold WithdrawAdmissible ValidWithdrawalState ValidBalance treasuryCanManage organizationPool
  decide
example : ¬ WithdrawAdmissible organizationPool ⟨"actor", [("org", .billing)]⟩ 40 := by
  unfold WithdrawAdmissible ValidWithdrawalState ValidBalance treasuryCanManage organizationPool
  decide

example : (requestWithdrawal organizationPool ⟨"actor", [("org", .billing)]⟩ 40).1 = .denied := by decide
example : (requestWithdrawal organizationPool ⟨"actor", [("org", .owner)]⟩ 101).2 = organizationPool := by decide
example : (requestWithdrawal organizationPool ⟨"actor", [("org", .admin)]⟩ 40).2.pool.balance = 60 := by decide
example : (requestWithdrawal organizationPool ⟨"actor", [("org", .admin)]⟩ 40).2.wallet.balance = 40 := by decide

end Biziops.Bifurcate
