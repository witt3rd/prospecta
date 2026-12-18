module

public import LeanJson.Value
public import VbmLlm.Wire
public import VbmLlm.Finish
public import VbmLlm.Usage
public import VbmLlm.OpenAI.Response
public import VbmLlm.OpenAI.Turn
public import VbmLlm.Context
public import VbmLlm.Error
import VbmLlmProofs.Wire
import VbmLlmProofs.Finish
import VbmLlmProofs.Usage
import VbmLlmProofs.Turn
import VbmLlmProofs.Context

/-! # Non-vacuity witnesses for core `VbmLlmProofs` modules

Concrete `example`s showing the hypotheses of the conditional theorems in
`Wire`, `Finish`, `Usage`, `Turn`, `Context`, and `ErrorClass` are satisfiable:
* `VbmLlmProofs.Wire`: `lookup_absent`, `get_nonobj`, `natOf_neg`, `natOf_frac`, `natOf_exp`, `nat?_nonnum`
* `VbmLlmProofs.Finish`: `ofOpenAI_unknown`, `ofOpenAI_truncated_iff`, `ofOpenRouter_other`
* `VbmLlmProofs.Usage`: `tokens_ok_iff`, `openai_input_eq_prompt`, `openai_cached_exceeds_refused`, `openai_reasoning_exceeds_refused`
* `VbmLlmProofs.Turn`: `feed_sound`, `close_calls`, `pair_prefix_stable`, `render_prefix_stable`
* `VbmLlmProofs.Context`: `prefix_state_stable`, `bytes_le`
* `VbmLlm.ErrorClass`: `ofStatus_server`, `ofStatus_overflow_iff`
-/

namespace VbmLlmProofs

open VbmLlm LeanJson

@[expose] public section

/-! ### Wire witnesses -/

/-- Witness: `lookup_absent` hypothesis (`∀ p ∈ ms, p.1 ≠ k`) holds and yields `.null`. -/
example :
    let ms : List (String × Value) := [("a", .str "x")]
    (∀ p ∈ ms, p.1 ≠ "b") ∧ lookup ms "b" = .null := by
  dsimp only
  have h : ∀ p ∈ [("a", Value.str "x")], p.1 ≠ "b" := by decide
  exact ⟨h, lookup_absent h⟩

/-- Witness: `get_nonobj` and `nat?_nonnum` hypotheses hold on `.str "hi"`. -/
example :
    let v : Value := .str "hi"
    (∀ ms, v ≠ .obj ms) ∧ (∀ n, v ≠ .num n) ∧ get v "k" = .null ∧ nat? v = none := by
  dsimp only
  have ho : ∀ ms, Value.str "hi" ≠ .obj ms := fun _ h => by cases h
  have hn : ∀ n, Value.str "hi" ≠ .num n := fun _ h => by cases h
  exact ⟨ho, hn, get_nonobj ho "k", nat?_nonnum hn⟩

/-- Witness: `natOf_neg`, `natOf_frac`, and `natOf_exp` hypotheses hold and refuse. -/
example :
    let nNeg : Number := ⟨true, .zero, none, none⟩
    let nFrac : Number := ⟨false, .zero, some (0, []), none⟩
    let nExp : Number := ⟨false, .zero, none, some (false, 1, [])⟩
    nNeg.neg = true ∧ natOf nNeg = none ∧
    nFrac.frac = some (0, []) ∧ natOf nFrac = none ∧
    nExp.exp = some (false, 1, []) ∧ natOf nExp = none := by
  dsimp only
  exact ⟨rfl, natOf_neg _ rfl, rfl, natOf_frac _ _ rfl, rfl, natOf_exp _ _ rfl⟩

/-! ### Finish witnesses -/

/-- Witness: `FinishClass.ofOpenAI_unknown` and `FinishClass.ofOpenRouter_other` hypotheses hold on `"custom"`. -/
example :
    let s := "custom"
    (s ≠ "stop" ∧ s ≠ "length" ∧ s ≠ "tool_calls" ∧ s ≠ "function_call" ∧ s ≠ "content_filter") ∧
    FinishClass.ofOpenAI s = .unknown ∧
    FinishClass.ofOpenAI "length" = .truncated ∧
    FinishClass.ofOpenRouter s = FinishClass.ofOpenAI s := by
  dsimp only
  have h : "custom" ≠ "stop" ∧ "custom" ≠ "length" ∧ "custom" ≠ "tool_calls" ∧
      "custom" ≠ "function_call" ∧ "custom" ≠ "content_filter" := by decide
  exact ⟨h, FinishClass.ofOpenAI_unknown "custom" h, rfl, rfl⟩

/-! ### Usage witnesses -/

/-- Witness: `tokens_ok_iff` and `openai_input_eq_prompt` / `openai_total` on valid OpenAI usage. -/
example :
    let u : OpenAI.Usage := ⟨some 10, some 4, some 14, some 3, some 1, none⟩
    let t : Tokens := ⟨7, 3, 0, 4, 1⟩
    u.tokens = .ok t ∧ t.input = 10 ∧ t.total = 14 := by
  dsimp only
  have h : OpenAI.Usage.tokens ⟨some 10, some 4, some 14, some 3, some 1, none⟩ = .ok ⟨7, 3, 0, 4, 1⟩ := by
    rw [OpenAI.tokens_ok_iff]
    decide
  exact ⟨h, OpenAI.openai_input_eq_prompt _ _ h, OpenAI.openai_total _ _ h⟩

