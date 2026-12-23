//! Use the compiled engine CLI. Send queries and notes on stdin so that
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

fn local(bank: &str, operation: &str, database_url: &str) -> Command {
    let prefix = cli_prefix();
    let (program, base) = prefix
        .split_first()
        .expect("cli_prefix never returns empty");

    let mut cmd = Command::new(program);
    cmd.args(base)
        .args(["--bank", bank, operation, "--local", "--stdin", "--json"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    // Honor --database-url even if the parent has a different DATABASE_URL.
    cmd.env("DATABASE_URL", database_url);

    if let Ok(dir) = std::env::var("PROSPECTA_CLI_CWD") {
        if !dir.trim().is_empty() {
            cmd.current_dir(dir);
        }
    }

    cmd
}

async fn send(mut cmd: Command, text: &str) -> std::io::Result<std::process::Output> {
    let mut child = cmd.spawn()?;
    let mut input = child.stdin.take().expect("piped stdin");
    let (sent, output) = tokio::join!(
        async move { input.write_all(text.as_bytes()).await },
        child.wait_with_output()
    );
    let out = output?;
    if out.status.success() {
        sent?;
    }
    Ok(out)
}

#[derive(Debug, serde::Deserialize)]
pub struct SearchHit {
    pub source: String,
    pub content: String,
    pub relevance_score: f64,
    pub match_kind: Option<String>,
}

#[derive(Debug, serde::Deserialize)]
pub struct Group {
    pub results: Vec<SearchHit>,
}

#[derive(Debug, serde::Deserialize)]
pub struct SearchReply {
    pub outcome: String,
    pub degraded: bool,
    pub reason: Option<String>,
    pub results: [Group; 1],
}

impl SearchReply {
    pub fn label(&self) -> String {
        let mut label = self.outcome.clone();
        if self.degraded {
            label.push_str(" · degraded");
        }
        if let Some(reason) = &self.reason {
            label.push_str(": ");
            label.push_str(reason);
        }
        label
    }
}

pub async fn search(bank: &str, query: &str, database_url: &str) -> std::io::Result<SearchReply> {
    let out = send(local(bank, "search", database_url), query).await?;
    if !out.status.success() {
        return Err(std::io::Error::other(format!(
            "{}: {}",
            out.status,
            String::from_utf8_lossy(&out.stderr)
        )));
    }
    Ok(serde_json::from_slice(&out.stdout)?)
}

pub async fn retain(args: &RetainArgs, database_url: &str) -> std::io::Result<RetainOutcome> {
    let mut cmd = local(&args.bank_id, "retain", database_url);
    for (flag, value) in [("--source", &args.source), ("--tags", &args.tags)] {
        if let Some(s) = value.as_ref().filter(|s| !s.trim().is_empty()) {
            cmd.arg(flag).arg(s);
        }
    }
    let out = send(cmd, &args.content).await?;
    let stderr = String::from_utf8_lossy(&out.stderr).to_string();
    let document_id = if out.status.success() {
        #[derive(serde::Deserialize)]
        struct Receipt {
            document_id: uuid::Uuid,
        }
        let receipt: Receipt = serde_json::from_slice(&out.stdout)?;
        Some(receipt.document_id.to_string())
    } else {
        None
    };

    Ok(RetainOutcome {
        ok: document_id.is_some(),
        document_id,
        stderr,
        code: out.status.code(),
    })
}
