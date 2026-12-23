use clap::Parser;
use color_eyre::eyre::{ensure, Result};
use prospecta_tui::{app, shell};

#[derive(Parser)]
#[command(version, about, group = clap::ArgGroup::new("mode").args(["smoke", "dump_search", "dump_retain", "dump_accounting"]))]
struct Cli {
    /// List banks visible through the service.
    #[arg(long)]
    smoke: bool,
    #[arg(long, value_name = "BANK:QUERY")]
    dump_search: Option<String>,
    /// Writes a note. Use the interactive form for private content.
    #[arg(long, value_name = "BANK:CONTENT")]
    dump_retain: Option<String>,
    #[arg(long, value_name = "BANK")]
    dump_accounting: Option<String>,
}

fn pair(spec: &str) -> Result<(&str, &str)> {
    spec.split_once(':')
        .ok_or_else(|| color_eyre::eyre::eyre!("expected BANK:TEXT"))
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<()> {
    color_eyre::install()?;
    let cli = Cli::parse();
    ensure!(
        std::env::var("PROSPECTA_SERVICE_URL").is_ok_and(|s| !s.trim().is_empty()),
        "set PROSPECTA_SERVICE_URL explicitly; direct database mode was removed"
    );
    if let Some(spec) = cli.dump_search {
        let (bank, query) = pair(&spec)?;
        let reply = shell::search(bank, query).await?;
        println!("bank={bank} {}", reply.label());
        for hit in &reply.results[0].results {
            println!(
                "score={} source={}\n{}",
                hit.relevance_score, hit.source, hit.content
            );
        }
    } else if let Some(spec) = cli.dump_retain {
        let (bank, content) = pair(&spec)?;
        let id = shell::retain(bank, content, "", "").await?;
        println!("bank={bank} ok=true document_id={id}");
    } else if let Some(bank) = cli.dump_accounting {
        println!("{}", shell::accounting(&bank).await?);
    } else {
        let banks = shell::banks().await?;
        if cli.smoke {
            println!("{} banks visible", banks.len());
            for bank in banks {
                println!("{} {}", bank.bank_id, bank.profile);
            }
        } else {
            let mut terminal = ratatui::init();
            let result = app::run(&mut terminal, banks).await;
            ratatui::restore();
            result?;
        }
    }
    Ok(())
}