/-- Witness: `openai_cached_exceeds_refused` and `openai_reasoning_exceeds_refused` hypotheses hold and refuse. -/
example :
    let uCached : OpenAI.Usage := ⟨some 2, some 5, some 7, some 3, none, none⟩
    let uReason : OpenAI.Usage := ⟨some 5, some 2, some 7, none, some 4, none⟩
    uCached.promptTokens.getD 0 < uCached.cachedTokens.getD 0 ∧
    uReason.completionTokens.getD 0 < uReason.reasoningTokens.getD 0 ∧
    (∀ t, uCached.tokens ≠ .ok t) ∧
    (∀ t, uReason.tokens ≠ .ok t) := by
  dsimp only
  have hc : (⟨some 2, some 5, some 7, some 3, none, none⟩ : OpenAI.Usage).promptTokens.getD 0 <
      (⟨some 2, some 5, some 7, some 3, none, none⟩ : OpenAI.Usage).cachedTokens.getD 0 := by decide
  have hr : (⟨some 5, some 2, some 7, none, some 4, none⟩ : OpenAI.Usage).completionTokens.getD 0 <
      (⟨some 5, some 2, some 7, none, some 4, none⟩ : OpenAI.Usage).reasoningTokens.getD 0 := by decide
  exact ⟨hc, hr, fun t => OpenAI.openai_cached_exceeds_refused _ t hc,
    fun t => OpenAI.openai_reasoning_exceeds_refused _ t hr⟩

/-! ### Turn witnesses -/

/-- Witness: `pair_prefix_stable` and `render_prefix_stable` hypotheses (`Entry.IsAssistant`) hold
and preserve the prefix of an open conversation. -/
example :
    let xs : List Entry := [.text .user "hi"]
    let a : Entry := .text .assistant "ok"
    let cs : List Entry := [.result "c1" "done"]
    let p : OpenAI.RenderPolicy := { placeholder := "[none]", orphan := id }
    a.IsAssistant ∧
    pair xs <+: pair (xs ++ a :: cs) ∧
    OpenAI.render p xs <+: OpenAI.render p (xs ++ a :: cs) := by
  dsimp only
  have ha : Entry.IsAssistant (.text .assistant "ok") := rfl
  exact ⟨ha, pair_prefix_stable _ _ ha _, OpenAI.render_prefix_stable _ _ _ ha _⟩

/-- Witness: `feed_sound` and `close_calls` hypotheses (`Open.Sound`) hold for a kept text entry. -/
example :
    let k : OpenAI.ToolCall := { id := "c1", name := "fn", arguments := "{}" }
    let o : Open := { content := none, calls := [k], got := [(k.id, "done")], kept := [.text .user "hi"] }
    o.Sound ∧ o.close.filterMap Seg.calls = [(none, [k])] := by
  dsimp only
  have hs : Open.Sound ⟨none, [{ id := "c1", name := "fn", arguments := "{}" }], [("c1", "done")], [.text .user "hi"]⟩ := by
    intro x hx
    simp only [List.mem_singleton] at hx
    subst hx
    rfl
  exact ⟨hs, close_calls _ hs⟩

/-! ### Context & ErrorClass witnesses -/

/-- Witness: `prefix_state_stable` and `bytes_le` hypotheses hold on concrete `OneAction` contexts. -/
example :
    let p : OpenAI.RenderPolicy := { placeholder := "[none]", orphan := id }
    let c : OneAction := { sys := "sys", state := "st", obs := "ob1", tail := some "tl" }
    let d : OneAction := { sys := "sys", state := "st", obs := "ob2", tail := none }
    c.sys = d.sys ∧ c.state = d.state ∧
    (c.messages p).take 2 = (d.messages p).take 2 ∧
    c.sys.utf8ByteSize ≤ 10 ∧ c.state.utf8ByteSize ≤ 10 ∧
    c.obs.utf8ByteSize ≤ 10 ∧ c.tailBytes ≤ 10 ∧
    promptBytes (c.messages p) ≤ OneAction.cost4 10 10 10 10 := by
  dsimp only
  have h1 : (10 : Nat) ≥ "sys".utf8ByteSize := by decide
  have h2 : (10 : Nat) ≥ "st".utf8ByteSize := by decide
  have h3 : (10 : Nat) ≥ "ob1".utf8ByteSize := by decide
  have h4 : (10 : Nat) ≥ (OneAction.mk "sys" "st" "ob1" (some "tl")).tailBytes := by decide
  exact ⟨rfl, rfl, prefix_state_stable _ _ _ rfl rfl, h1, h2, h3, h4, bytes_le _ _ 10 10 10 10 h1 h2 h3 h4⟩

/-- Witness: `ErrorClass.ofStatus` handles server overload (`503`) and client overflow (`400`, `true`). -/
example :
    ErrorClass.ofStatus 503 false = .overloaded ∧
    ErrorClass.ofStatus 400 true = .overflow := by
  decide

end

end VbmLlmProofs
