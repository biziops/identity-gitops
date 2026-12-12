import Accounting
import Lean.Data.Json

open Lean Biziops

namespace Assurance

/- One synthetic principal with valid login credentials. Live checks bind the
   actual subject and HTTP status. Revocation invalidates future refreshes,
   without assuming immediate expiry of self-contained access tokens. -/
inductive Auth where
  | login | refresh | revoke

structure Session where
  active : Bool
  generation : Nat
  deriving DecidableEq

def authStep (s : Session) (a : Auth) : Session × Bool :=
  match a with
  | .login => (⟨true, s.generation + 1⟩, true)
  | .refresh => if s.active then (⟨true, s.generation + 1⟩, true) else (s, false)
  | .revoke => (⟨false, s.generation⟩, s.active)

theorem refreshRotates (s : Session) (h : s.active = true) :
    authStep s .refresh = (⟨true, s.generation + 1⟩, true) := by
  simp [authStep, h]

theorem noRefreshAfterRevoke (s : Session) :
    let closed := (authStep s .revoke).1
    authStep closed .refresh = (closed, false) := by
  simp [authStep]

/- Single currency and one charge. Capture includes settlement. Supplier
   aggregates provider and platform proceeds in this observable projection. -/
inductive Entry where
  | reserve | capture | refund | release

def transfer (s : Balances) (e : Entry) (n : Int) : Balances :=
  match e with
  | .reserve => reserve s n
  | .capture => settle s n
  | .refund => refund s n
  | .release => release s n

def Valid (s : Balances) : Prop :=
  0 ≤ s.wallet ∧ 0 ≤ s.escrow ∧ 0 ≤ s.supplier

def allowed (s : Balances) (e : Entry) (n : Int) : Prop :=
  0 < n ∧ n ≤ (match e with
    | .reserve => s.wallet
    | .capture | .release => s.escrow
    | .refund => s.supplier)

instance (s : Balances) (e : Entry) (n : Int) : Decidable (allowed s e n) := by
  unfold allowed
  infer_instance

theorem soundTransfer (s : Balances) (e : Entry) (n : Int)
    (v : Valid s) (ok : allowed s e n) :
    Valid (transfer s e n) ∧ total (transfer s e n) = total s := by
  cases e <;> simp [Valid, allowed, transfer, reserve, settle, refund, release, total] at * <;> omega

structure World where
  session : Session
  ledger : Balances

def authenticate (s : World) (a : Auth) : World :=
  {s with session := (authStep s.session a).1}

def postEntry (s : World) (e : Entry) (n : Int) : World :=
  {s with ledger := transfer s.ledger e n}

theorem authFrame (s : World) (a : Auth) :
    (authenticate s a).ledger = s.ledger := rfl

theorem billingFrame (s : World) (e : Entry) (n : Int) :
    (postEntry s e n).session = s.session := rfl

def authTrace (s : Session) : List Auth → List Json
  | [] => []
  | a :: rest =>
    let (next, ok) := authStep s a
    let op := match a with
      | .login => "login"
      | .refresh => "refresh"
      | .revoke => "revoke"
    Json.mkObj [("op", toJson op), ("allowed", toJson ok)] :: authTrace next rest

def ledgerTrace (s : Balances) : List (Entry × Int) → List Json
  | [] => []
  | (e, n) :: rest =>
    let t := transfer s e n
    let op := match e with
      | .reserve => "reserve"
      | .capture => "capture"
      | .refund => "refund"
      | .release => "release"
    Json.mkObj [("op", toJson op), ("amount", toJson n), ("wallet", toJson t.wallet),
      ("escrow", toJson t.escrow), ("supplier", toJson t.supplier)] :: ledgerTrace t rest

def start : Balances := ⟨10000, 0, 0⟩
def entries : List (Entry × Int) :=
  [(.reserve, 1000), (.capture, 124), (.refund, 24), (.refund, 100), (.release, 876)]

def checkedEnd (s : Balances) : List (Entry × Int) → Option Balances
  | [] => some s
  | (e, n) :: rest =>
    if allowed s e n then checkedEnd (transfer s e n) rest else none

theorem checkedInvariant (s t : Balances) (xs : List (Entry × Int))
    (v : Valid s) (accepted : checkedEnd s xs = some t) :
    Valid t ∧ total t = total s := by
  induction xs generalizing s with
  | nil =>
    simp [checkedEnd] at accepted
    subst t
    exact ⟨v, rfl⟩
  | cons head rest ih =>
    obtain ⟨e, n⟩ := head
    simp only [checkedEnd] at accepted
    split at accepted
    · next ok =>
        obtain ⟨valid, conserved⟩ := soundTransfer s e n v ok
        obtain ⟨finalValid, finalTotal⟩ := ih _ valid accepted
        exact ⟨finalValid, finalTotal.trans conserved⟩
    · contradiction

theorem traceRestores : checkedEnd start entries = some start := by decide

def traces := Json.mkObj [
  ("identity", toJson (authTrace ⟨false, 0⟩ [.login, .refresh, .revoke, .refresh])),
  ("billing", toJson (ledgerTrace start entries))]

end Assurance

def main : IO Unit := IO.println Assurance.traces.compress
