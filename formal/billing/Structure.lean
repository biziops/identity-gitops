import Std

set_option autoImplicit false
set_option warningAsError true

/-! Normative Billing structure model. Authorization context and serial execution
    are premises supplied by the implementation, not consequences of this file. -/
namespace Biziops.Billing

inductive AssetUnit where
  | credit (code : String)
  deriving DecidableEq

/-- External cash is confined to a pool boundary; it is not a Billing asset unit. -/
structure PoolCash where
  currency : String
  minor : Int
  deriving DecidableEq

structure Ledger where
  id : String
  unit : AssetUnit
  deriving DecidableEq

inductive SystemOwner where
  | issuance | escrow | revenue
  deriving DecidableEq

inductive Owner where
  | personal (subject : String)
  | organization (organization : String)
  | system (name : SystemOwner)
  deriving DecidableEq

inductive AccountKind where
  | wallet | issuance | escrow | revenue
  deriving DecidableEq

structure Account where
  id : String
  ledger : Ledger
  owner : Owner
  kind : AccountKind
  closed : Bool
  balance : Int
  deriving DecidableEq

/-- Only the issuance system account may have the issuance debit policy. -/
def AccountShape (account : Account) : Prop :=
  account.id ≠ "" ∧ account.ledger.id ≠ "" ∧
  match account.kind with
  | .wallet => (∃ subject, account.owner = .personal subject) ∨
      (∃ organization, account.owner = .organization organization)
  | .issuance => account.owner = .system .issuance
  | .escrow => account.owner = .system .escrow
  | .revenue => account.owner = .system .revenue

/-- All stored nonissuance accounts must have a nonnegative balance, including
    credit counterparties before the next posting is admitted. -/
def BalancePolicy (account : Account) : Prop :=
  account.kind = .issuance ∨ 0 ≤ account.balance

def WellFormedAccount (account : Account) : Prop :=
  AccountShape account ∧ BalancePolicy account

inductive PostingKind where
  | purchase | refund | reserve | settle | release | usage | adjustment
  deriving DecidableEq

structure Posting where
  sourceRef : String
  businessRef : String
  kind : PostingKind
  debit : Account
  credit : Account
  amount : Int
  deriving DecidableEq

/-- An implementation-issued edge binds a verified business operation to exact
    counterparties. Possessing a caller-controlled edge is not authorization. -/
structure BusinessEdge where
  businessRef : String
  kind : PostingKind
  debitAccount : String
  creditAccount : String
  deriving DecidableEq

structure AuthorityContext where
  ownedWallets : List Owner
  businessEdges : List BusinessEdge
  serializable : Bool

/-- Wallet owners can reserve into escrow. Other postings require an exact
    business edge, including legitimate cross-organization supplier settlement. -/
def Authorized (context : AuthorityContext) (posting : Posting) : Prop :=
  (posting.kind = .reserve ∧ posting.debit.kind = .wallet ∧
    posting.debit.owner ∈ context.ownedWallets ∧ posting.credit.kind = .escrow) ∨
  ∃ edge ∈ context.businessEdges,
    edge.businessRef = posting.businessRef ∧ edge.kind = posting.kind ∧
    edge.debitAccount = posting.debit.id ∧ edge.creditAccount = posting.credit.id

structure Admissible (context : AuthorityContext) (posting : Posting) : Prop where
  debitWellFormed : WellFormedAccount posting.debit
  creditWellFormed : WellFormedAccount posting.credit
  sourcePresent : posting.sourceRef ≠ ""
  businessPresent : posting.businessRef ≠ ""
  positive : 0 < posting.amount
  distinctAccounts : posting.debit.id ≠ posting.credit.id
  sameLedger : posting.debit.ledger = posting.credit.ledger
  debitOpen : posting.debit.closed = false
  creditOpen : posting.credit.closed = false
  debitPolicy : posting.debit.kind = .issuance ∨ posting.amount ≤ posting.debit.balance
  authorized : Authorized context posting
  serialExecution : context.serializable = true

theorem nonserial_execution_rejected (context : AuthorityContext) (posting : Posting)
    (notSerializable : context.serializable = false) : ¬ Admissible context posting := by
  intro accepted
  have contradictory := accepted.serialExecution
  rw [notSerializable] at contradictory
  contradiction

def applyPosting (posting : Posting) : Account × Account :=
  ({posting.debit with balance := posting.debit.balance - posting.amount},
   {posting.credit with balance := posting.credit.balance + posting.amount})

theorem balanced (posting : Posting) :
    (applyPosting posting).1.balance + (applyPosting posting).2.balance =
      posting.debit.balance + posting.credit.balance := by
  simp [applyPosting]; omega

