from pathlib import Path
import psycopg
from prospecta.db.migrate import run_migrations

REPO = Path(__file__).resolve().parent.parent


def test_the_migration_files_of_the_removed_code_stay():
    names = {p.name[:4] for p in (REPO / "db" / "migrations").glob("*.sql")}
    assert {"0006", "0008", "0012", "0014", "0016", "0018", "0019"} <= names


def test_the_tables_and_columns_of_the_removed_code_stay_for_existing_banks(fresh_db):
    run_migrations(fresh_db)       # idempotent
    with psycopg.connect(fresh_db) as c:
        tables = {r[0] for r in c.execute(
            "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public'")}
        banks = {r[0] for r in c.execute("SELECT column_name FROM information_schema.columns WHERE table_name = 'banks'")}
        events = {r[0] for r in c.execute(
            "SELECT column_name FROM information_schema.columns WHERE table_name = 'retain_events'")}
        indexes = {r[0] for r in c.execute("SELECT indexname FROM pg_indexes WHERE tablename = 'memory_items'")}
    assert {"memory_entities", "memory_item_entities", "memory_links", "memory_link_state", "memory_entity_aliases",
            "memory_alias_state", "memory_link_pairs", "formulate_events"} <= tables
    assert {"channel_config", "recall_config", "link_config"} <= banks
    assert {"index_text_caller_supplied", "index_text_generated", "raw_llm_response"} <= events
    assert "memory_items_exact_tsv_gin" in indexes and "memory_items_keyword_gin" not in indexes
