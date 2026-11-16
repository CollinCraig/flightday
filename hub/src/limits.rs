//! Account plan observations, never derived from token totals.
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{collections::BTreeMap, path::Path};
use utoipa::ToSchema;

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Limit {
    pub provider: String,
    /// Operator alias, hashed provider account ID, or host-scoped unknown identity.
    pub account: String,
    pub window: String,
    pub used_percent: f64,
    pub resets_at: Option<DateTime<Utc>>,
    pub observed_at: DateTime<Utc>,
    pub source: String,
    pub stale: bool,
    /// Complete window coverage from an official response; absent for legacy/CLI snapshots.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub applicable_windows: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub allowed: Option<bool>,
}
impl Limit {
    pub fn valid(&self, now: DateTime<Utc>) -> bool {
        [&self.provider, &self.account, &self.window, &self.source]
            .iter()
            .all(|s| !s.is_empty() && s.len() <= 128)
            && self.used_percent.is_finite()
            && (0.0..=100.0).contains(&self.used_percent)
            && self.observed_at <= now
    }
    pub fn refresh(&mut self, now: DateTime<Utc>) {
        self.stale = now - self.observed_at > Duration::minutes(10)
            || self.resets_at.is_some_and(|t| t <= now);
    }
}
#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Options {
    pub claude: bool,
    pub codex: bool,
    pub claude_account: Option<String>,
    pub codex_account: Option<String>,
}
fn stamp(v: &Value) -> Option<DateTime<Utc>> {
    v.as_i64()
        .and_then(|s| DateTime::from_timestamp(s, 0))
        .or_else(|| {
            v.as_str()
                .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                .map(|t| t.with_timezone(&Utc))
        })
}
/// Supports CLI snapshots and backend usage windows, preserving observation time.
pub fn parse(
    provider: &str,
    account: &str,
    v: &Value,
    at: DateTime<Utc>,
    source: &str,
) -> Vec<Limit> {
    let mut out = vec![];
    let mut add = |name: &str, x: &Value| {
        let Some(pct) = x["used_percent"]
            .as_f64()
            .or_else(|| x["utilization"].as_f64())
        else {
            return;
        };
        let reset = stamp(&x["resets_at"])
            .or_else(|| stamp(&x["reset_at"]))
            .or_else(|| {
                x["resets_in"]
                    .as_i64()
                    .or_else(|| x["reset_after_seconds"].as_i64())
                    .filter(|s| *s >= 0)
                    .and_then(|s| at.checked_add_signed(Duration::try_seconds(s)?))
            });
        let l = Limit {
            provider: provider.into(),
            account: account.into(),
            window: name.into(),
            used_percent: pct,
            resets_at: reset,
            observed_at: at,
            source: source.into(),
            stale: false,
            applicable_windows: None,
            allowed: None,
        };
        if l.valid(at) {
            out.push(l);
        }
    };
    if provider == "claude" {
        for key in [
            "five_hour",
            "seven_day",
            "seven_day_opus",
            "seven_day_sonnet",
            "seven_day_oauth_apps",
            "seven_day_cowork",
        ] {
            add(key, &v[key]);
        }
    } else {
        let root = if v["rate_limit"].is_object() {
            &v["rate_limit"]
        } else {
            v
        };
        for (cli, api) in [
            ("primary", "primary_window"),
            ("secondary", "secondary_window"),
        ] {
            let x = if root[cli].is_object() {
                &root[cli]
            } else {
                &root[api]
            };
            let minutes = x["window_minutes"].as_u64().or_else(|| {
                x["limit_window_seconds"]
                    .as_u64()
                    .filter(|s| s % 60 == 0)
                    .map(|s| s / 60)
            });
            let name = match minutes {
                Some(300) => "five_hour".to_owned(),
                Some(10080) => "seven_day".to_owned(),
                Some(n) => format!("{n}_minutes"),
                None => continue,
            };
            add(&name, x);
        }
    }
    if provider == "codex" && source == "provider_usage" {
        let root = &v["rate_limit"];
        // Null is an explicit non-applicable window. Missing or malformed is unknown.
        let windows: Option<Vec<Option<String>>> = ["primary_window", "secondary_window"]
            .iter()
            .map(|key| match root.get(key) {
                Some(Value::Null) => Some(None),
                Some(x) if x.is_object() => {
                    let seconds = x["limit_window_seconds"].as_u64()?;
                    let name = match seconds {
                        18000 => "five_hour".to_owned(),
                        604800 => "seven_day".to_owned(),
                        n if n > 0 && n % 60 == 0 => format!("{}_minutes", n / 60),
                        _ => return None,
                    };
                    out.iter()
                        .find(|l| l.window == name && l.resets_at.is_some_and(|t| t > at))?;
                    Some(Some(name))
                }
                _ => None,
            })
            .collect();
        if let (Some(windows), Some(allowed), Some(reached)) = (
            windows,
            root["allowed"].as_bool(),
            root["limit_reached"].as_bool(),
        ) {
            let windows: Vec<_> = windows.into_iter().flatten().collect();
            if !windows.is_empty()
                && windows.len() == out.len()
                && windows
                    .iter()
                    .collect::<std::collections::BTreeSet<_>>()
                    .len()
                    == windows.len()
            {
                for l in &mut out {
                    l.applicable_windows = Some(windows.clone());
                    l.allowed = Some(allowed && !reached);
                }
            }
        }
    }
    out
}
pub fn merge<'a>(items: impl Iterator<Item = &'a Limit>, now: DateTime<Utc>) -> Vec<Limit> {
    let mut best: BTreeMap<(&str, &str, &str), Limit> = BTreeMap::new();
    for l in items.filter(|l| l.valid(now)) {
        let key = (l.provider.as_str(), l.account.as_str(), l.window.as_str());
        if best
            .get(&key)
            .is_none_or(|old| l.observed_at > old.observed_at)
        {
            let mut l = l.clone();
            l.refresh(now);
            best.insert(key, l);
        }
    }
    best.into_values().collect()
}
pub fn view(reports: &BTreeMap<String, crate::usage::Report>, now: DateTime<Utc>) -> Value {
    json!({"generated_at":now,"limits":merge(reports.values().flat_map(|r|r.account_limits.iter()),now),
      "unavailable": (["claude","codex","cursor","antigravity"].into_iter().filter(|p| !reports.values().any(|r|r.account_limits.iter().any(|l| l.provider == *p))).collect::<Vec<_>>())})
}
#[derive(Default, Serialize, Deserialize)]
struct Cache {
    next_attempt: Option<DateTime<Utc>>,
    limits: Vec<Limit>,
}
struct Lock(std::path::PathBuf);
impl Drop for Lock {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir(&self.0);
    }
}
fn save(path: &Path, cache: &Cache) -> anyhow::Result<()> {
    let mut file = tempfile::NamedTempFile::new_in(path.parent().unwrap())?;
    serde_json::to_writer(file.as_file_mut(), cache)?;
    file.persist(path)
        .map_err(|_| anyhow::anyhow!("cache write failed"))?;
    Ok(())
}
/// Opt-in only. No refresh tokens, arbitrary hosts, redirects, proxy credentials, or raw response persistence.
pub async fn fetch(home: &Path, host: &str, opts: &Options, report: &mut crate::usage::Report) {
    for (provider, enabled, alias) in [
        ("claude", opts.claude, &opts.claude_account),
        ("codex", opts.codex, &opts.codex_account),
    ] {
        let account = alias.clone().unwrap_or_else(|| format!("host:{host}"));
        for l in report
            .account_limits
            .iter_mut()
            .filter(|l| l.provider == provider)
        {
            l.account = account.clone();
        }
        if !enabled
            || ["five_hour", "seven_day"].iter().all(|window| {
                report.account_limits.iter().any(|l| {
                    l.provider == provider
                        && l.window == *window
                        && report.generated_at - l.observed_at < Duration::minutes(5)
                        && l.resets_at.is_none_or(|t| t > report.generated_at)
                })
            })
        {
            continue;
        }
        if fetch_one(home, provider, &account, report).await.is_err() {
            eprintln!("Plan limits {provider}: unavailable; retained last observation");
        }
    }
    report.generated_at = Utc::now();
    report.account_limits = merge(report.account_limits.iter(), report.generated_at);
}
async fn fetch_one(
    home: &Path,
    provider: &str,
    account: &str,
    report: &mut crate::usage::Report,
) -> anyhow::Result<()> {
    use sha2::Digest;
    let dir = home.join(".cache/omarchy-wall/limits");
    std::fs::create_dir_all(&dir)?;
    let key = format!("{provider}-{:x}", sha2::Sha256::digest(account.as_bytes()));
    let path = dir.join(format!("{key}.json"));
    let lock = dir.join(format!("{key}.lock"));
    std::fs::create_dir(&lock)?;
    let _lock = Lock(lock);
    let mut cache: Cache = if path.exists() {
        serde_json::from_slice(&std::fs::read(&path)?)?
    } else {
        Cache::default()
    };
    report.account_limits.extend(
        cache
            .limits
            .iter()
            .filter(|l| l.provider == provider && l.account == account)
            .cloned(),
    );
    let now = Utc::now();
    if cache.next_attempt.is_some_and(|t| t > now) {
        return Ok(());
    }
    cache.next_attempt = Some(now + Duration::minutes(5));
    save(&path, &cache)?; // Reserve retry deadline even on credentials/network/parse failure.
    let credentials = home.join(if provider == "claude" {
        ".claude/.credentials.json"
    } else {
        ".codex/auth.json"
    });
    anyhow::ensure!(
        std::fs::metadata(&credentials)?.len() <= 1024 * 1024,
        "credential file too large"
    );
    let auth: Value = serde_json::from_slice(&std::fs::read(credentials)?)?;
    let token = if provider == "claude" {
        auth["claudeAiOauth"]["accessToken"].as_str()
    } else {
        auth["tokens"]["access_token"].as_str()
    }
    .ok_or_else(|| anyhow::anyhow!("missing OAuth credential"))?;
    let client = reqwest::Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(std::time::Duration::from_secs(8))
        .build()?;
    let url = if provider == "claude" {
        "https://api.anthropic.com/api/oauth/usage"
    } else {
        "https://chatgpt.com/backend-api/wham/usage"
    };
    let mut req = client.get(url).bearer_auth(token);
    if provider == "claude" {
        req = req.header("anthropic-beta", "oauth-2025-04-20");
    } else if let Some(id) = auth["tokens"]["account_id"].as_str() {
        req = req.header("ChatGPT-Account-Id", id);
    }
    let mut response = req.send().await?;
    if let Some(wait) = response
        .headers()
        .get("retry-after")
        .and_then(|h| h.to_str().ok())
        .and_then(|s| {
            s.parse::<i64>()
                .ok()
                .and_then(Duration::try_seconds)
                .and_then(|d| now.checked_add_signed(d))
                .or_else(|| httpdate::parse_http_date(s).ok().map(DateTime::<Utc>::from))
        })
    {
        cache.next_attempt = Some(wait.max(now + Duration::minutes(5)));
        save(&path, &cache)?;
    }
    anyhow::ensure!(response.status().is_success(), "usage unavailable");
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await? {
        anyhow::ensure!(bytes.len() + chunk.len() <= 1024 * 1024, "usage too large");
        bytes.extend_from_slice(&chunk);
    }
    let v: Value = serde_json::from_slice(&bytes)?;
    let limits = parse(provider, account, &v, now, "provider_usage");
    anyhow::ensure!(!limits.is_empty(), "unsupported usage response");
    cache.limits = limits;
    save(&path, &cache)?;
    report.account_limits.extend(cache.limits);
    Ok(())
}
