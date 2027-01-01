"""Per-bank partial GIN indexes (docs/bank-isolation.md): created with the bank, repaired by migrate,
used by Stage 1, and bank-scoped (another bank's rows never enter them)."""
import psycopg
import pytest

from prospecta.db import migrate
from prospecta.db.queries import (
    LEXICAL_INDEX_COLUMNS, hnsw_kind_index_name, lexical_kind_index_name,
)

DIM = 32


def _lexical(url):
    with psycopg.connect(url) as c:
        return {r[0]: (r[1], r[2]) for r in c.execute(
            "SELECT c.relname, i.indisvalid AND i.indisready, pg_get_indexdef(i.indexrelid) "
            "FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid "
            "WHERE i.indrelid = 'memory_items'::regclass AND c.relname ~ '_tsv_.+_chunk_gin$' "
            "AND c.relname NOT IN ('memory_items_body_tsv_gin', 'memory_items_exact_tsv_gin')")}


def test_names_fit_and_are_unique_for_long_banks():
    a = lexical_kind_index_name("body_tsv", "x" * 63, "chunk")
    b = lexical_kind_index_name("body_tsv", "x" * 62 + "y", "chunk")
    assert len(a) <= 63 and len(b) <= 63 and a != b
    assert lexical_kind_index_name("exact_tsv", "my-bank", "chunk") == "memory_items_exact_tsv_my_bank_chunk_gin"
    with pytest.raises(ValueError):
        lexical_kind_index_name("body_tsv", "my-bank", "question")


def test_a_bank_inserted_by_raw_sql_gets_them_on_migrate(fresh_db):
    with psycopg.connect(fresh_db, autocommit=True) as c:
        c.execute("INSERT INTO banks (bank_id, embedding_dim) VALUES ('raw', %s)", (DIM,))
    migrate.run_migrations(fresh_db)
    assert set(_lexical(fresh_db)) == {lexical_kind_index_name(s, "raw", "chunk") for s, _ in LEXICAL_INDEX_COLUMNS}