theorem nonissuance_debit_nonnegative (context : AuthorityContext) (posting : Posting)
    (accepted : Admissible context posting) (notIssuance : posting.debit.kind ≠ .issuance) :
    0 ≤ (applyPosting posting).1.balance := by
  have bound := accepted.debitPolicy.resolve_left notIssuance
  simp [applyPosting]; omega

theorem debit_result_well_formed (context : AuthorityContext) (posting : Posting)
    (accepted : Admissible context posting) : WellFormedAccount (applyPosting posting).1 := by
  refine ⟨accepted.debitWellFormed.1, ?_⟩
  change posting.debit.kind = .issuance ∨ 0 ≤ posting.debit.balance - posting.amount
  rcases accepted.debitPolicy with issuance | bound
  · exact Or.inl issuance
  · exact Or.inr (by omega)

theorem credit_result_well_formed (context : AuthorityContext) (posting : Posting)
    (accepted : Admissible context posting) : WellFormedAccount (applyPosting posting).2 := by
  refine ⟨accepted.creditWellFormed.1, ?_⟩
  change posting.credit.kind = .issuance ∨ 0 ≤ posting.credit.balance + posting.amount
  rcases accepted.creditWellFormed.2 with issuance | nonnegative
  · exact Or.inl issuance
  · have positive := accepted.positive
    exact Or.inr (by omega)

theorem posting_preserves_valid_account_states (context : AuthorityContext) (posting : Posting)
    (accepted : Admissible context posting) :
    WellFormedAccount (applyPosting posting).1 ∧ WellFormedAccount (applyPosting posting).2 := by
  exact ⟨debit_result_well_formed context posting accepted,
    credit_result_well_formed context posting accepted⟩

theorem admitted_results_remain_open (context : AuthorityContext) (posting : Posting)
    (accepted : Admissible context posting) :
    (applyPosting posting).1.closed = false ∧ (applyPosting posting).2.closed = false := by
  exact ⟨accepted.debitOpen, accepted.creditOpen⟩

theorem negative_nonissuance_input_rejected (account : Account)
    (notIssuance : account.kind ≠ .issuance) (negative : account.balance < 0) :
    ¬ WellFormedAccount account := by
  intro valid
  have nonnegative := valid.2.resolve_left notIssuance
  omega

theorem negative_credit_input_rejected (context : AuthorityContext) (posting : Posting)
    (notIssuance : posting.credit.kind ≠ .issuance) (negative : posting.credit.balance < 0) :
    ¬ Admissible context posting := by
  intro accepted
  exact negative_nonissuance_input_rejected posting.credit notIssuance negative
    accepted.creditWellFormed

theorem accepted_same_unit (context : AuthorityContext) (posting : Posting)
    (accepted : Admissible context posting) : posting.debit.ledger.unit = posting.credit.ledger.unit := by
  rw [accepted.sameLedger]

theorem closed_debit_rejected (context : AuthorityContext) (posting : Posting)
    (closed : posting.debit.closed = true) : ¬ Admissible context posting := by
  intro accepted
  have contradictory := accepted.debitOpen
  rw [closed] at contradictory
  contradiction

theorem closed_credit_rejected (context : AuthorityContext) (posting : Posting)
    (closed : posting.credit.closed = true) : ¬ Admissible context posting := by
  intro accepted
  have contradictory := accepted.creditOpen
  rw [closed] at contradictory
  contradiction

theorem mismatched_ledger_rejected (context : AuthorityContext) (posting : Posting)
    (different : posting.debit.ledger ≠ posting.credit.ledger) : ¬ Admissible context posting := by
  intro accepted
  exact different accepted.sameLedger

theorem explicit_business_edge_authorizes (context : AuthorityContext) (posting : Posting)
    (edge : BusinessEdge) (member : edge ∈ context.businessEdges)
    (business : edge.businessRef = posting.businessRef) (kind : edge.kind = posting.kind)
    (debit : edge.debitAccount = posting.debit.id) (credit : edge.creditAccount = posting.credit.id) :
    Authorized context posting := by
  exact Or.inr ⟨edge, member, business, kind, debit, credit⟩

/-- Immutable posting identity excludes mutable account balance snapshots. -/
structure JournalEntry where
  sourceRef : String
  businessRef : String
  kind : PostingKind
  ledger : Ledger
  debitAccount : String
  creditAccount : String
  amount : Int
  deriving DecidableEq

def entryOf (posting : Posting) : JournalEntry :=
  ⟨posting.sourceRef, posting.businessRef, posting.kind, posting.debit.ledger,
    posting.debit.id, posting.credit.id, posting.amount⟩

