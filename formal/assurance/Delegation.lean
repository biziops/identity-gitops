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
