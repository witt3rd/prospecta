module
public import VbmDocstore.Access
public import VbmDocstoreProofs.Store

/-! docs/spec.md, Actor boundary. These laws cover the executable CAS and
historical reader, not a network identity assertion or an external database. -/
namespace VbmDocstoreProofs
open VbmDocstore VbmDocstore.Access VbmAuthority
@[expose] public section
variable (p : Rules) (actor : Principal) (s : Store) (key : Key) (rev : Rev)
  (bytes : Content) (author : Option Principal)

theorem denied_read (h : p.allows actor key .read = false) :
    read p actor s key rev = .error .denied := by simp [Access.read, h]

theorem denied_write (h : p.allows actor key .write = false) :
    write p actor s key rev bytes author = (s, .error .denied) := by simp [write, h]

/-- The author affects attribution only, never store state, revision or failure. -/
theorem author_independent (other : Option Principal) :
    let result := fun a => let (next, out) := write p actor s key rev bytes a
                           (next, out.map Receipt.revision)
    result author = result other := by
  simp only [write]
  split
  · split <;> rfl
  · rfl

theorem write_authority (next : Store) (receipt : Receipt)
    (h : write p actor s key rev bytes author = (next, .ok receipt)) :
    p.allows actor key .write = true ∧ receipt.attribution = ⟨actor, author⟩ ∧
    put s key.1 key.2 rev bytes = .ok (next, receipt.revision) := by
  unfold write at h
  split at h
  · rename_i permit
    split at h
    · rename_i after n committed
      simp at h
      obtain ⟨rfl,rfl⟩ := h
      exact ⟨permit,rfl,committed⟩
    · simp at h
  · simp at h

/-- A write grant does not create a read grant. -/
theorem actor_roundtrip (next : Store) (receipt : Receipt)
    (h : write p actor s key rev bytes author = (next, .ok receipt))
    (hr : p.allows actor key .read = true) :
    read p actor next key receipt.revision = .ok bytes := by
  have committed := (write_authority p actor s key rev bytes author next receipt h).2.2
  unfold Access.read
  rw [ite_eq_left hr, put_getRev_roundtrip _ _ _ _ _ _ _ committed]
  rfl

private def owner := Principal.agent 7
private def guest := Principal.user 7
private def target : Key := (.identity "local", "entry")
private def owned : Rules := ⟨fun _ => some owner, []⟩
private def content := ByteArray.mk #[42]

/-- One store: create, refuse impersonation, delegate write only, revoke.
Inspect the committed bytes as owner; never equate receipt with access. -/
example : (do
    let (s, .ok first) := write owned owner Store.empty target 0 content (some guest) | none
    let .ok original := read owned owner s target first.revision | none
    let (_, .error .denied) := write owned guest s target 1 content (some owner) | none
    let grant ← owned.issue owner guest target .write
    let (updated, .ok second) := write grant guest s target 1 (ByteArray.mk #[99]) (some owner) | none
    let .error .denied := read grant guest updated target second.revision | none
    let revoked ← grant.revoke owner guest target .write
    let (_, .error .denied) := write revoked guest updated target 2 content (some owner) | none
    let .ok current := read revoked owner updated target second.revision | none
    return (original.data, current.data, second.attribution)) =
    some (#[42], #[99], ⟨guest, some owner⟩) := by decide +kernel

end
end VbmDocstoreProofs
