"""Legacy commands awaiting native cutover."""
from __future__ import annotations

import argparse
import logging
import os
import sys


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

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(message)s")

    if args.command == "migrate-bank":
        from prospecta.cli.bank import run_migrate_bank
        return run_migrate_bank(args)
    return 1


if __name__ == "__main__":
    sys.exit(main())
