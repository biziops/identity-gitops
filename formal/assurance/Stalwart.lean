import Lean.Data.Json

namespace Stalwart

structure Principal where
  issuer : String
  sub : String
  tenant : String
  instanceRef : String
  deriving DecidableEq

structure Mailbox where
  instanceRef : String
  accountId : String
  deriving DecidableEq

-- Shared access is represented by ACLs, never a second primary owner.
structure Directory where
  primary : Principal → Option Mailbox
  owner : Mailbox → Option Principal
  address : Mailbox → String
  revision : Principal → Nat

def Bound (d : Directory) (p : Principal) (m : Mailbox) : Prop :=
  p.instanceRef = m.instanceRef ∧ d.primary p = some m ∧ d.owner m = some p

theorem uniquePrimary {d p a b} (ha : Bound d p a) (hb : Bound d p b) : a = b :=
  Option.some.inj (ha.2.1.symm.trans hb.2.1)

theorem uniqueOwner {d p q a} (hp : Bound d p a) (hq : Bound d q a) : p = q :=
  Option.some.inj (hp.2.2.symm.trans hq.2.2)

theorem rename (d : Directory) (f : Mailbox → String) (p m) :
    Bound {d with address := f} p m ↔ Bound d p m := Iff.rfl

inductive Scope where
  | readMail | sendMail | calendar | contacts | files
  deriving DecidableEq

structure Connection where
  actor : Principal
  account : Mailbox
  revision : Nat
  expires : Nat
  scopes : List Scope

def CanUse (d : Directory) (p : Principal) (c : Connection) (now : Nat) (s : Scope) : Prop :=
  Bound d p c.account ∧ c.actor = p ∧ c.revision = d.revision p ∧
  now < c.expires ∧ s ∈ c.scopes

theorem isolation {d p c t s} (h : CanUse d p c t s) :
    c.actor.tenant = p.tenant ∧ c.actor.issuer = p.issuer ∧ c.actor.sub = p.sub ∧
    c.account.instanceRef = p.instanceRef := by
  rw [h.2.1]
  exact ⟨rfl, rfl, rfl, h.1.1.symm⟩

def revoke (d : Directory) (p : Principal) : Directory :=
  { d with revision := fun q => if q = p then d.revision q + 1 else d.revision q }

theorem revoked {d p c t s} (h : CanUse d p c t s) (later : Nat) (other : Scope) :
    ¬ CanUse (revoke d p) p c later other := by
  intro h'
  have bad := h'.2.2.1
  simp [revoke, h.2.2.1] at bad

theorem revokePreservesOwnership (d : Directory) (p q m) :
    Bound (revoke d p) q m ↔ Bound d q m := Iff.rfl

theorem noScopeEscalation {d p c t s} (h : CanUse d p c t s) : s ∈ c.scopes :=
  h.2.2.2.2

-- An assignment requires an authenticated administrator, a trusted instance
-- and exact readback from the two independent providers.
structure Receipt where
  userId : String
  mailboxRef : String
  email : String
  bound : Bool
  verified : Bool
  deriving Lean.FromJson

def Accept (admin : Bool) (p : Principal) (m : Mailbox) (r : Receipt)
    (providerEmail : String) : Prop :=
  admin = true ∧ p.instanceRef = m.instanceRef ∧ r.userId = p.sub ∧
  r.mailboxRef = m.accountId ∧ r.email = providerEmail ∧ r.bound = true ∧
  r.verified = true ∧ p.sub ≠ "" ∧ m.accountId ≠ "" ∧ providerEmail ≠ ""

instance (a p m r e) : Decidable (Accept a p m r e) := by
  unfold Accept
  infer_instance

private def assign (d : Directory) (p : Principal) (m : Mailbox) (r : Receipt) : Directory :=
  { d with
    primary := fun q => if q = p then some m else d.primary q
    owner := fun a => if a = m then some p else d.owner a
    address := fun a => if a = m then r.email else d.address a }

