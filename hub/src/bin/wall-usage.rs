use clap::Parser;
use std::path::PathBuf;
#[derive(Parser)]
#[command(version, about = "Counts-only Claude Code / Codex usage collector")]
struct Args {
    #[arg(long)]
    config: Option<PathBuf>,
    #[arg(long)]
    no_t3_titles: bool,
    #[arg(long, env = "WALL_USAGE_HOME")]
    home: Option<PathBuf>,
    #[arg(long, env = "WALL_USAGE_HOST", default_value = "local")]
    host: String,
    #[arg(long)]
    dry_run: bool,
    #[arg(long)]
    summary_only: bool,
    #[arg(long)]
    prices: Option<PathBuf>,
    #[arg(long, env = "WALL_USAGE_URL")]
    url: Option<String>,
    #[arg(long, env = "WALL_USAGE_TOKEN_FILE")]
    token_file: Option<PathBuf>,
    #[arg(long, default_value_t = 0)]
    interval: u64,
}
#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let a = Args::parse();
    let home = a
        .home
        .or_else(|| {
            std::env::var_os("HOME")
                .or_else(|| std::env::var_os("USERPROFILE"))
                .map(PathBuf::from)
        })
        .ok_or_else(|| anyhow::anyhow!("set --home"))?;
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(30))
        .redirect(reqwest::redirect::Policy::none())
        .build()?;
    #[derive(Default, serde::Deserialize)]
    #[serde(default, deny_unknown_fields)]
    struct Settings {
        t3: omarchy_wall::t3::Options,
        limits: omarchy_wall::limits::Options,
    }
    let mut settings: Settings = if let Some(p) = &a.config {
        toml::from_str(&std::fs::read_to_string(p)?)?
    } else {
        Settings::default()
    };
    if a.no_t3_titles {
        settings.t3.include_titles = false;
    }
    loop {
        let now = chrono::Utc::now();
        // Always scan bounded CLI streams for current usage/limits. T3 replaces matching
        // provider totals afterward (never sums the two), preserving CLI rate limits.
        let (mut report, s) = omarchy_wall::collector::collect(&home, a.host.clone(), now);
        omarchy_wall::t3::collect(&home, &mut report, &settings.t3);
        omarchy_wall::limits::fetch(&home, &a.host, &settings.limits, &mut report).await;
        if !settings.t3.include_titles || !settings.t3.include_details {
            report.threads.clear();
        }
        if let Some(path) = &a.prices {
            let prices = serde_json::from_slice(&std::fs::read(path)?)?;
            omarchy_wall::collector::price_report(&mut report, &prices)?;
        }
        if let Some(code) = report.validation_error() {
            anyhow::bail!("collector report rejected locally: {code}");
        }
        eprintln!(
            "Scanned {} files; malformed {}, unreadable {}, oversized {}. Costs require an explicit price table; UTC day, rolling 7 days.",
            s.files, s.malformed, s.unreadable, s.oversized
        );
        let payload = serde_json::to_vec(&report)?;
        anyhow::ensure!(
            payload.len() <= omarchy_wall::usage::MAX_REPORT_BYTES,
            "usage payload exceeds shared 2 MiB limit; reduce optional metadata"
        );
        let cached_providers = report
            .providers
            .iter()
            .filter(|p| p.sources.iter().any(|s| s == "t3"))
            .map(|p| p.id.as_str())
            .collect::<Vec<_>>();
        eprintln!(
            "Upload contract omarchy-wall.usage/1, {} bytes; T3 replaces totals for {:?}; CLI limits retained.",
            payload.len(),
            cached_providers
        );
        if a.dry_run {
            if a.summary_only {
                println!(
                    "{}",
                    serde_json::to_string_pretty(
                        &serde_json::json!({"limits":report.account_limits,"t3":report.t3})
                    )?
                );
            } else {
                println!("{}", serde_json::to_string_pretty(&report)?);
            }
            break;
        }
        let url = a
            .url
            .as_ref()
            .ok_or_else(|| anyhow::anyhow!("set --url or --dry-run"))?;
        let token = if let Some(p) = &a.token_file {
            std::fs::read_to_string(p)?
        } else {
            std::env::var("WALL_USAGE_TOKEN")?
        };
        let result = client
            .post(url)
            .bearer_auth(token.trim())
            .header("content-type", "application/json")
            .body(payload)
            .send()
            .await;
        match result {
            Ok(r) if r.status().is_success() => {}
            Ok(r) => {
                let status = r.status();
                let code = r
                    .headers()
                    .get("x-wallhub-error")
                    .and_then(|h| h.to_str().ok())
                    .filter(|s| {
                        s.len() <= 64 && s.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
                    })
                    .unwrap_or("server_detail_unavailable");
                eprintln!(
                    "Usage upload rejected: HTTP {status}, code={code}. 401=token/host; 413=size; 422=contract/metadata (verify server and collector versions)."
                );
                if a.interval == 0 {
                    anyhow::bail!("upload failed")
                }
            }
            Err(e) => {
                eprintln!(
                    "Usage upload transport failed: {}",
                    if e.is_timeout() {
                        "timeout"
                    } else if e.is_connect() {
                        "connection"
                    } else {
                        "transport"
                    }
                );
                if a.interval == 0 {
                    anyhow::bail!("upload failed");
                }
            }
        }
        if a.interval == 0 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_secs(a.interval.max(30))).await;
    }
    Ok(())
}
