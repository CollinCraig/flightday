//! Allowlisted T3 metadata only. Never query message, event, turn-item, or payload tables.
use crate::usage::{Model, Provider, Report, Tokens};
use chrono::{DateTime, Duration, Utc};
use rusqlite::{Connection, OpenFlags};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    path::Path,
};
use utoipa::ToSchema;

#[derive(Clone, Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Options {
    pub include_titles: bool,
    pub include_details: bool,
}
#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Summary {
    pub activity_available: bool,
    pub running: usize,
    pub idle: usize,
    pub finished_today: usize,
    #[serde(default)]
    pub finished_7d: usize,
    #[serde(default)]
    pub threads_today: Vec<ThreadCount>,
    #[serde(default)]
    pub active_machines: Option<usize>,
    #[serde(default)]
    pub prs_opened_today: Option<usize>,
    #[serde(default)]
    pub prs_opened_7d: Option<usize>,

    pub agents: Vec<Agent>,
    pub prs: Vec<PullRequest>,
    pub caveats: Vec<String>,
}
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ThreadCount {
    pub provider: String,
    pub model: String,
    pub count: usize,
}
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Agent {
    pub id: String,
    pub thread_id: String,
    pub status: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub project_title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    pub machine: String,
    pub started_at: Option<DateTime<Utc>>,
    pub ended_at: Option<DateTime<Utc>>,
}
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct PullRequest {
    pub thread_id: String,
    pub url: String,
    pub state: Option<String>,
}
impl Summary {
    pub fn validate(&self) -> bool {
        self.threads_today.len() <= 256
            && self
                .threads_today
                .iter()
                .all(|t| t.provider.len() <= 128 && t.model.len() <= 128)
            && self.agents.len() <= 256
            && self.prs.len() <= 256
            && self.caveats.len() <= 16
            && self.caveats.iter().all(|s| s.len() <= 256)
            && self.agents.iter().all(|a| {
                a.id.len() <= 128
                    && a.thread_id.len() <= 128
                    && a.machine.len() <= 64
                    && [
                        a.title.as_ref(),
                        a.project_title.as_ref(),
                        a.provider.as_ref(),
                        a.model.as_ref(),
                    ]
                    .into_iter()
                    .flatten()
                    .all(|s| s.len() <= 256)
                    && ["running", "finished", "error"].contains(&a.status.as_str())
            })
            && self.prs.iter().all(|p| {
                p.thread_id.len() <= 128
                    && p.url.len() <= 2048
                    && p.url.starts_with("https://")
                    && p.state.as_ref().is_none_or(|s| s.len() <= 32)
            })
    }
}
fn safe_id(s: &str) -> String {
    use sha2::Digest;
    if s.len() <= 128 {
        s.to_owned()
    } else {
        format!("sha256:{:x}", sha2::Sha256::digest(s.as_bytes()))
    }
}
fn short(s: &str) -> String {
    s.chars().take(64).collect()
}
fn time(s: Option<&str>) -> Option<DateTime<Utc>> {
    s.and_then(|s| DateTime::parse_from_rfc3339(s).ok())
        .map(|t| t.with_timezone(&Utc))
}