inductive Decision where
  | inserted | replay | conflict
  deriving DecidableEq

def append (journal : List JournalEntry) (entry : JournalEntry) : Decision × List JournalEntry :=
  match journal.find? (fun old => old.sourceRef == entry.sourceRef) with
  | none => (.inserted, journal ++ [entry])
  | some old => (if old = entry then .replay else .conflict, journal)

/-- The business admission path requires the structural/authority witness. The
    raw append function is only the journal algebra used in the following proofs. -/
def commit (context : AuthorityContext) (posting : Posting)
    (_accepted : Admissible context posting) (journal : List JournalEntry) :
    Decision × List JournalEntry := append journal (entryOf posting)

theorem admitted_entry_positive (context : AuthorityContext) (posting : Posting)
    (accepted : Admissible context posting) : 0 < (entryOf posting).amount := accepted.positive

theorem fresh_append_preserves_history (journal : List JournalEntry) (entry : JournalEntry)
    (fresh : journal.find? (fun old => old.sourceRef == entry.sourceRef) = none) :
    (append journal entry).2 = journal ++ [entry] := by simp [append, fresh]

theorem replay_preserves_history (journal : List JournalEntry) (entry : JournalEntry)
    (existing : journal.find? (fun old => old.sourceRef == entry.sourceRef) = some entry) :
    append journal entry = (.replay, journal) := by simp [append, existing]

theorem conflicting_replay_preserves_history (journal : List JournalEntry)
    (entry previous : JournalEntry)
    (existing : journal.find? (fun old => old.sourceRef == entry.sourceRef) = some previous)
    (different : previous ≠ entry) : append journal entry = (.conflict, journal) := by
  simp [append, existing, different]

/-- External money and Credits are distinct units linked by an immutable rate
    snapshot. Refunds carry the original purchase, never an unrelated wallet. -/
structure Purchase where
  id : String
  walletId : String
  currency : String
  capturedMinor : Int
  issuedCredits : Int
  rateId : String
  deriving DecidableEq

structure Refund where
  sourceRef : String
  purchaseId : String
  walletId : String
  currency : String
  amountMinor : Int
  creditsReversed : Int
  deriving DecidableEq

structure AdmissibleRefund (purchase : Purchase) (priorMinor priorCredits : Int)
    (refund : Refund) : Prop where
  originalPurchase : refund.purchaseId = purchase.id
  originalWallet : refund.walletId = purchase.walletId
  originalCurrency : refund.currency = purchase.currency
  sourcePresent : refund.sourceRef ≠ ""
  positive : 0 < refund.amountMinor
  priorMinorNonnegative : 0 ≤ priorMinor
  minorBound : priorMinor + refund.amountMinor ≤ purchase.capturedMinor
  priorCreditsNonnegative : 0 ≤ priorCredits
  creditsNonnegative : 0 ≤ refund.creditsReversed
  creditsBound : priorCredits + refund.creditsReversed ≤ purchase.issuedCredits

theorem refund_cumulative_bound (purchase : Purchase) (priorMinor priorCredits : Int)
    (refund : Refund) (accepted : AdmissibleRefund purchase priorMinor priorCredits refund) :
    refund.amountMinor ≤ purchase.capturedMinor ∧
      priorMinor + refund.amountMinor ≤ purchase.capturedMinor ∧
      priorCredits + refund.creditsReversed ≤ purchase.issuedCredits := by
  have minorBound := accepted.minorBound
  have nonnegative := accepted.priorMinorNonnegative
  have creditBound := accepted.creditsBound
  omega

theorem foreign_purchase_refund_rejected (purchase : Purchase) (priorMinor priorCredits : Int)
    (refund : Refund) (different : refund.purchaseId ≠ purchase.id) :
    ¬ AdmissibleRefund purchase priorMinor priorCredits refund := by
  intro accepted
  exact different accepted.originalPurchase

/-- SQL 059 splits a charge into provider and platform allocations. Zero legs
    are omitted in SQL; no zero-valued JournalEntry is admitted. -/
structure RevenueSplit where
  charged : Int
  provider : Int
  platform : Int
  providerNonnegative : 0 ≤ provider
  platformNonnegative : 0 ≤ platform
  conserved : provider + platform = charged

def allocateRevenue (charged fee : Int) (feeNonnegative : 0 ≤ fee)
    (feeBound : fee ≤ charged) : RevenueSplit :=
  ⟨charged, charged - fee, fee, by omega, feeNonnegative, by omega⟩

