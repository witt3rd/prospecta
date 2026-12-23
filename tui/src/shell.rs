//! Transport only. The compiled CLI handles service configuration and requests.
use serde::{de::DeserializeOwned, Deserialize};
use std::{io, process::Stdio};
use tokio::{io::AsyncWriteExt, process::Command};

async fn invoke<T: DeserializeOwned>(args: &[&str], text: Option<&str>) -> io::Result<T> {
    let prefix = std::env::var("PROSPECTA_CLI").unwrap_or_default();
    let mut words = prefix.split_whitespace();
    let mut cmd = Command::new(words.next().unwrap_or("prospecta-cli"));
    cmd.args(words)
        .args(args)
        .arg("--json")
        .env_remove("DATABASE_URL")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(dir) = std::env::var_os("PROSPECTA_CLI_CWD").filter(|v| !v.is_empty()) {
        cmd.current_dir(dir);
    }
    let out = if let Some(text) = text {
        let mut child = cmd.arg("--stdin").stdin(Stdio::piped()).spawn()?;
        let mut input = child.stdin.take().expect("piped stdin");
        let (sent, output) = tokio::join!(
            async move { input.write_all(text.as_bytes()).await },
            child.wait_with_output()
        );
        let out = output?;
        if out.status.success() {
            sent?;
        }
        out
    } else {
        cmd.output().await?
    };
    if !out.status.success() {
        return Err(io::Error::other(format!(
            "{}: {}",
            out.status,
            String::from_utf8_lossy(&out.stderr)
        )));
    }
    Ok(serde_json::from_slice(&out.stdout)?)
}

#[derive(Deserialize)]
pub struct Bank {
    pub bank_id: String,
    pub profile: String,
    pub embedding_dim: u32,
    pub mission: Option<String>,
}

pub async fn banks() -> io::Result<Vec<Bank>> {
    #[derive(Deserialize)]
    struct Catalog {
        banks: Vec<Bank>,
    }
    Ok(invoke::<Catalog>(&["stats"], None).await?.banks)
}

pub async fn accounting(bank: &str) -> io::Result<String> {
    let reply: serde_json::Value = invoke(&["--bank", bank, "stats", "--accounting"], None).await?;
    Ok(serde_json::to_string_pretty(&reply)?)
}

#[derive(Debug, Deserialize)]
pub struct SearchHit {
    pub source: String,
    pub content: String,
    pub relevance_score: f64,
    pub match_kind: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct Group {
    pub results: Vec<SearchHit>,
}

#[derive(Debug, Deserialize)]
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

pub async fn search(bank: &str, query: &str) -> io::Result<SearchReply> {
    invoke(&["--bank", bank, "search"], Some(query)).await
}

pub async fn retain(bank: &str, content: &str, source: &str, tags: &str) -> io::Result<uuid::Uuid> {
    #[derive(Deserialize)]
    struct Receipt {
        document_id: uuid::Uuid,
    }
    let mut args = vec!["--bank", bank, "retain"];
    for (flag, value) in [("--source", source), ("--tags", tags)] {
        if !value.trim().is_empty() {
            args.extend([flag, value]);
        }
    }
    Ok(invoke::<Receipt>(&args, Some(content)).await?.document_id)
}
