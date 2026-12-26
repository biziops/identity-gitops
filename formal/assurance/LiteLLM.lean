import Lean.Data.Json

namespace Gateway

-- Opaque references from the verified issuer and the independent consumer.
structure Binding where
  issuer : String
  tenant : String
  subject : String
  runtime : String
  team : String
  authorization : String
  deriving DecidableEq, Lean.FromJson

structure Grant where
  owner : Binding
  models : List String
  ceiling : Nat
  spent : Nat
  ends : Nat
  deriving Lean.FromJson

def Within (child parent : Grant) : Prop :=
  child.owner = parent.owner ∧ child.ceiling ≤ parent.ceiling ∧
  parent.spent ≤ child.spent ∧ child.ends ≤ parent.ends ∧
  child.models.all (fun m => parent.models.contains m) = true

instance (a b : Grant) : Decidable (Within a b) := by unfold Within; infer_instance

theorem transitive {a b c : Grant} (h : Within a b) (k : Within b c) : Within a c := by
  refine ⟨h.1.trans k.1, Nat.le_trans h.2.1 k.2.1, Nat.le_trans k.2.2.1 h.2.2.1,
    Nat.le_trans h.2.2.2.1 k.2.2.2.1, List.all_eq_true.mpr ?_⟩
  intro m hm
  exact List.all_eq_true.mp k.2.2.2.2 m (by simpa using List.all_eq_true.mp h.2.2.2.2 m hm)

structure Evidence where
  authority : Grant
  prior : Grant
  current : Grant
  sessionEnds : Nat
  sessionVersion : Nat
  previousVersion : Nat
  active : Bool
  sessionOwner : Binding
  sessionStarted : Nat
  caller : Binding
  visible : List String
  model : String
  status : String
  usageTokens : Nat
  observed : Nat
  deriving Lean.FromJson

-- Compare durable grants separately from replaceable short session leases.
def accepts (now : Nat) (e : Evidence) : Bool :=
  let g := e.current
  let b := g.owner
  decide (Within e.prior e.authority) && (decide (Within g e.prior) && (
  [b.issuer,b.tenant,b.subject,b.runtime,b.team,b.authorization,e.model].all
    (fun s => !s.trim.isEmpty) &&
  e.active && decide (e.sessionOwner = b) && e.sessionStarted ≤ e.observed &&
  decide (e.caller = b) && e.previousVersion < e.sessionVersion &&
  now < e.sessionEnds && e.sessionEnds ≤ g.ends && g.spent < g.ceiling &&
  e.visible.all (fun m => g.models.contains m) && e.visible.contains e.model &&
  e.status == "completed" && e.usageTokens > 0 &&
  e.observed ≤ now && now ≤ e.observed + 300))

theorem bounded {now : Nat} {e : Evidence} (ok : accepts now e) :
    Within e.current e.authority := by
  simp only [accepts, Bool.and_eq_true, decide_eq_true_eq] at ok
  exact transitive ok.2.1 ok.1

private def examples : Bool :=
  let b : Binding := ⟨"issuer","tenant","sub","guest","team","grant"⟩
  let g : Grant := ⟨b,["a","b"],500,10,900⟩
  let e : Evidence := ⟨g,g,{g with models := ["a"]},800,2,1,true,b,480,b,["a"],"a","completed",2,490⟩
  accepts 500 e && [
    {e with caller := {b with team := "other"}},
    {e with caller := {b with subject := "other"}},
    {e with prior := {g with models := ["b"]}},
    {e with visible := ["a","b"]},
    {e with current := {g with spent := 9}},
    {e with current := {g with spent := 500}},
    {e with current := {g with ceiling := 501}},
    {e with sessionVersion := 1}, {e with sessionEnds := 500},
    {e with sessionEnds := 901}, {e with observed := 100},
    {e with sessionOwner := {b with runtime := "other"}},
    {e with sessionStarted := 491}, {e with active := false}, {e with usageTokens := 0}
  ].all (fun x => !(accepts 500 x))

end Gateway

def main (args : List String) : IO UInt32 := do
  if args.isEmpty then return if Gateway.examples then 0 else 1
  let [stamp] := args | return 1
  let some now := stamp.toNat? | return 1
  let raw ← (← IO.getStdin).getLine
  let .ok json := Lean.Json.parse raw | return 1
  let .ok e := Lean.fromJson? (α := Gateway.Evidence) json | return 1
  if !Gateway.accepts now e then return 1
  IO.println "accepted"
  return 0
