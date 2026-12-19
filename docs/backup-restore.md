# Backup and restore

Use `prospecta-cli` with PostgreSQL's `pg_dump` and `psql` on PATH. The native image
includes both. Use client tools compatible with your servers, preferably the same major
version. These commands operate on the **whole database**, not one bank. They refuse
`--schema` or `PROSPECTA_SCHEMA`. For a shared database coordinate with its owner instead.

```bash
# Use distinct, explicitly named databases. Keep credentials in protected settings.
DATABASE_URL="$SOURCE_URL" prospecta-cli backup /private/backups/bank.sql
DATABASE_URL="$SCRATCH_URL" prospecta-cli restore /private/backups/bank.sql
```

- Backup writes a private temporary file in the destination directory, then publishes
  it by hard link after `pg_dump` succeeds. Use a private directory on a filesystem
  supporting hard links. Existing destinations are never replaced. A process killed
  mid-dump may leave a private `.prospecta.*` file; do not use it as a backup.
- The format remains UTF-8 plain SQL, without owners or grants. It includes every bank,
  versioned documents, events, pending index jobs and vectors. It is **not** the custom
  archive format used by `pg_restore`. Protect dumps as carefully as the database.
- Restore only a trusted `pg_dump` file: SQL files can execute code. Verify the file's
  integrity independently. The CLI checks the dump header and completion marker, not a
  checksum. Allow space for a private temporary copy. For older servers it removes the
  initial `SET transaction_timeout = 0;` line, never a matching COPY data row.
- Create a fresh database from `template0` first. Install pgvector on the server but do
  not create the extension in the target database: the dump does that. Use an account
  with the necessary privileges. Keep other clients and indexing workers disconnected.
  `psql -X --single-transaction` checks for existing user schemas, relations, routines,
  types and extensions before replay and stops on errors. This guard is not a substitute
  for checking the target: never point restore at a live database.
- A successful dump is not a verified recovery. Restore to a separate database and
  compare counts, document revision integrity and representative retrieval before relying
  on it. Do not start asynchronous workers on a rehearsal copy.

`tests/native_files.sh` exercises the full path with disposable PostgreSQL, including
retrieval, non-overwrite and rollback. `tests/native_image.sh` exercises it in the
Python-free runtime image.
