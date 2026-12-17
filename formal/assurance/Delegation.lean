namespace Delegation

structure Grant where
  scope : String
  issuer : String
  expires : Nat
  enabled : Bool
  allows : String → Prop

def permits (g : Grant) (t : Nat) (scope issuer op : String) : Prop :=
  g.enabled = true ∧ t < g.expires ∧ scope = g.scope ∧ issuer = g.issuer ∧ g.allows op

def narrow (g : Grant) (untilTime : Nat) (ops : String → Prop) : Grant :=
  { g with expires := min g.expires untilTime, allows := fun op => g.allows op ∧ ops op }

theorem noAmplification (g : Grant) (u t : Nat) (ops : String → Prop) (s i op : String)
    (h : permits (narrow g u ops) t s i op) : permits g t s i op := by
  exact ⟨h.1, Nat.lt_of_lt_of_le h.2.1 (Nat.min_le_left _ _), h.2.2.1,
    h.2.2.2.1, h.2.2.2.2.1⟩

theorem revoked (g : Grant) (t : Nat) (s i op : String) :
    ¬ permits {g with enabled := false} t s i op := by simp [permits]

/-- The provider resolves a native request before delegation. Its operation ID
and canonical resource scope must come from that same request. -/
structure NativeAPI where
  Request : Type
  Response : Request → Type
  operation : Request → String
  scope : Request → String

namespace NativeAPI

variable (api : NativeAPI) (g : Grant) (t : Nat) (issuer : String)

def Shared := { r : api.Request // permits g t (api.scope r) issuer (api.operation r) }

/-- Restrict the domain of the provider function, preserving its dependent result. -/
def share (run : (r : api.Request) → api.Response r)
    (r : api.Shared g t issuer) : api.Response r.val := run r.val

theorem inherited (untilTime : Nat) (ops : String → Prop)
    (r : api.Shared (narrow g untilTime ops) t issuer) :
    permits g t (api.scope r.val) issuer (api.operation r.val) ∧ ops (api.operation r.val) :=
  ⟨noAmplification g untilTime t ops _ _ _ r.property, r.property.2.2.2.2.2⟩

theorem wrongResource (r : api.Request) (h : api.scope r ≠ g.scope) :
    ¬ permits g t (api.scope r) issuer (api.operation r) :=
  fun p => h p.2.2.1

end NativeAPI

end Delegation

namespace Delegation.Chain

structure Hop where
  issuer : String
  subject : String
  scope : String
  expires : Nat
  enabled : Bool
  operations : List String

def Hop.grant (h : Hop) : Grant :=
  ⟨h.scope, h.issuer, h.expires, h.enabled, fun op => op ∈ h.operations⟩

def linked (target : String) (seen : List String) (current : String) : List Hop → Bool
  | [] => current == target
  | h :: rest => h.issuer == current && !(current :: seen).contains h.subject &&
      linked target (current :: seen) h.subject rest

/-- The provider supplies a trusted root and a resolved path in canonical scope. -/
def evaluate (root target scope op : String) (now : Nat) (path : List Hop) : Bool :=
  !path.isEmpty && linked target [] root path &&
    path.all fun h => h.enabled && decide (now < h.expires) &&
      scope == h.scope && h.operations.contains op

theorem everyHop {root target scope op : String} {now : Nat} {path : List Hop}
    (accepted : evaluate root target scope op now path = true)
    (h : Hop) (member : h ∈ path) : permits h.grant now scope h.issuer op := by
  simp only [evaluate, Bool.and_eq_true, List.all_eq_true] at accepted
  have ok := accepted.2 h member
  simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq, List.contains_iff_mem] at ok
  exact ⟨ok.1.1.1, ok.1.1.2, ok.1.2, rfl, ok.2⟩

private def first : Hop := ⟨"root", "team", "resource", 10, true, ["read"]⟩
private def last : Hop := { first with issuer := "team", subject := "agent" }
private def checkPath := evaluate "root" "agent" "resource" "read" 5
#guard checkPath [first, last]
#guard !checkPath []
#guard !checkPath [last]
#guard !checkPath [first]
#guard !checkPath [first, { last with subject := "root" }, first, last]
#guard !checkPath [{ first with enabled := false }, last]
#guard !checkPath [first, { last with expires := 5 }]
#guard !checkPath [first, { last with scope := "other" }]
#guard !checkPath [{ first with operations := ["write"] }, last]

end Delegation.Chain