theorem computed_revenue_split_conserved (charged fee : Int) (feeNonnegative : 0 ≤ fee)
    (feeBound : fee ≤ charged) :
    (allocateRevenue charged fee feeNonnegative feeBound).provider +
      (allocateRevenue charged fee feeNonnegative feeBound).platform = charged := by
  simp [allocateRevenue]

theorem revenue_split_conserved (split : RevenueSplit) :
    split.provider + split.platform = split.charged := split.conserved

theorem revenue_legs_bounded (split : RevenueSplit) :
    split.provider ≤ split.charged ∧ split.platform ≤ split.charged := by
  have providerNonnegative := split.providerNonnegative
  have platformNonnegative := split.platformNonnegative
  have conserved := split.conserved
  omega

end Biziops.Billing

/-! Native GnuCash storage uses signed split quantities; API Credit balances use
    the inverse sign. A common positive denominator is retained without rounding. -/
namespace Biziops.Billing.GnuCash

structure NativePair where
  debitNumerator : Int
  creditNumerator : Int
  denominator : Nat

def encode (amount : Int) (scale : Nat) : NativePair :=
  ⟨amount, -amount, scale⟩

def Balanced (pair : NativePair) : Prop :=
  0 < pair.denominator ∧ pair.debitNumerator + pair.creditNumerator = 0

theorem native_pair_balanced (amount : Int) (scale : Nat) (positive : 0 < scale) :
    Balanced (encode amount scale) := by
  constructor
  · exact positive
  · change amount + -amount = 0
    omega

def creditBalance (nativeQuantity : Int) : Int := -nativeQuantity

theorem migration_balance_round_trip (balance : Int) :
    creditBalance (-balance) = balance := by
  simp [creditBalance]

theorem native_debit_preserves_api_effect (quantity amount : Int) :
    creditBalance (quantity + amount) = creditBalance quantity - amount := by
  simp only [creditBalance]
  omega

theorem native_credit_preserves_api_effect (quantity amount : Int) :
    creditBalance (quantity - amount) = creditBalance quantity + amount := by
  simp only [creditBalance]
  omega

theorem migrated_transfer_conserved (debit credit amount : Int) :
    (debit - amount) + (credit + amount) = debit + credit := by omega

end Biziops.Billing.GnuCash

namespace Biziops.Billing.Siren

/-- USD cents for the variable component only. The monthly fee has a separate obligation. -/
def AuthorizedOverage (approved : Prop) (creditAtoms used included cents : Nat) : Prop :=
  approved ∧ creditAtoms = 0 ∧ used ≤ included + 2000 ∧ cents = used - included

theorem authorized_overage_bounds {approved : Prop} {creditAtoms used included cents : Nat}
    (h : AuthorizedOverage approved creditAtoms used included cents) :
    approved ∧ creditAtoms = 0 ∧ cents ≤ 2000 ∧ (used ≤ included → cents = 0) := by
  obtain ⟨ha, hc, hu, hv⟩ := h
  exact ⟨ha, hc, by omega, by omega⟩

def ConsumerAdmission (actor owner tenant organization plan revision : String)
    (memberships : List String) (active : Prop) (capacity used : Nat) : Prop :=
  actor = owner ∧ tenant = organization ∧ tenant ∈ memberships ∧ plan = revision ∧
  active ∧ used + 1 ≤ capacity

theorem consumer_admission_scope {actor owner tenant organization plan revision : String}
    {memberships : List String} {active : Prop} {capacity used : Nat}
    (h : ConsumerAdmission actor owner tenant organization plan revision memberships active capacity used) :
    owner = actor ∧ organization ∈ memberships ∧ revision = plan ∧ active ∧ used < capacity := by
  obtain ⟨ha, ht, hm, hp, hx, hc⟩ := h
  exact ⟨ha.symm, ht ▸ hm, hp.symm, hx, by omega⟩

end Biziops.Billing.Siren

namespace Biziops.Billing.SelfUse

def closeSelfUse (payer provider : String) (seconds : Nat) : Option (Nat × Nat × Nat) :=
  if payer = provider then some (seconds, 0, 0) else none

theorem self_use_preserves_duration_without_sale (payer provider : String) (seconds : Nat) :
    closeSelfUse payer provider seconds = some (seconds, 0, 0) ↔ payer = provider := by
  simp [closeSelfUse]

end Biziops.Billing.SelfUse

namespace Biziops.Billing.RootCost

def rootDue (paid target : Nat) := target - paid

theorem root_cost_conservation (paid target : Nat) (h : paid ≤ target) :
    paid + rootDue paid target = target ∧ rootDue target target = 0 := by
  unfold rootDue
  omega

end Biziops.Billing.RootCost
