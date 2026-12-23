module
public import ProspectaSpec.Engine.Commands
import ProspectaSpec.DocsStore.WriteProofs

namespace ProspectaSpec.Engine.Banks
open ProfilePolicy
public section

/- `prospecta/memory.py:Memory.create_bank` at 36cc3ca: "A bank that exists is never changed".
   Scope: the dimension-check continuation, including the concurrent insert
   loser. Assume libpq returned the one canonical decimal dimension. No
   continuation (including DDL) can run in the mismatched branch. -/
theorem mismatch_stops (bank : String) (expected actual : Nat) (next : Program)
    (h : actual ≠ expected) :
    checkDimension bank expected actual next =
      .done (failure s!"Bank '{bank}' exists with embedding_dim={actual}, refusing to recreate with embedding_dim={expected}" 409) := by
  simp [checkDimension, h]

example (next : Program) : checkDimension "trial" 3 3 next = next := rfl

/-- `ProfilePolicy.ValidationError.livedExperienceAutoRetire`:
    "lived_experience banks cannot enable auto_retire". A profile-only
    update must not import a true override from the previous profile. -/
theorem inherited_auto_retire_rejected (bank : String) (old : BankProfile) (cfg : ProfileConfig)
    (h : cfg.autoRetire = some true) :
    resolve ⟨bank, some .livedExperience, none⟩ old cfg = .error .livedExperienceAutoRetire := by
  simp [resolve, validateProfileConfig, h, show (BankProfile.livedExperience == .livedExperience) = true from rfl]
  rfl

example : resolve ⟨"trial", some .livedExperience, none⟩ .taskDomain { autoRetire := some true }
    = .error .livedExperienceAutoRetire := by rfl
example : resolve ⟨"trial", some .livedExperience, some {}⟩ .taskDomain { autoRetire := some true }
    = .ok (.livedExperience, {}) := by rfl

-- Explicit caller dimensions bypass probing, even without a provider.
theorem explicit_no_probe (env : Environment) (n : Nat) (h : 0 < n) (next : Nat → Program) :
    withDimension env (some n) "unavailable" next = next n := by simp [withDimension, h]

end
end ProspectaSpec.Engine.Banks

namespace ProspectaSpec.Engine
public section

-- native/ep_retain_db.c at c3f3914: `eres.count != chunk_count` and
-- `eres.dims != input->expected_dim` refuse a write. These laws start at the
-- effect receipt, assuming truthful count/width from the provider adapter.
theorem incomplete_batch (count width actual : Nat) (success : Bool) (rows : Array Row)
    (h : rows.size ≠ count) : batch count width actual success rows = none := by
  simp [batch, h, guard]

theorem wrong_width (count width actual : Nat) (success : Bool) (rows : Array Row)
    (specified : width ≠ 0) (h : actual ≠ width) : batch count width actual success rows = none := by
  simp [batch, specified, h, guard]

example : batch 1 2 2 true #[#[some "[1,0]"]] = some ["[1,0]"] := by rfl
example : batch 1 2 3 true #[#[some "[1,0,0]"]] = none := by rfl
example : batch 2 2 2 true #[#[some "[1,0]"]] = none := by rfl

-- `ep_retain.c:execute_retain_flow` at c3f3914: embedding failure must
-- ROLLBACK. The engine cannot issue even the first chunk insert or resume
-- a success continuation on this branch. Host rollback is tested separately.
theorem missing_vectors_rollback (note : Notes.IndexInput) (id : String)
    (chunks : List ChunkerRegistry.ParagraphChunk) (next : Program) :
    Notes.insertChunks note id chunks closeTransaction next none =
      .sql "ROLLBACK" [] (fun _ => .done (failure "embedding failed" 503)) := by rfl

-- `ep_lookup.c:prospecta_ep_handle_lookup` at c3f3914: a denied profile
-- returns 403 before stage 1. The only permitted effect here is closing
-- the read transaction, not an embedding call or a memory_items query.
theorem denied_closes_only (r : Search.Request) (profile config : String) (dim : Nat)
    (next : Search.Request → Nat → Program)
    (deny : FFI.ProfilePolicy.recallAllowed profile config = false) :
    ∃ msg, Search.authorize r profile config dim next = Search.stop .denied msg := by
  simp [Search.authorize, deny]
  exact ⟨_, rfl⟩

