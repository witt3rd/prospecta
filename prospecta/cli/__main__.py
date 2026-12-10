"""Entry point for the `prospecta` CLI.

T15 — full surface: migrate, create-bank, index, search, retain, stats,
config, sweep. Each subcommand is its own module; this dispatcher only
wires argparse and routes args.command to the right handler.
"""
from __future__ import annotations

import argparse
import logging
import os
import sys
from pathlib import Path


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="prospecta",
        description="Bilateral LLM-mediated memory library — CLI",
    )
    parser.add_argument(
        "--database-url",
        default=os.environ.get("DATABASE_URL"),
        help="Postgres connection URL (default: DATABASE_URL env)",
    )
    parser.add_argument(
        "--bank",
        default=os.environ.get("PROSPECTA_BANK", "prospecta"),
        help="Bank id (default: 'prospecta' or PROSPECTA_BANK env)",
    )

    sub = parser.add_subparsers(dest="command", required=True)

    # ---- init (T22, P16) -------------------------------------------------
    init_p = sub.add_parser(
        "init",
        help="One-command bootstrap: substrate up + migrate + default bank",
    )
    init_p.add_argument(
        "--no-substrate",
        action="store_true",
        help="Skip docker-compose substrate detection (use existing DATABASE_URL)",
    )
    init_p.add_argument(
        "--embedding-dim",
        type=int,
        default=None,
        help="Embedding dim for default bank (default: PROSPECTA_EMBEDDING_DIM or 1536)",
    )
    init_p.add_argument(
        "--substrate-timeout",
        type=float,
        default=60.0,
        help="Max seconds to wait for docker compose healthcheck (default: 60)",
    )

    # ---- migrate (T3) ---------------------------------------------------
    sub.add_parser("migrate", help="Apply pending database migrations")

    # ---- create-bank (T4) -----------------------------------------------
    cb = sub.add_parser(
        "create-bank", help="Create a bank with given embedding dimensionality"
    )
    cb.add_argument("--id", required=True, help="Bank id")
    cb.add_argument("--embedding-dim", type=int, required=True)
    cb.add_argument("--embedding-model-id", default=None)
    cb.add_argument("--mission", default=None)
    cb.add_argument("--retain-mission", default=None)
    cb.add_argument(
        "--profile",
        choices=("task_domain", "lived_experience", "staging"),
        default="task_domain",
        help="Bank profile (default: task_domain)",
    )
    cb.add_argument(
        "--profile-config",
        default=None,
        help='Optional JSON object for profile_config (e.g. {"promote_to": "main"})',
    )

    # ---- set-profile ----------------------------------------------------
    sp = sub.add_parser(
        "set-profile",
        help="Update a bank's profile and/or profile_config",
    )
    sp.add_argument(
        "--profile",
        choices=("task_domain", "lived_experience", "staging"),
        default=None,
        help="New bank profile (task_domain, lived_experience, staging)",
    )
    sp.add_argument(
        "--profile-config",
        default=None,
        help='JSON object for profile_config (e.g. {"promote_to": "main"})',
    )

    # ---- migrate-bank (design 8.4) -------------------------------------
    mb = sub.add_parser(
        "migrate-bank",
        help="Re-embed a bank into '<bank>-v2' with another embedder or dimension (resumable)",
    )
    mb.add_argument("--source-bank", required=True)
    mb.add_argument("--target-bank", default=None, help="default: <source>-v2")
    mb.add_argument("--embedding-dim", type=int, default=1536)
    mb.add_argument(
        "--embedding-model-id", default="openai/text-embedding-3-large@1536"
    )
    mb.add_argument(
        "--embed-model", default="openai/text-embedding-3-large",
        help="LiteLLM model used to embed (cut to --embedding-dim)",
    )
    mb.add_argument("--batch-size", type=int, default=128)
    mb.add_argument("--max-documents", type=int, default=None)

    # ---- index (T15) ----------------------------------------------------
    ix = sub.add_parser("index", help="Index a corpus directory")
    ix.add_argument("path", type=Path)
    ix.add_argument("--rebuild", action="store_true")
    ix.add_argument("--source-prefix", default=None)

    # ---- sync-docs (versioned docs_store) -------------------------------
    sd = sub.add_parser(
        "sync-docs",
        help="One-way sync of local docs into versioned docs_store",
    )
    sd.add_argument("path", type=Path, help="File or directory of docs to sync")
    sd.add_argument("--source-prefix", default=None, help="Optional source prefix")
    sd.add_argument(
        "--ext",
        default=None,
        help="Comma-separated extensions (default: .md,.markdown,.txt,.rst; '*' for all UTF-8)",
    )
    sd.add_argument("--tags", default=None, help="Comma-separated tags")
    sd.add_argument("--author", default=None, help="Revision author")
    sd.add_argument("--message", default=None, help="Revision message")
    sd.add_argument(
        "--dry-run",
        action="store_true",
        help="Preview changes without writing to docs_store",
    )
    sd.add_argument("--json", action="store_true", help="Emit JSON report")

    # ---- search (T15) ---------------------------------------------------
    sr = sub.add_parser("search", help="Search: Stage 1 (hybrid_chunk) + Stage 2")
    sr.add_argument("query")
    sr.add_argument("--limit", type=int, default=10)
    sr.add_argument("--rrf-k", type=int, default=60)
    sr.add_argument("--depth", choices=("standard", "deep"), default=None,
                    help="Recall depth = rerank pool cut: standard 0.15, deep 0.05 "
                         "(default: the bank's recall_config.depth, else standard)")
    sr.add_argument(
        "--include-superseded",
        action="store_true",
        help="Include notes marked superseded (default: excluded)",
    )
    sr.add_argument(
        "--json", action="store_true", help="Emit JSON (else pretty output)"
    )

    # ---- eval (design 8.10) --------------------------------------------
    ev = sub.add_parser(
        "eval", help="Score recall on a questions.md file; ablate Stage 2; cost and latency per stage")
    ev.add_argument("questions", type=Path, help="questions.md (see prospecta.evaluation)")
    ev.add_argument("--ablate", action="store_true",
                    help="Also run with Stage 2 (the rerank) off")
    ev.add_argument("--synth", action="store_true",
                    help="Also run `ask` on every question")
    ev.add_argument("--judge", action="store_true",
                    help="With --synth: judge answers against `answer:` lines (implies --synth)")
    ev.add_argument("--json", action="store_true", help="Emit the full report as JSON")
    ev.add_argument("--depth", choices=("standard", "deep"), default=None,
                    help="Recall depth = rerank pool cut: standard 0.15, deep 0.05 "
                         "(default: the bank's recall_config.depth, else standard)")

    # ---- retain (T15) ---------------------------------------------------
    rt = sub.add_parser("retain", help="Write a note (chunks, no model call)")
    rt.add_argument("content", help="Body content, or @path/to/file")
    rt.add_argument("--source", default=None)
    rt.add_argument("--path", default=None, type=Path)
    rt.add_argument("--tags", default=None, help="Comma-separated tags")

    # ---- import ---------------------------------------------------------
    im = sub.add_parser("import", help="Import memories from another system")
    im_sub = im.add_subparsers(dest="import_kind", required=True)
    hs = im_sub.add_parser(
        "hindsight", help="Import a Hindsight bank from a Postgres holding its schema")
    hs.add_argument("source", help="postgres:// URL of the (restored) Hindsight database")
    hs.add_argument("--hindsight-bank", default=None,
                    help="Hindsight bank id (default: the only one); lands in --bank")
    hs.add_argument("--all-banks", action="store_true",
                    help="Import every Hindsight bank into a same-named prospecta bank")
    hs.add_argument("--batch", type=int, default=1000, help="Rows per batch (default 1000)")
    hs.add_argument("--json", action="store_true", help="Emit report as JSON")

    # ---- stats (T15) ----------------------------------------------------
    st = sub.add_parser("stats", help="Show counters across substrate")
    st.add_argument(
        "--bank-only",
        action="store_true",
        help="Stats for active bank only",
    )
    st.add_argument(
        "--accounting",
        action="store_true",
        help="Show recall accounting counters and evidence-gated review candidates",
    )
    st.add_argument(
        "--json",
        action="store_true",
        help="Emit JSON (else pretty output)",
    )

    # ---- health ---------------------------------------------------------
    sub.add_parser("health", help="Check database + embedder; non-zero if down")

    # ---- config (T15) ---------------------------------------------------
    sub.add_parser("config", help="Print loaded config (redacted)")

    # ---- feedback (PROSPECTA-P0) ---------------------------------------
    from prospecta.db.queries import RECALL_FEEDBACK_SIGNALS

    fb = sub.add_parser(
        "feedback",
        help="Record a recall/verification feedback signal for a document",
    )
    fb.add_argument(
        "--document-id",
        required=True,
        help="Target document UUID",
    )
    fb.add_argument(
        "--signal",
        required=True,
        choices=RECALL_FEEDBACK_SIGNALS,
        help="Feedback signal (" + ", ".join(RECALL_FEEDBACK_SIGNALS) + ")",
    )
    fb.add_argument(
        "--context",
        default=None,
        help='Optional JSON object for feedback context (e.g. {"reason": "stale"})',
    )
    fb.add_argument(
        "--json",
        action="store_true",
        help="Emit JSON (else pretty output)",
    )

    # ---- dream (PROSPECTA-P0 Slice 3) ----------------------------------
    dr = sub.add_parser(
        "dream",
        help="Offline dreaming/consolidation pass (dry-run by default)",
    )
    dr.add_argument(
        "--apply",
        action="store_true",
        help="Apply eligible proposals (default: dry-run only; lived_experience never auto-retires)",
    )
    dr.add_argument(
        "--target-bank",
        default=None,
        help="Target bank for promote_from_staging proposals",
    )
    dr.add_argument(
        "--cosine-threshold",
        type=float,
        default=0.90,
        help="pgvector cosine threshold for near-duplicate clustering (default: 0.90)",
    )
    dr.add_argument(
        "--jaccard-threshold",
        type=float,
        default=0.85,
        help="exact_tsv Jaccard threshold for near-duplicate clustering (default: 0.85)",
    )
    dr.add_argument(
        "--promote-used-min",
        type=int,
        default=1,
        help="Minimum `used` count for promote_from_staging proposals (default: 1)",
    )
    dr.add_argument(
        "--limit",
        type=int,
        default=500,
        help="Max notes to scan (default: 500)",
    )
    dr.add_argument(
        "--include-superseded",
        action="store_true",
        help="Include notes already marked superseded (default: excluded)",
    )
    dr.add_argument(
        "--include-harmful",
        action=argparse.BooleanOptionalAction,
        default=True,
        help="Include harmful notes for retirement/clustering (default: true; use --no-include-harmful to exclude)",
    )
    dr.add_argument(
        "--as-of-date",
        default=None,
        help="Reference date (ISO YYYY-MM-DD) for windowed/retention passes (default: today)",
    )
    dr.add_argument(
        "--json",
        action="store_true",
        help="Emit full DreamReport as JSON",
    )

    # ---- sweep (T15) ----------------------------------------------------
    sw = sub.add_parser("sweep", help="Run sweeper")
    sw.add_argument("path", type=Path, nargs="+", help="Corpus path(s)")
    sw.add_argument(
        "--once",
        action="store_true",
        help="Run one pass synchronously, exit",
    )
    sw.add_argument(
        "--watch",
        action="store_true",
        help="Start daemon; block until SIGINT",
    )
    sw.add_argument("--interval", type=float, default=86400.0)

    # ---- backup / restore ----------------------------------------------
    bk = sub.add_parser("backup", help="pg_dump the database to a file")
    bk.add_argument("path", type=Path)
    rs = sub.add_parser(
        "restore", help="Restore a backup file into an empty database"
    )
    rs.add_argument("path", type=Path)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(message)s")

    if args.command == "init":
        from prospecta.cli.init import cmd_init
        return cmd_init(args)
    if args.command == "migrate":
        from prospecta.cli import migrate as migrate_cmd
        return migrate_cmd.run(args)
    if args.command == "create-bank":
        from prospecta.cli.bank import run_create_bank
        return run_create_bank(args)
    if args.command == "set-profile":
        from prospecta.cli.bank import run_set_profile
        return run_set_profile(args)
    if args.command == "migrate-bank":
        from prospecta.cli.bank import run_migrate_bank
        return run_migrate_bank(args)
    if args.command == "index":
        from prospecta.cli.index import cmd_index
        return cmd_index(args)
    if args.command == "sync-docs":
        from prospecta.cli.sync_docs import cmd_sync_docs
        return cmd_sync_docs(args)
    if args.command == "search":
        from prospecta.cli.search import cmd_search
        return cmd_search(args)
    if args.command == "eval":
        from prospecta.cli.evaluate import cmd_eval
        return cmd_eval(args)
    if args.command == "retain":
        from prospecta.cli.retain import cmd_retain
        return cmd_retain(args)
    if args.command == "import":
        from prospecta.cli.import_ import cmd_import
        return cmd_import(args)
    if args.command == "stats":
        from prospecta.cli.stats import cmd_stats
        return cmd_stats(args)
    if args.command == "health":
        from prospecta.cli.health import cmd_health
        return cmd_health(args)
    if args.command == "config":
        from prospecta.cli.config import cmd_config
        return cmd_config(args)
    if args.command == "feedback":
        from prospecta.cli.bank import run_feedback
        return run_feedback(args)
    if args.command == "dream":
        from prospecta.cli.dream import cmd_dream
        return cmd_dream(args)
    if args.command == "sweep":
        from prospecta.cli.sweep import cmd_sweep
        return cmd_sweep(args)
    if args.command == "backup":
        from prospecta.cli.backup import cmd_backup
        return cmd_backup(args)
    if args.command == "restore":
        from prospecta.cli.backup import cmd_restore
        return cmd_restore(args)
    return 1


if __name__ == "__main__":
    sys.exit(main())
