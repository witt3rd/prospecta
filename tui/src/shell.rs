//! Retain through the compiled engine CLI. Send the note on stdin so that
//! arbitrary text is neither a flag, a file reference nor part of argv.
use std::process::Stdio;
use tokio::io::AsyncWriteExt;
use tokio::process::Command;

/// Inputs for a single retain shell-out.
#[derive(Debug, Clone)]
pub struct RetainArgs {
    pub bank_id: String,
    pub content: String,
    pub source: Option<String>,
    /// Comma-separated tag string (passed through to `--tags`).
    pub tags: Option<String>,
}

/// Result of a retain shell-out — the honest outcome contract: we report what
/// the child process actually returned, never a fabricated success.
#[derive(Debug, Clone)]
pub struct RetainOutcome {
    pub ok: bool,
    /// Parsed document UUID from stdout on success.
    pub document_id: Option<String>,
    pub stdout: String,
    pub stderr: String,
    pub code: Option<i32>,
}

/// Resolve the CLI command prefix from `PROSPECTA_CLI` (whitespace-split),
/// defaulting to a bare `prospecta-cli` on PATH.
fn cli_prefix() -> Vec<String> {
    std::env::var("PROSPECTA_CLI")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .map(|s| s.split_whitespace().map(String::from).collect::<Vec<_>>())
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| vec!["prospecta-cli".to_string()])
}

/// Shell out to `prospecta-cli retain --local`. Returns the real child outcome — caller
/// renders success (document_id) or the verbatim stderr on failure.
pub async fn retain(args: &RetainArgs, database_url: &str) -> std::io::Result<RetainOutcome> {
    let prefix = cli_prefix();
    let (program, base) = prefix
        .split_first()
        .expect("cli_prefix never returns empty");

    let mut cmd = Command::new(program);
    cmd.args(base);
    cmd.args(["--bank", &args.bank_id, "retain", "--local", "--stdin"]);
    cmd.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());

    if let Some(s) = &args.source {
        if !s.trim().is_empty() {
            cmd.arg("--source").arg(s);
        }
    }
    if let Some(t) = &args.tags {
        if !t.trim().is_empty() {
            cmd.arg("--tags").arg(t);
        }
    }

    // Honor --database-url even if the parent has a different DATABASE_URL.
    cmd.env("DATABASE_URL", database_url);

    if let Ok(dir) = std::env::var("PROSPECTA_CLI_CWD") {
        if !dir.trim().is_empty() {
            cmd.current_dir(dir);
        }
    }

    let mut child = cmd.spawn()?;
    let mut input = child.stdin.take().expect("piped stdin");
    let (sent, output) = tokio::join!(
        async move { input.write_all(args.content.as_bytes()).await },
        child.wait_with_output()
    );
    let out = output?;
    if out.status.success() {
        sent?;
    }
    let stdout = String::from_utf8_lossy(&out.stdout).to_string();
    let stderr = String::from_utf8_lossy(&out.stderr).to_string();
    let success = out.status.success();

    // On success the CLI prints the document UUID as its stdout. Take the last
    // non-empty stdout line (progress bars / warnings go to stderr).
    let document_id = if success {
        stdout
            .lines()
            .rev()
            .map(str::trim)
            .find(|l| !l.is_empty())
            .and_then(|id| uuid::Uuid::parse_str(id).ok())
            .map(|id| id.to_string())
    } else {
        None
    };

    Ok(RetainOutcome {
        ok: success && document_id.is_some(),
        document_id,
        stdout,
        stderr,
        code: out.status.code(),
    })
}