-- native/ep_lookup.c:handle_doc_put at 4d5c00e: a revision conflict
-- takes the rollback branch. After the lock/read, no DML or embedding
-- may be requested for a stale expected revision, regardless of content.
theorem stale_revision_rolls_back (c : Documents.Context) (width actual expected : Nat)
    (id hash text : String) (cas : VbmLlm.nat? (VbmLlm.get c.fields "expected_rev") = some expected)
    (stale : expected ≠ actual) :
    Documents.choose c width actual id hash text =
      .sql "ROLLBACK" [] (fun _ => .done (ok ((FFI.DocWrite.conflict c.bank c.source c.retention expected actual).setObjVal! "outcome" (.str "conflict")))) := by
  simp only [Documents.choose, cas, DocsStore.Write.mismatch_has_no_effects _ _ _ _ _ _ _ _ stale]
  rfl

-- `prospecta/memory.py:Memory.dream`: "When dry_run=True (default)"
-- rolls back. At the snapshot boundary the only effect is rollback, even
-- if the supplied plan contains actions that would otherwise write.
theorem dream_preview_rolls_back (s : Dreaming.Snapshot) (g : Dream.Authority.Grants)
    (dry : s.request.dry = true) :
    Dreaming.execute s g = .sql "ROLLBACK" [] (Dreaming.publish s s.report) := by
  simp [Dreaming.execute, dry]

-- `FFI.Dream.finish`: "Never return a partial success after a missing receipt."
-- A rejected receipt list cannot issue COMMIT, regardless of prior effects.
theorem invalid_receipts_abort (s : Dreaming.Snapshot) (ids : List String) (msg : String)
    (bad : FFI.Dream.finish s.report ids.reverse = .error msg) :
    Dreaming.complete s ids = .sql "ROLLBACK" [] (fun _ => .done (failure msg)) := by
  simp only [Dreaming.complete, bad]
  rfl

-- skills/search-and-ask/SKILL.md, Stage 3: "ONE broadened retry" drops
-- the date window. It does not relax visibility or supersession filters.
theorem broaden_preserves_scope (r : Search.Request) :
    (Search.broaden r).bank = r.bank ∧ (Search.broaden r).scope = r.scope ∧
    (Search.broaden r).excluded = r.excluded ∧ (Search.broaden r).superseded = r.superseded ∧
    (Search.broaden r).lo = none ∧ (Search.broaden r).hi = none ∧
    (Search.broaden r).depth = some .deep ∧ (Search.broaden r).limit = 2 * r.limit := by
  simp [Search.broaden]

private theorem every_decoded {α β : Type} (f : α → Option β) (xs : List α) (ys : List β)
    (ok : xs.mapM f = some ys) (y : β) (member : y ∈ ys) : ∃ x, f x = some y := by
  induction xs generalizing ys with
  | nil => simp at ok; subst ys; contradiction
  | cons x xs ih =>
    rw [List.mapM_cons] at ok
    obtain ⟨v, hv, rest⟩ := Option.bind_eq_some_iff.mp ok
    obtain ⟨vs, hvs, eq⟩ := Option.bind_eq_some_iff.mp rest
    change some (v :: vs) = some ys at eq
    cases Option.some.inj eq
    rcases List.mem_cons.mp member with h | h
    · exact ⟨x, h ▸ hv⟩
    · exact ih vs hvs h

-- Memory.ask: each citation ties a statement to its verbatim passage.
-- This covers every accepted claim after the complete response decoder,
-- not logical entailment, truth, or the database supplying correct rows.
theorem accepted_claim_has_passage (hits : List Lookup.Hit) (raw : String) (claims : List Answer.Claim)
    (accepted : Answer.decode hits raw = some claims) (c : Answer.Claim) (member : c ∈ claims) :
    c.number > 0 ∧ hits[c.number - 1]? = some c.hit ∧ c.hit.content.contains c.quote = true := by
  obtain ⟨xs, _, decoded⟩ := Option.bind_eq_some_iff.mp accepted
  obtain ⟨v, parsed⟩ := every_decoded (Answer.parseClaim hits) xs claims decoded c member
  unfold Answer.parseClaim at parsed
  obtain ⟨text, _, p⟩ := Option.bind_eq_some_iff.mp parsed
  obtain ⟨quote, _, p⟩ := Option.bind_eq_some_iff.mp p
  obtain ⟨n, _, bound⟩ := Option.bind_eq_some_iff.mp p
  exact Answer.bound_quote hits text quote n c bound

-- Extend the passage guarantee to the outcome consumed by HTTP and eval.
-- tests/fixtures/answer-contract.sh supplies a nonempty positive witness and
-- a mixed valid/invalid response. This does not prove the quoted claim true.
theorem outcome_claim_has_passage (hits : List Lookup.Hit) (raw : Cell) (failed : Bool)
    (c : Answer.Claim) (member : c ∈ (Answer.fromProvider hits failed raw).claims) :
    c.number > 0 ∧ hits[c.number - 1]? = some c.hit ∧ c.hit.content.contains c.quote = true := by
  cases raw with
  | none => simp [Answer.fromProvider, Answer.Outcome.claims] at member
  | some body =>
    cases h : Answer.decode hits body with
    | none => simp [Answer.fromProvider, h, Answer.Outcome.claims] at member
    | some claims =>
      apply accepted_claim_has_passage hits body claims h c
      cases claims <;> cases failed <;>
        simp_all [Answer.fromProvider, Answer.conclude, Answer.Outcome.claims]

