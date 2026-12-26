import Delegation

open Delegation

-- Harbor 2.15.1 GET and DELETE share an artifact path but have distinct operation IDs.
private def artifact : NativeAPI where
  Request := String × String
  Response := fun r => if r.1 = "getArtifact" then String else Unit
  operation := Prod.fst
  scope := Prod.snd

private def provider : Grant :=
  ⟨"project/repo@digest", "provider", 10, true, fun _ => True⟩

private def reader := narrow provider 8 (· = "getArtifact")

example (run : (r : artifact.Request) → artifact.Response r) :
    artifact.share reader 7 "provider" run
      ⟨("getArtifact", provider.scope), by simp [permits, reader, narrow, provider, artifact] <;> decide⟩ =
    run ("getArtifact", provider.scope) := rfl

example : ¬ permits reader 7 provider.scope "provider" "deleteArtifact" := by
  simp [permits, reader, narrow]

example : ¬ permits reader 7 "other/repo@digest" "provider" "getArtifact" := by
  simp [permits, reader, narrow, provider]

example : ¬ permits reader 8 provider.scope "provider" "getArtifact" := by
  simp [permits, reader, narrow, provider] <;> decide

example : ¬ permits reader 7 provider.scope "other" "getArtifact" := by
  simp [permits, reader, narrow, provider]
