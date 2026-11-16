use crate::usage::*;
use chrono::{DateTime, Duration, Utc};
use serde_json::Value;
use std::{
    collections::{BTreeMap, HashSet},
    fs::File,
    io::{BufRead, BufReader},
    path::Path,
};
use walkdir::WalkDir;

fn n(v: &Value, key: &str) -> u64 {
    v[key].as_u64().unwrap_or(0)
}
fn tokens(v: &Value, codex: bool) -> Tokens {
    let input = n(v, "input_tokens");
    let output = n(v, "output_tokens");
    let read = n(
        v,
        if codex {
            "cached_input_tokens"
        } else {
            "cache_read_input_tokens"
        },
    );
    let write = n(v, "cache_creation_input_tokens");
    let input = if codex {
        input.saturating_sub(read)
    } else {
        input
    };
    Tokens {
        input,
        output,
        cache_read: read,
        cache_write: write,
        total: input
            .saturating_add(output)
            .saturating_add(read)
            .saturating_add(write),
    }
}
#[derive(Default)]
pub struct Scan {
    pub malformed: usize,
    pub unreadable: usize,
    pub oversized: usize,
    pub files: usize,
}
/// Never derive titles from prompts; only parse documented metadata/usage fields.
pub fn collect(home: &Path, host: String, now: DateTime<Utc>) -> (Report, Scan) {
    collect_except(home, host, now, &[])
}
/// Skip CLI histories already represented by a validated T3 cache.
pub fn collect_except(
    home: &Path,
    host: String,
    now: DateTime<Utc>,
    excluded: &[String],
) -> (Report, Scan) {
    let mut stats = Scan::default();
    let mut models: BTreeMap<(String, String), Model> = BTreeMap::new();
    let mut seen = HashSet::new();
    let mut limits = None;
    let mut account_limits = Vec::new();
    let mut threads = BTreeMap::new();
    for (provider, dir) in [
        ("claude", home.join(".claude/projects")),
        ("codex", home.join(".codex/sessions")),
    ] {
        if excluded.iter().any(|p| p == provider) || !dir.exists() {
            continue;
        }
        for entry in WalkDir::new(dir).follow_links(false).sort_by_file_name() {
            let Ok(entry) = entry else {
                stats.unreadable += 1;
                continue;
            };
            if !entry.file_type().is_file() || entry.path().extension().is_none_or(|e| e != "jsonl")
            {
                continue;
            }
            let Ok(file) = File::open(entry.path()) else {
                stats.unreadable += 1;
                continue;
            };
            stats.files += 1;
            let mut reader = BufReader::new(file);
            let mut model = "unknown".to_owned();
            let mut previous = Tokens::default();
            let mut session = entry.path().to_string_lossy().into_owned();
            loop {
                let mut bytes = Vec::new();
                let mut oversized = false;
                loop {
                    let Ok(buf) = reader.fill_buf() else {
                        stats.unreadable += 1;
                        break;
                    };
                    if buf.is_empty() {
                        break;
                    }
                    let end = buf.iter().position(|b| *b == b'\n').map(|i| i + 1);
                    let count = end.unwrap_or(buf.len());
                    if bytes.len() + count <= 4 * 1024 * 1024 && !oversized {
                        bytes.extend_from_slice(&buf[..count])
                    } else {
                        oversized = true;
                        bytes.clear()
                    }
                    reader.consume(count);
                    if end.is_some() {
                        break;
                    }
                }
                if oversized {
                    stats.oversized += 1;
                    continue;
                }
                if bytes.is_empty() {
                    break;
                }
                let Ok(v) = serde_json::from_slice::<LogMetadata>(&bytes) else {
                    stats.malformed += 1;
                    continue;
                };
                let v = serde_json::to_value(v).unwrap_or_default();
                if v["type"] == "session_meta"
                    && let Some(s) = v["payload"]["id"].as_str()
                {
                    session = s.to_owned()
                }
                if v["type"] == "session_meta"
                    && v["payload"]["id"].as_str().is_some()
                    && let Some(title) = v["payload"]["title"].as_str()
                    && let Ok(status) =
                        serde_json::from_value::<ThreadStatus>(v["payload"]["status"].clone())
                {
                    threads.insert(
                        session.clone(),
                        Thread {
                            id: session.clone(),
                            title: title.chars().take(64).collect(),
                            status,
                            provider: Some(provider.into()),
                            model: None,
                            machine: None,
                            started_at: None,
                            ended_at: None,
                            duration_s: None,
                        },
                    );
                }
                if let Some(m) = v["payload"]["model"].as_str() {
                    model = m.to_owned()
                }
                let ts = v["timestamp"]
                    .as_str()
                    .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                    .map(|d| d.with_timezone(&Utc));
                if provider == "claude"
                    && let Some(t) = ts.filter(|t| *t <= now)
                {
                    account_limits.extend(crate::limits::parse(
                        "claude",
                        &format!("host:{host}"),
                        &v["rate_limits"],
                        t,
                        "claude_log",
                    ));
                    account_limits = crate::limits::merge(account_limits.iter(), now);
                }
                let (usage, id, m) = if provider == "claude" {
                    let msg = &v["message"];
                    if msg["usage"].is_null() {
                        continue;
                    }
                    let Some(id) = msg["id"].as_str() else {
                        continue;
                    };
                    (
                        tokens(&msg["usage"], false),
                        format!("claude:{id}:{}", v["requestId"].as_str().unwrap_or("")),
                        msg["model"].as_str().unwrap_or("unknown").to_owned(),
                    )
                } else {
                    if v["type"] != "event_msg" || v["payload"]["type"] != "token_count" {
                        continue;
                    }
                    let p = &v["payload"];
                    if let Some(t) = ts.filter(|t| *t <= now) {
                        account_limits.extend(crate::limits::parse(
                            "codex",
                            &format!("host:{host}"),
                            &p["rate_limits"],
                            t,
                            "codex_log",
                        ));
                        account_limits = crate::limits::merge(account_limits.iter(), now);
                    }
                    let total = &p["info"]["total_token_usage"];
                    if total.is_null() {
                        continue;
                    }
                    let current = tokens(total, true);
                    let delta = Tokens {
                        input: current.input.saturating_sub(previous.input),
                        output: current.output.saturating_sub(previous.output),
                        cache_read: current.cache_read.saturating_sub(previous.cache_read),
                        cache_write: 0,
                        total: current.total.saturating_sub(previous.total),
                    };
                    previous = current;
                    if let Some(t) = ts
                        && now - t < Duration::hours(5)
                        && t <= now
                        && let Some(l) = parse_limits(&p["rate_limits"], t)
                        && limits.as_ref().is_none_or(|(old, _)| t > *old)
                    {
                        limits = Some((t, l));
                    }
                    (delta, format!("codex:{session}:{}", total), model.clone())
                };
                let Some(ts) = ts else { continue };
                if ts > now || ts < now - Duration::days(7) || !seen.insert(id) || usage.total == 0
                {
                    continue;
                }
                let item = models
                    .entry((provider.to_owned(), m.clone()))
                    .or_insert(Model {
                        model: m,
                        label: None,
                        tokens_today: Tokens::default(),
                        tokens_week: Tokens::default(),
                        requests_today: 0,
                        requests_week: 0,
                        cost_today_usd: None,
                        cost_week_usd: None,
                    });
                item.tokens_week.add(&usage);
                item.requests_week += 1;
                if ts.date_naive() == now.date_naive() {
                    item.tokens_today.add(&usage);
                    item.requests_today += 1
                }
            }
        }
    }
    let providers = ["claude", "codex"]
        .iter()
        .map(|p| Provider {
            id: p.to_string(),
            label: None,
            sources: vec![
                if *p == "claude" {
                    "claude-code"
                } else {
                    "codex-cli"
                }
                .into(),
            ],
            models: models
                .iter()
                .filter(|((id, _), _)| id == p)
                .map(|(_, m)| m.clone())
                .collect(),
            limits: if *p == "codex" {
                limits.as_ref().map(|(_, l)| l.clone())
            } else {
                None
            },
        })
        .collect();
    (
        Report {
            account_limits,
            t3: None,
            schema: "omarchy-wall.usage/1".into(),
            generated_at: now,
            host,
            providers,
            threads: threads.into_values().take(256).collect(),
            machine: None,
            mock: None,
        },
        stats,
    )
}
fn parse_limits(v: &Value, at: DateTime<Utc>) -> Option<Limits> {
    let window = |x: &Value, minutes: u64| {
        if x["window_minutes"].as_u64() != Some(minutes) {
            return None;
        }
        Some(Window {
            used_pct: x["used_percent"].as_f64()?.clamp(0.0, 100.0),
            resets_at: x["resets_at"]
                .as_i64()
                .and_then(|s| DateTime::from_timestamp(s, 0))
                .or_else(|| {
                    x["resets_in"]
                        .as_i64()
                        .and_then(Duration::try_seconds)
                        .and_then(|d| at.checked_add_signed(d))
                }),
        })
    };
    let five_hour = window(&v["primary"], 300);
    let weekly = window(&v["secondary"], 10080);
    if five_hour.is_none() && weekly.is_none() {
        return None;
    }
    let limit_hit = [&five_hour, &weekly]
        .iter()
        .filter_map(|x| x.as_ref())
        .any(|w| w.used_pct >= 100.0);
    Some(Limits {
        five_hour,
        weekly,
        limit_hit,
        limit_hit_until: None,
        estimated: false,
    })
}

