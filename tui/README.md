# prospecta-tui

Interactive terminal UI for managing, using, searching, and reviewing a
[prospecta](../README.md) memory substrate.

prospecta is a Postgres-backed long-term memory library (chunk-only writes,
native hybrid retrieval, a cross-encoder rerank, cited evidence: see the
[architecture](../docs/postgres-hybrid.md)); everything load-bearing is recorded
in event tables in Postgres. This TUI is the inspection surface for that durable
trace (principle P19), *and* the operator surface for substrate management —
bank browsing, document drill-down, manual retain, and engine search.

## Status

The TUI is a thin client. The compiled `prospecta-cli` owns search and retain.
Bank, document, dashboard and event inspection still read PostgreSQL directly;
these operator diagnostics are not governed by the search visibility checks.

## Build & run

The TUI connects to a running prospecta Postgres. The cheapest path from a
clean checkout:

```bash
# From the repo root, in a sibling shell — stand up the substrate:
docker compose up -d
prospecta-cli migrate
prospecta-cli create-bank --local --id default --embedding-dim 32

# In tui/:
cp .env.example .env          # then set DATABASE_URL
cargo run                     # launches the TUI
```

`DATABASE_URL` resolves from the `--database-url` flag, the `DATABASE_URL` env
var, or a `.env` file (in that order).

### Compile-time note (offline by default)

The `sqlx::query!` macros verify SQL against the schema at compile time. A
committed `.sqlx/` query cache lets the crate build **with no database
present** — `cargo build` and `cargo install` work offline out of the box.

If you change a query, regenerate the cache against a live DB:

```bash
cargo install sqlx-cli --no-default-features --features postgres,rustls
DATABASE_URL=postgres://… cargo sqlx prepare   # rewrites .sqlx/, commit it
```

## Install

```bash
cargo install --path tui      # from the repo root
prospecta-tui --database-url postgres://…
```

Produces a single `prospecta-tui` binary on your `$PATH`. No system deps beyond
what `cargo build` needs; builds offline via the committed `.sqlx/` cache.

## Tabs

| # | Tab | What it shows |
|---|-----|---------------|
| 1 | **banks** | All banks with per-bank counts; `Enter` drills into documents |
| 2 | **docs** | Documents in a bank → `Enter` descends into a document's `memory_items` (its chunks; an older bank may also hold question items) |
| 3 | **events** | Live tail across the five event tables (retain, recall, formulate, llm_calls, sweep passes); `Enter` on a recall/retain row opens the full **thread** (the preceding formulate event — then recall, synthesis and the llm_calls of the ±10 s window; or retain → document → items → the `index_text` call: both only in rows written before those calls were removed) |
| 4 | **dashboard** | Per-bank 24h health: substrate counts, retain/recall rates, latency, the `parse_fallback` signal of the removed formulate path (empty on a new database), per-purpose llm_calls, and the **sweep status** panel (latest pass per corpus, ok/error/running + age) |
| 5 | **search** | `prospecta-cli --bank ID search --local --stdin --json`. Displays the engine's outcome, degradation, ordered passages, scores and sources. No SQL fallback. `R` opens the **retain** form |

## Keybindings

| Key | Action |
|-----|--------|
| `Tab` / `⇧Tab` | cycle tabs (banks → docs → events → dashboard → search) |
| `1`–`5` | jump to a tab directly |
| `Enter` / `→` / `l` | drill down (bank → docs → items; recall/retain → thread) |
| `Esc` / `←` / `h` | ascend one level |
| `↑↓` / `j` `k` | select row |
| `g` / `G` (Home/End) | first / last row |
| `f` | toggle auto-scroll (events tab) |
| `r` | reload the current view from the substrate |
| **search tab** — type + `Enter` | run search; `Esc` toggles edit / browse |
| **search tab** — `R` | open the retain form |
| **retain form** — `Tab`/`↑↓` | move between fields |
| **retain form** — `Ctrl-S` | submit (shell-out to `prospecta-cli retain --local`) |
| **retain form** — `Esc` | cancel |
| `?` | toggle the keybinding help overlay |
| `q` / `Ctrl-C` | quit |

Color output honors `NO_COLOR`.

## Manual retain (the write path)

The form invokes `prospecta-cli --bank ID retain --local --stdin --json`. It supplies the database
selected by the TUI via the child environment and sends the note on standard input. Neither
note text nor database credentials are put on the child command line. Set the native embedding
endpoint and model as in the root quickstart. Set `PROSPECTA_CLI` to override the executable
(default `prospecta-cli` on PATH) and `PROSPECTA_CLI_CWD` for a different working directory.

The form reports the honest CLI outcome: the document UUID on success, or the
verbatim CLI error on failure. It never fabricates success.

## Headless verifiers

Every interactive surface has a `--dump-*` flag that exercises the same query
path and exits — useful for sanity-checking the substrate or scripting without
launching the TUI:

```bash
prospecta-tui --smoke                              # connect + count banks
prospecta-tui --dump-events                        # recent events, all tables
prospecta-tui --dump-docs default                  # documents in a bank
prospecta-tui --dump-dashboard default             # 24h health signals
prospecta-tui --dump-search "default:harbour"      # engine search
prospecta-tui --dump-retain "default:some content" # retain shell-out
```

## Architecture

Use a matching CLI build with `search --stdin`. Interactive queries and notes go
on stdin. Both operations inherit the CLI's provider configuration: unlike the
retired lexical diagnostic, search may send queries and passages to configured
providers. Use only approved endpoints. `--dump-search` takes its input on the
TUI command line and prints full returned passages.

## License

MIT.
