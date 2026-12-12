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

end Delegation
