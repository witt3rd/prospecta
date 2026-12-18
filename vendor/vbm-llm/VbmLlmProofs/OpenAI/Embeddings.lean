module
public import VbmLlm.OpenAI.Embeddings
import VbmLlmProofs.OpenAI.Request

namespace VbmLlm.OpenAI.Embeddings
public section
open LeanJson

theorem wireModel_default (s : String) : wireModel s = s := by simp [wireModel]

theorem request_fields (r : Request) :
    get r.encode "model" = .str r.model ∧
    get r.encode "input" = .arr (r.inputs.map Value.str) ∧
    nat? (get r.encode "dimensions") = some r.dimensions ∧
    get r.encode "encoding_format" = .str "float" := by
  simp [Request.encode, get, lookup, go, nat?, natOf_natNumber]

theorem validate_ok_iff (r : Request) (xs ys : List Row) :
    validate r xs = .ok ys ↔ xs = ys ∧ xs.map Prod.fst = List.range r.inputs.length ∧
      ∀ x ∈ xs, x.2.length = r.dimensions := by
  unfold validate
  have h : (xs.all (fun x => x.2.length == r.dimensions)) = true ↔
      ∀ x ∈ xs, x.2.length = r.dimensions := by simp
  split
  · rename_i hi
    split
    · rename_i hw
      exact ⟨fun e => ⟨Except.ok.inj e, hi, h.mp hw⟩, fun e => congrArg Except.ok e.1⟩
    · rename_i hw
      exact ⟨by intro e; contradiction, fun e => False.elim (hw (h.mpr e.2.2))⟩
  · rename_i hi
    exact ⟨by intro e; contradiction, fun e => False.elim (hi e.2.1)⟩

theorem decode_ok_iff (r : Request) (v : Value) (ys : List Row) :
    decode r v = .ok ys ↔ (∃ xs, rows v = .ok xs ∧ ordered xs = ys) ∧
      ys.map Prod.fst = List.range r.inputs.length ∧ ∀ x ∈ ys, x.2.length = r.dimensions := by
  unfold decode
  cases h : rows v with
  | error f => simp
  | ok xs =>
    simp only [validate_ok_iff, Except.ok.injEq, exists_eq_left']
    by_cases he : ordered xs = ys <;> simp [he]

theorem wrong_width (r : Request) (xs : List Row)
    (hi : xs.map Prod.fst = List.range r.inputs.length)
    (hw : ∃ x ∈ xs, x.2.length ≠ r.dimensions) :
    validate r xs = .error ⟨[.key "data"], .unsupported "embedding width"⟩ := by
  simp [validate, hi]
  simpa using hw

theorem wrong_indices (r : Request) (xs : List Row)
    (h : xs.map Prod.fst ≠ List.range r.inputs.length) :
    validate r xs = .error ⟨[.key "data"], .unsupported "embedding indices"⟩ := by
  simp [validate, h]

private def sample : Request := ⟨"m", ["a"], 1, by decide, by decide, by decide, by decide⟩
example : validate sample [] = .error ⟨[.key "data"], .unsupported "embedding indices"⟩ := by rfl
example : validate sample [(0, [])] = .error ⟨[.key "data"], .unsupported "embedding width"⟩ := by rfl
example : validate sample [(0, [natNumber 1])] = .ok [(0, [natNumber 1])] := by rfl
end
end VbmLlm.OpenAI.Embeddings