// SQL identifiers come ONLY from these static call sites, never from source data.
fn rows(
    db: &Connection,
    table: &str,
    wanted: &[&str],
) -> anyhow::Result<Vec<BTreeMap<String, String>>> {
    let mut q = db.prepare(&format!("PRAGMA table_info({table})"))?;
    let cols = q
        .query_map([], |r| r.get::<_, String>(1))?
        .collect::<Result<BTreeSet<_>, _>>()?;
    anyhow::ensure!(!cols.is_empty(), "missing metadata table");
    let required: &[&str] = match table {
        "orchestration_v2_projection_threads" => &["thread_id"],
        "orchestration_v2_projection_runs" => &[
            "run_id",
            "thread_id",
            "status",
            "requested_at",
            "completed_at",
        ],
        _ => &[],
    };
    anyhow::ensure!(
        required.iter().all(|c| cols.contains(*c)),
        "missing required metadata columns"
    );
    let selected: Vec<_> = wanted.iter().filter(|c| cols.contains(**c)).collect();
    anyhow::ensure!(!selected.is_empty(), "unknown columns");
    let mut q = db.prepare(&format!(
        "SELECT {} FROM {table} LIMIT 100001",
        selected
            .iter()
            .map(|s| format!("\"{s}\""))
            .collect::<Vec<_>>()
            .join(",")
    ))?;
    let out = q
        .query_map([], |r| {
            let mut m = BTreeMap::new();
            for (i, c) in selected.iter().enumerate() {
                if let Ok(s) = r.get::<_, String>(i) {
                    m.insert((***c).to_owned(), s);
                }
            }
            Ok(m)
        })?
        .collect::<Result<Vec<_>, _>>()?;
    anyhow::ensure!(out.len() <= 100000, "too many rows");
    Ok(out)
}
fn field<'a>(r: &'a BTreeMap<String, String>, k: &str) -> Option<&'a str> {
    r.get(k).map(String::as_str)
}
fn activity(
    path: &Path,
    host: &str,
    now: DateTime<Utc>,
    options: &Options,
    out: &mut Summary,
) -> anyhow::Result<()> {
    // Copy database and WAL without opening the live database through SQLite. SQLite locks
    // and any SHM recovery are confined to this private temporary snapshot.
    let tmp = tempfile::tempdir()?;
    let dest = tmp.path().join("state.sqlite");
    let wal = path.with_file_name("statev2.sqlite-wal");
    let signature = |p: &Path| {
        std::fs::metadata(p)
            .ok()
            .map(|m| (m.len(), m.modified().ok()))
    };
    let before = (signature(path), signature(&wal));
    anyhow::ensure!(
        !std::fs::symlink_metadata(path)?.file_type().is_symlink(),
        "symlink"
    );
    std::fs::copy(path, &dest)?;
    if wal.exists() {
        anyhow::ensure!(
            !std::fs::symlink_metadata(&wal)?.file_type().is_symlink(),
            "symlink"
        );
        std::fs::copy(&wal, tmp.path().join("state.sqlite-wal"))?;
    }
    anyhow::ensure!(
        before == (signature(path), signature(&wal)),
        "snapshot changed"
    );
    let uri = format!(
        "{}?mode=ro",
        reqwest::Url::from_file_path(&dest).map_err(|_| anyhow::anyhow!("path"))?
    );
    let db = Connection::open_with_flags(
        uri,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_URI,
    )?;
    let mut thread_cols = vec!["thread_id", "project_id", "default_provider", "deleted_at"];
    if options.include_titles {
        thread_cols.push("title");
    }
    let threads = rows(&db, "orchestration_v2_projection_threads", &thread_cols)?;
    let mut runs = rows(
        &db,
        "orchestration_v2_projection_runs",
        &[
            "run_id",
            "thread_id",
            "provider",
            "status",
            "requested_at",
            "completed_at",
        ],
    )?;
    // Child threads already have their own run; count only embedded/native subagents here.
    if let Ok(subagents) = rows(
        &db,
        "orchestration_v2_projection_subagents",
        &[
            "subagent_id",
            "thread_id",
            "child_thread_id",
            "provider",
            "status",
            "started_at",
            "completed_at",
        ],
    ) {
        for mut r in subagents {
            if field(&r, "child_thread_id").is_some_and(|s| !s.is_empty()) {
                continue;
            }
            if let Some(id) = r.remove("subagent_id") {
                r.insert("run_id".into(), format!("subagent:{id}"));
            }
            if let Some(start) = r.remove("started_at") {
                r.insert("requested_at".into(), start);
            }
            runs.push(r);
        }
    }
    let projects = if options.include_titles {
        rows(&db, "projection_projects", &["project_id", "title"]).unwrap_or_default()
    } else {
        vec![]
    };
    let projects: BTreeMap<_, _> = projects
        .iter()
        .filter_map(|r| Some((field(r, "project_id")?, field(r, "title")?)))
        .collect();
    let threads: BTreeMap<_, _> = threads
        .iter()
        .filter(|r| field(r, "deleted_at").is_none())
        .filter_map(|r| Some((field(r, "thread_id")?, r)))
        .collect();
    let mut active = BTreeSet::new();
    let mut today: BTreeMap<(String, String), BTreeSet<String>> = BTreeMap::new();
    for r in runs {
        let (Some(id), Some(tid), Some(status)) = (
            field(&r, "run_id"),
            field(&r, "thread_id"),
            field(&r, "status"),
        ) else {
            continue;
        };
        let Some(t) = threads.get(tid) else { continue };
        let ended = time(field(&r, "completed_at"));
        let model = db.query_row("SELECT json_extract(payload_json,'$.modelSelection.model') FROM orchestration_v2_projection_runs WHERE run_id=?",[id],|r|r.get::<_,Option<String>>(0)).ok().flatten().map(|s|short(&s));
        if time(field(&r, "requested_at"))
            .is_some_and(|t| t <= now && t.date_naive() == now.date_naive())
        {
            today
                .entry((
                    field(&r, "provider").unwrap_or("unknown").into(),
                    model.clone().unwrap_or("unknown".into()),
                ))
                .or_default()
                .insert(tid.to_owned());
        }
        let running = status == "running";
        let terminal = ["completed", "failed", "cancelled", "interrupted"].contains(&status);
        if running {
            out.running += 1;
            active.insert(tid.to_owned());
        }
        if terminal && ended.is_some_and(|e| e <= now && e >= now - Duration::days(7)) {
            out.finished_7d += 1;
        }
        if terminal && ended.is_some_and(|e| e <= now && e.date_naive() == now.date_naive()) {
            out.finished_today += 1;
        }
        if !(running
            || terminal && ended.is_some_and(|e| e <= now && e >= now - Duration::hours(24)))
        {
            continue;
        }
        if !options.include_details {
            continue;
        }
        out.agents.push(Agent {
            id: safe_id(id),
            thread_id: safe_id(tid),
            status: if running {
                "running"
            } else if status == "failed" {
                "error"
            } else {
                "finished"
            }
            .into(),
            title: field(t, "title").map(short),
            project_title: field(t, "project_id")
                .and_then(|p| projects.get(p))
                .map(|s| short(s)),
            provider: field(&r, "provider").map(short),
            model,
            machine: host.into(),
            started_at: time(field(&r, "requested_at")),
            ended_at: ended,
        });
    }
    out.idle = threads.len().saturating_sub(active.len());
    out.threads_today = today
        .into_iter()
        .map(|((provider, model), ids)| ThreadCount {
            provider,
            model,
            count: ids.len(),
        })
        .collect();
    // Count recently reachable, unfenced, unexpired peers; include the collector itself.
    out.active_machines = db.query_row(
        "SELECT count(*) FROM peer_environment_links WHERE fenced=0 AND julianday(last_reached_at) BETWEEN julianday(?1) AND julianday(?2) AND (expires_at IS NULL OR julianday(expires_at)>julianday(?2))",
        [(now-Duration::minutes(10)).to_rfc3339(),now.to_rfc3339()], |r|r.get::<_,i64>(0)).ok().map(|n|n as usize+1);
    // Snapshot creation time is PR opening time; linked_at is deliberately NOT used.
    for (days, dest) in [(0, &mut out.prs_opened_today), (7, &mut out.prs_opened_7d)] {
        let since = if days == 0 {
            now.date_naive().and_hms_opt(0, 0, 0).unwrap().and_utc()
        } else {
            now - Duration::days(7)
        };
        *dest = db.query_row("SELECT CASE WHEN count(*) != count(julianday(COALESCE(json_extract(snapshot_json,'$.createdAt'),json_extract(snapshot_json,'$.created_at')))) THEN NULL ELSE count(DISTINCT CASE WHEN julianday(COALESCE(json_extract(snapshot_json,'$.createdAt'),json_extract(snapshot_json,'$.created_at'))) BETWEEN julianday(?1) AND julianday(?2) THEN url END) END FROM projection_thread_pull_requests",
            [since.to_rfc3339(),now.to_rfc3339()],|r|r.get::<_,Option<i64>>(0)).ok().flatten().map(|n|n as usize);
    }
    if !options.include_details {
        out.activity_available = true;
        return Ok(());
    }
    out.agents.sort_by(|a, b| {
        (b.status == "running", b.started_at).cmp(&(a.status == "running", a.started_at))
    });
    if out.agents.len() > 256 {
        out.caveats
            .push("Agent list truncated to 256; counts include all runs".into());
        out.agents.truncate(256);
    }
    // Read only URL/state scalar leaves, including the v2 metadata representation.
    let mut prs = BTreeMap::<(String, String), Option<String>>::new();
    for sql in [
        "SELECT thread_id,url,json_extract(snapshot_json,'$.state') FROM projection_thread_pull_requests LIMIT 100001",
        "SELECT t.thread_id,json_extract(p.value,'$.url'),json_extract(p.value,'$.snapshot.state') FROM orchestration_v2_projection_threads t,json_each(t.payload_json,'$.pullRequests') p LIMIT 100001",
        "SELECT thread_id,json_extract(payload_json,'$.linkedPullRequest.url'),NULL FROM orchestration_v2_projection_threads LIMIT 100001",
        "SELECT thread_id,json_extract(payload_json,'$.branchPullRequest.url'),NULL FROM orchestration_v2_projection_threads LIMIT 100001",
    ] {
        if let Ok(mut q) = db.prepare(sql)
            && let Ok(rows) = q.query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, Option<String>>(2)?,
                ))
            })
        {
            for (tid, url, state) in rows.flatten() {
                if !threads.contains_key(tid.as_str())
                    || !url.starts_with("https://")
                    || url.len() > 2048
                {
                    continue;
                }
                let state = state
                    .filter(|s| ["open", "closed", "merged"].contains(&s.to_lowercase().as_str()));
                prs.entry((tid, url))
                    .and_modify(|old| {
                        if state.is_some() {
                            *old = state.clone();
                        }
                    })
                    .or_insert(state);
            }
        }
    }
    out.prs = prs
        .into_iter()
        .filter(|(_, s)| s.as_ref().is_none_or(|s| s.eq_ignore_ascii_case("open")))
        .take(256)
        .map(|((tid, url), state)| PullRequest {
            thread_id: safe_id(&tid),
            url,
            state,
        })
        .collect();
    out.activity_available = true;
    Ok(())
}

