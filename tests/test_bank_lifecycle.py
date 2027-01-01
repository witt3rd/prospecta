import pytest

def test_validate_bank_id_lean_ffi_boundaries():
    """Offline check for validate_bank_id (backed by Lean FFI SourceContract)."""
    from prospecta.db.queries import validate_bank_id

    for good in ("a", "test", "notes-v2", "bank_01-alpha", "9leading", "-dash", "x" * 63):
        validate_bank_id(good)

    for bad in ("", "bad/id!", "bad.dot", "bad space", "x" * 64, None, 123, "café"):
        with pytest.raises(ValueError, match="Invalid bank_id"):
            validate_bank_id(bad)  # type: ignore[arg-type]
