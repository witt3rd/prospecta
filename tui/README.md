# prospecta-tui

A terminal client for [Prospecta](../README.md). Rust handles input, navigation
and rendering. The compiled CLI talks to the service; the engine owns memory
rules, retrieval, ranking and accounting. No database driver, migrations, local
mode or SQL fallback.

## Run

Install a matching `prospecta-cli` on `PATH` or set `PROSPECTA_CLI` to its path.
Set `PROSPECTA_SERVICE_URL` explicitly to the intended service and provide its
`PROSPECTA_SERVICE_TOKEN` through your secret manager. No `.env` file is loaded.
Use only services and providers approved for the memory being handled.

```sh
# From the repository root, with service settings already exported:
cargo install --locked --path tui
prospecta-tui --smoke
prospecta-tui
```

- **Banks:** arrows select; `r` reloads; `a` displays the selected bank's engine
  accounting response (arrows scroll, `Esc` returns). `Enter` opens search.
- **Search:** type and press `Enter`. Arrows browse results in engine order;
  `Enter` edits again. `Esc` leaves editing, then returns to banks.
- **Retain:** `R` from banks or results, `Ctrl-R` while editing. Confirm the bank
  in the title. `Tab` changes field, `Enter` adds a newline in content, `Ctrl-S`
  submits a real write, `Esc` closes. Reusing a source can replace its note.
  Reconcile an uncertain write before resubmitting.
- `Ctrl-C` exits. Interactive note bodies and queries go to the CLI on stdin.

`--dump-accounting BANK`, `--dump-search BANK:QUERY` and `--dump-retain BANK:CONTENT`
are noninteractive. Arguments are visible to other processes; use invented data
for tests. Dump search prints full returned passages. Dump retain writes a note.

## Compatibility

Direct database options and the raw document, event, thread and health dashboard
views and dumps are gone. No stored history was removed. Bank accounting is not
a trace of individual calls. Versioned documents remain available through the
[service contract](../docs/source-contract.md), not a raw chunk browser.

Run `cargo test --locked --manifest-path tui/Cargo.toml` and the
[disposable service exercise](../docs/testing.md).
