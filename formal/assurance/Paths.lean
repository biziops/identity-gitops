import Lean
import Delegation

open Delegation.Chain
deriving instance Lean.ToJson for Hop

def main : IO Unit := do
  let a : Hop := ⟨"root", "team", "resource", 10, true, ["read", "write"]⟩
  let b : Hop := ⟨"team", "agent", "resource", 8, true, ["read"]⟩
  let paths := [[], [a], [b], [a,b], [a,{b with enabled := false}],
    [{a with enabled := false},b], [a,{b with issuer := "other"}],
    [a,{b with scope := "other"}], [a,{b with subject := "root"},a,b],
    [a,{b with subject := "team"},b], [a,b,{b with issuer := "agent", subject := "leaf"}]]
  for path in paths do
    for now in [0,7,8,10] do
      for target in ["team","agent","leaf"] do
        for op in ["read","write","pay"] do
          let accepted := evaluate "root" target "resource" op now path
          IO.println (Lean.Json.mkObj [("path", Lean.toJson path), ("now", Lean.toJson now),
            ("target", Lean.toJson target), ("op", Lean.toJson op),
            ("accepted", Lean.toJson accepted)]).compress