-- skills/recall/SKILL.md §1: "A task is never gated". This is the actual
-- dispatch branch, not only the interpretation of a hypothetical verdict.
theorem task_bypasses_gate (p : Expansion.Plan) (task : p.input.task = true) :
    Expansion.gate p = Expansion.write p [] := by simp [Expansion.gate, task]

-- docs/postgres-hybrid.md, Mode 1 point 4: every search has the same
-- metadata scope and exclusions. Dates may differ, never the bank or ACL.
theorem child_scope (p : Expansion.Plan) (s : Expand.SearchSpec) :
    let r := Expansion.restrict p s
    r.bank = p.base.bank ∧ r.scope = p.base.scope ∧ r.excluded = p.base.excluded ∧
    r.superseded = p.base.superseded ∧ r.authorization = p.base.authorization := by
  simp [Expansion.restrict]

/-- docs/postgres-hybrid.md, Mode 1 point 4: “with the same filters in each:
    scope, date window, and the anti-echo exclusion”. A cleaned writer window
    may narrow the caller's. Compare canonical YYYY-MM-DD strings as produced by
    LookupRequest.normalize and cleanWindow. This proves the exact bounds of
    the executed request, not PostgreSQL's interpretation of its parameters. -/
def inWindow (lo hi : Cell) (day : String) : Prop :=
  (∀ d, lo = some d → d ≤ day) ∧ (∀ d, hi = some d → day ≤ d)

theorem child_window (p : Expansion.Plan) (s : Expand.SearchSpec) (day : String) :
    let r := Expansion.restrict p s
    inWindow r.lo r.hi day ↔ inWindow p.base.lo p.base.hi day ∧ inWindow s.dateFrom s.dateTo day := by
  simp only [Expansion.restrict, inWindow]
  cases p.base.lo <;> cases p.base.hi <;> cases s.dateFrom <;> cases s.dateTo <;>
    simp [Option.merge, Std.max_le_iff, Std.le_min_iff, and_assoc, and_left_comm, and_comm]

-- A failed or malformed join must not become an authoritative empty result.
theorem missing_results_degrade (p : Expansion.Plan) (specs : List Expand.SearchSpec)
    (issues : List Expansion.Issue) (rows : Array Row) (h : rows.size ≠ specs.length) :
    Expansion.joined p specs issues rows = Expansion.degraded .parallel := by
  simp [Expansion.joined, h]

-- PRINCIPLES.md P24: a caller must not widen visibility through the
-- secondary channel. Assume the deployment supplied the bank ceiling.
theorem archive_grants_bounded (requested ceiling : AclPolicy.AclFilter) (bank : String)
    (gone : List String) (a : GhostProbe.EpochAccessRecord)
    (h : Archive.allowed ⟨bank, Archive.narrow requested ceiling, gone⟩ a = true) :
    GhostProbe.canGhostSeeEpoch ceiling gone a = true := by
  have empty : Archive.safe "" = false := by decide +kernel
  cases same : (Archive.safe requested.principal && requested.principal == ceiling.principal) <;>
    simp only [Archive.allowed, Archive.narrow, same, GhostProbe.canGhostSeeEpoch,
      AclPolicy.canReadOn] at h ⊢ <;>
    cases hs : a.scope <;> simp [hs, AclPolicy.canRead] at h ⊢ <;> grind

-- docs/queryable-memory.md, Review access: “A caller may narrow access”.
-- A failed host decode is not an absent setting: no caller-supplied ACL can
-- turn that error into a reader. This starts after decoding the bank ceiling.
theorem invalid_ceiling_refuses_reader (bank reason : String) (body : LeanJson.Compat.Json) :
    Archive.reader bank body (.error reason) = .error reason := by rfl

-- P26: a failed final check must not release even previously validated clues.
theorem missing_trace_withholds (s : Probe.Run) (attempt : Probe.Attempt) :
    Probe.release s attempt none = Probe.degraded s.request .trace := by cases attempt <;> rfl

-- A failed inference cannot mask a failed recheck and thereby disclose a count.
theorem stale_probe_withholds (s : Probe.Run) (attempt : Probe.Attempt) :
    Probe.release s attempt (some ⟨"SELECT 1", #[#[some "t", some "f"]]⟩) =
      Probe.degraded s.request .changed := by cases attempt <;> rfl

end
end ProspectaSpec.Engine