/// Explicit operator-supplied API prices per million tokens; never a subscription bill.
#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Price {
    pub input: f64,
    pub output: f64,
    pub cache_read: f64,
    pub cache_write: f64,
}
pub fn price_report(report: &mut Report, prices: &BTreeMap<String, Price>) -> anyhow::Result<()> {
    for price in prices.values() {
        anyhow::ensure!(
            [
                price.input,
                price.output,
                price.cache_read,
                price.cache_write
            ]
            .iter()
            .all(|v| v.is_finite() && *v >= 0.0),
            "invalid prices"
        );
    }
    for provider in &mut report.providers {
        for model in &mut provider.models {
            if let Some(p) = prices.get(&model.model) {
                let cost = |t: &Tokens| {
                    (t.input as f64 * p.input
                        + t.output as f64 * p.output
                        + t.cache_read as f64 * p.cache_read
                        + t.cache_write as f64 * p.cache_write)
                        / 1_000_000.0
                };
                model.cost_today_usd = Some(cost(&model.tokens_today));
                model.cost_week_usd = Some(cost(&model.tokens_week));
            }
        }
    }
    Ok(())
}

// serde skips all unlisted fields without constructing message content values.
#[derive(serde::Deserialize, serde::Serialize, Default)]
#[serde(default)]
struct LogMetadata {
    r#type: String,
    timestamp: Option<String>,
    #[serde(rename = "requestId")]
    request_id: Option<String>,
    payload: PayloadMetadata,
    message: MessageMetadata,
    rate_limits: Value,
}
#[derive(serde::Deserialize, serde::Serialize, Default)]
#[serde(default)]
struct PayloadMetadata {
    r#type: Option<String>,
    id: Option<String>,
    model: Option<String>,
    title: Option<String>,
    status: Option<String>,
    info: Value,
    rate_limits: Value,
}
#[derive(serde::Deserialize, serde::Serialize, Default)]
#[serde(default)]
struct MessageMetadata {
    id: Option<String>,
    model: Option<String>,
    usage: Value,
}