def enroll (d : Directory) (admin : Bool) (p : Principal) (m : Mailbox)
    (r : Receipt) (email : String) : Option Directory :=
  if Accept admin p m r email ∧
     (d.primary p = none ∨ d.primary p = some m) ∧
     (d.owner m = none ∨ d.owner m = some p)
  then some (assign d p m r) else none

theorem enrolled {d a p m r e d'} (h : enroll d a p m r e = some d') :
    Accept a p m r e ∧ Bound d' p m ∧
    (d.primary p = none ∨ d.primary p = some m) ∧
    (d.owner m = none ∨ d.owner m = some p) := by
  unfold enroll at h
  split at h
  · next cond =>
    cases h
    exact ⟨cond.1, ⟨cond.1.2.1, by simp [assign], by simp [assign]⟩, cond.2⟩
  · contradiction

theorem preserveOther {d a p m r e d'} (h : enroll d a p m r e = some d')
    {q b} (old : Bound d q b) (other : p ≠ q) : Bound d' q b := by
  have diff : b ≠ m := by
    intro eq
    subst b
    rcases (enrolled h).2.2.2 with empty | same
    · rw [old.2.2] at empty
      contradiction
    · exact other (Option.some.inj (same.symm.trans old.2.2))
  unfold enroll at h
  split at h
  · cases h
    simpa [Bound, assign, Ne.symm other, diff] using old
  · contradiction

-- The access decision additionally requires a separately issued connection.
theorem noAccessFromAssignment {d a p m r e d'} (h : enroll d a p m r e = some d')
    {c : Connection} {s} (absent : s ∉ c.scopes) (t) :
    Bound d' p m ∧ ¬ CanUse d' p c t s :=
  ⟨(enrolled h).2.1, fun ok => absent (noScopeEscalation ok)⟩

theorem replay {d a p m r e d'} (h : enroll d a p m r e = some d') :
    enroll d' a p m r e = some d' := by
  have ok := (enrolled h).1
  unfold enroll at h
  split at h
  · cases h
    have eq : assign (assign d p m r) p m r = assign d p m r := by
      unfold assign
      congr 1 <;> funext x <;> split <;> simp_all
    unfold enroll
    rw [if_pos ⟨ok, Or.inr (by simp [assign]), Or.inr (by simp [assign])⟩, eq]
  · contradiction

private def initial : Directory :=
  ⟨fun _ => none, fun _ => none, fun _ => "", fun _ => 0⟩
private def courier : Principal :=
  ⟨"https://id.example.test", "062cb4e0-f1fb-4ccc-ad1c-5b4bdcb8bed5", "re8ch", "atlantic"⟩
private def box : Mailbox := ⟨"atlantic", "m"⟩
private def exampleCheck : Except String Unit := do
  -- The five fields returned by bindManagedUserEmail, with synthetic values.
  let receipt ← Lean.fromJson? (α := Receipt) (← Lean.Json.parse
    r#"{"userId":"062cb4e0-f1fb-4ccc-ad1c-5b4bdcb8bed5","mailboxRef":"m","email":"courier@example.test","verified":true,"bound":true}"#)
  let email := "courier@example.test"
  let some d := enroll initial true courier box receipt email | throw "valid receipt rejected"
  if (enroll initial false courier box receipt email).isSome ||
     (enroll initial true courier { box with instanceRef := "other" } receipt email).isSome ||
     (enroll initial true courier box { receipt with verified := false } email).isSome ||
     (enroll initial true courier box receipt "other@example.test").isSome ||
     (enroll d true { courier with tenant := "other" } box receipt email).isSome ||
     (enroll d true courier { box with accountId := "b" } { receipt with mailboxRef := "b" } email).isSome
  then throw "invalid assignment accepted"

end Stalwart

def main : IO Unit := do
  match Stalwart.exampleCheck with
  | .ok _ => pure ()
  | .error msg => throw (IO.userError msg)
