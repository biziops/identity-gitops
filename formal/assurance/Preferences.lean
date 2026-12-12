/- Observation boundary for the typed preference template. Membership uses one
   key, while list visibility depends on the entire enabled key set. The
   capabilities response is always checked live and is outside this frame. -/
namespace Preferences
inductive Kind where | theme | locale deriving DecidableEq
abbrev Catalog := Kind → List String

def enabled (c : Catalog) (k : Kind) : Bool := !(c k).isEmpty
def accepts (c : Catalog) (k : Kind) (value : String) : Bool := (c k).contains value
def replaceTheme (c : Catalog) (values : List String) : Catalog
  | .theme => values
  | .locale => c .locale

theorem localeFrame (c : Catalog) (values : List String)
    (present : enabled c .theme = true) (nonempty : values.isEmpty = false) :
    (∀ s, accepts (replaceTheme c values) .locale s = accepts c .locale s) ∧
    (∀ k, enabled (replaceTheme c values) k = enabled c k) := by
  constructor
  · intro s; rfl
  · intro k
    cases k with
    | locale => rfl
    | theme => rw [present]; simp [enabled, replaceTheme, nonempty]

theorem contrastNew :
    accepts (replaceTheme (fun _ => ["light", "dark", "system"])
      ["high-contrast", "light", "dark", "system"]) .theme "high-contrast" = true ∧
    accepts (fun _ => ["light", "dark", "system"]) .theme "high-contrast" = false := by decide
end Preferences