type CacheRecord = (String, String, DateTime<Utc>, Tokens);
pub(crate) struct CacheAccumulator {
    pub(crate) records: BTreeMap<String, CacheRecord>,
    pub(crate) providers: BTreeSet<String>,
    pub(crate) now: DateTime<Utc>,
}
impl CacheAccumulator {
    pub(crate) fn row(
        &mut self,
        row: &Value,
        p: &str,
        names: &[Value],
        cursor: bool,
        occurrences: &mut BTreeMap<String, u64>,
    ) -> anyhow::Result<()> {
        let now = self.now;
        anyhow::ensure!(self.records.len() < 100_000, "cache record budget exceeded");
        let a = row.as_array().ok_or_else(|| anyhow::anyhow!("row"))?;
        anyhow::ensure!(a.len() >= if cursor { 9 } else { 11 }, "short row");
        let ts = a[0]
            .as_i64()
            .and_then(DateTime::from_timestamp_millis)
            .ok_or_else(|| anyhow::anyhow!("timestamp"))?;
        let model = a[1]
            .as_u64()
            .and_then(|i| names.get(i as usize))
            .and_then(Value::as_str)
            .ok_or_else(|| anyhow::anyhow!("model"))?;
        anyhow::ensure!(model.len() <= 128, "model length");
        let nums = (3..=6)
            .map(|i| a[i].as_u64().ok_or_else(|| anyhow::anyhow!("tokens")))
            .collect::<anyhow::Result<Vec<_>>>()?;
        if ts > now || ts < now - Duration::days(7) || model == "<synthetic>" {
            return Ok(());
        }
        let tokens = Tokens {
            input: nums[0],
            cache_read: nums[1],
            cache_write: nums[2],
            output: nums[3],
            total: nums.iter().fold(0u64, |a, b| a.saturating_add(*b)),
        };
        let dedupe = a[8]
            .as_str()
            .map(|k| format!("{p}:{k}"))
            .unwrap_or_else(|| {
                let key = format!(
                    "{p}:{}:{ts}:{model}:{}:{}:{}:{}:{}",
                    a[2],
                    nums[0],
                    nums[1],
                    nums[2],
                    nums[3],
                    if cursor {
                        0
                    } else {
                        a[7].as_u64().unwrap_or(0)
                    }
                );
                let occurrence = occurrences.entry(key.clone()).or_default();
                *occurrence += 1;
                format!("{key}:{occurrence}")
            });
        // Repeated Claude records may carry more complete counters; merge maxima.
        self.records
            .entry(dedupe)
            .and_modify(|r| {
                r.3.input = r.3.input.max(tokens.input);
                r.3.output = r.3.output.max(tokens.output);
                r.3.cache_read = r.3.cache_read.max(tokens.cache_read);
                r.3.cache_write = r.3.cache_write.max(tokens.cache_write);
                r.3.total =
                    r.3.input
                        .saturating_add(r.3.output)
                        .saturating_add(r.3.cache_read)
                        .saturating_add(r.3.cache_write);
            })
            .or_insert((p.into(), model.into(), ts, tokens));
        Ok(())
    }
    pub(crate) fn finish(self) -> anyhow::Result<BTreeMap<String, Vec<Model>>> {
        let mut grouped: BTreeMap<(String, String), Model> = BTreeMap::new();
        for (p, m, ts, t) in self.records.into_values() {
            let x = grouped.entry((p, m.clone())).or_insert(Model {
                model: m,
                label: None,
                tokens_today: Tokens::default(),
                tokens_week: Tokens::default(),
                requests_today: 0,
                requests_week: 0,
                cost_today_usd: None,
                cost_week_usd: None,
            });
            x.tokens_week.add(&t);
            x.requests_week += 1;
            if ts.date_naive() == self.now.date_naive() {
                x.tokens_today.add(&t);
                x.requests_today += 1;
            }
        }
        Ok(self
            .providers
            .into_iter()
            .map(|p| {
                let models = grouped
                    .iter()
                    .filter(|((id, _), _)| id == &p)
                    .map(|(_, m)| m.clone())
                    .take(64)
                    .collect();
                (p, models)
            })
            .collect())
    }
}
pub fn collect(home: &Path, report: &mut Report, options: &Options) {
    let dir = home.join(".t3/userdata");
    if !dir.is_dir() {
        return;
    }
    let mut summary = Summary::default();
    for (file, cursor) in [
        ("usage-scan-cache-v15.json", false),
        ("usage-cursor-account-cache-v1.json", true),
    ] {
        match crate::t3_cache::read_models(&dir.join(file), cursor, report.generated_at) {
            Ok(providers) => {
                for (id, models) in providers {
                    if models.is_empty() {
                        continue;
                    }
                    let limits = report
                        .providers
                        .iter()
                        .find(|p| p.id == id)
                        .and_then(|p| p.limits.clone());
                    report.providers.retain(|p| p.id != id);
                    report.providers.push(Provider {
                        id,
                        label: None,
                        sources: vec!["t3".into()],
                        models,
                        limits,
                    });
                }
                summary.caveats.push(format!(
                    "{file}: cached observation; coverage and freshness may be incomplete"
                ));
            }
            Err(_) => summary.caveats.push(format!(
                "{file}: unavailable or unsupported; CLI fallback retained"
            )),
        }
    }
    if activity(
        &dir.join("statev2.sqlite"),
        &report.host,
        report.generated_at,
        options,
        &mut summary,
    )
    .is_err()
    {
        summary.activity_available = false;
        summary.agents.clear();
        summary.running = 0;
        summary.idle = 0;
        summary.finished_today = 0;
        summary.finished_7d = 0;
        summary.threads_today.clear();
        summary
            .caveats
            .push("T3 activity unavailable: metadata schema or snapshot changed".into());
    }
    summary
        .caveats
        .push("Models use only modelSelection.model; unknown metadata stays unavailable".into());
    report.t3 = Some(summary);
}
pub fn events(old: Option<&Summary>, new: Option<&Summary>, host: &str) -> Vec<Value> {
    let (Some(old), Some(new)) = (old, new) else {
        return vec![];
    };
    if !old.activity_available || !new.activity_available {
        return vec![];
    }
    let mut events = vec![];
    for a in &new.agents {
        let previous = old.agents.iter().find(|x| x.id == a.id);
        let topic = if a.status == "running" && previous.is_none() {
            Some("agent_started")
        } else if a.status != "running" && previous.is_some_and(|p| p.status == "running") {
            Some("agent_finished")
        } else {
            None
        };
        if let Some(topic) = topic {
            events.push(json!({"topic":topic,"data":{"host":host,"agent":a}}));
        }
    }
    events
}
