//! Disabled by absence of `[agent]`. One serial worker, durable reserve-before-dispatch.
pub mod contract;
pub mod ha;
pub mod pairing;
pub mod policy;
pub mod projection;
pub mod relay;
pub mod relay_double;
pub mod service;
pub mod signing;
mod vectors;
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    fs::{File, OpenOptions},
    io::Write,
    path::{Path, PathBuf},
};
#[derive(Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Config {
    pub relay_url: String,
    pub device_key_file: PathBuf,
    pub ha_token_file: PathBuf,
    #[serde(default)]
    pub entities: Option<ha::Targets>,
    #[serde(default)]
    pub result_key_file: Option<PathBuf>,
    #[serde(default)]
    pub result_kid: Option<String>,
}
#[derive(Serialize, Deserialize, Clone)]
struct Row {
    id: String,
    hash: String,
    nonce: String,
    family: String,
    at: DateTime<Utc>,
    result: Value,
    event: policy::Event,
    #[serde(default)]
    extra_events: Vec<policy::Event>,
    #[serde(default)]
    params: Value,
    #[serde(default)]
    undo_of: Value,
}
pub struct Ledger {
    dir: PathBuf,
    rows: Vec<Row>,
    _lock: File,
}
impl Ledger {
    pub fn open(dir: &Path) -> anyhow::Result<Self> {
        std::fs::create_dir_all(dir)?;
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(dir.join("worker.lock"))?;
        lock.try_lock()?;
        let rows = match std::fs::read(dir.join("seen.json")) {
            Ok(b) => serde_json::from_slice::<Vec<Row>>(&b)
                .map_err(|_| anyhow::anyhow!("invalid agent ledger"))?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => vec![],
            Err(_) => anyhow::bail!("unavailable agent ledger"),
        };
        Ok(Self {
            dir: dir.into(),
            rows,
            _lock: lock,
        })
    }
    fn save(&mut self) -> anyhow::Result<()> {
        self.rows.retain(|r| r.at > Utc::now() - Duration::days(8));
        let mut tmp = tempfile::NamedTempFile::new_in(&self.dir)?;
        tmp.write_all(&serde_json::to_vec(&self.rows)?)?;
        tmp.as_file().sync_all()?;
        tmp.persist(self.dir.join("seen.json"))?;
        File::open(&self.dir)?.sync_all()?;
        Ok(())
    }
    pub fn events(&self) -> Vec<policy::Event> {
        self.rows
            .iter()
            .flat_map(|r| std::iter::once(r.event.clone()).chain(r.extra_events.iter().cloned()))
            .collect()
    }
    pub fn duplicate(&self, e: &Value, now: DateTime<Utc>) -> Option<Value> {
        let id = e["id"].as_str()?;
        let h = contract::hash(&e["body"]);
        if let Some(row) = self.rows.iter().find(|r| r.id == id) {
            return Some(
                if row.hash == h && row.family == e["agent"]["grantFamily"] {
                    row.result.clone()
                } else {
                    contract::result(&e["body"]["id"], "id_conflict", "low", now)
                },
            );
        }
        if self.rows.iter().any(|r| {
            r.family == e["agent"]["grantFamily"]
                && r.nonce == e["body"]["nonce"]
                && r.at > now - Duration::hours(24)
        }) {
            return Some(contract::result(
                &e["body"]["id"],
                "nonce_reused",
                "low",
                now,
            ));
        }
        None
    }
    fn reserve(
        &mut self,
        e: &Value,
        agent: &str,
        result: Value,
        will_execute: bool,
    ) -> anyhow::Result<usize> {
        let r = &e["body"];
        let at = Utc::now();
        self.rows.push(Row {
            id: e["id"].as_str().unwrap().into(),
            hash: contract::hash(r),
            nonce: r["nonce"].as_str().unwrap().into(),
            family: e["agent"]["grantFamily"].as_str().unwrap().into(),
            at,
            result: result.clone(),
            undo_of: r["undoOf"].clone(),
            params: if contract::valid_schema("action-request", r) {
                let mut params = r["params"].clone();
                params.as_object_mut().unwrap().remove("text");
                params
            } else {
                json!({})
            },
            extra_events: vec![],
            event: policy::Event {
                at,
                agent: agent.into(),
                action: r["action"]
                    .as_str()
                    .filter(|a| policy::ACTIONS.contains(a))
                    .unwrap_or("unknown")
                    .into(),
                code: result["code"].as_str().unwrap_or("invalid").into(),
                period: r["params"]["period"].as_str().unwrap_or("").into(),
                delta: r["params"]["delta"].as_f64().unwrap_or(0.),
                reserved: will_execute,
            },
        });
        self.save()?;
        Ok(self.rows.len() - 1)
    }
}
pub struct Executor {
    pub ledger: Ledger,
    pub ha: ha::Ha,
    pub agents: Vec<policy::Agent>,
}
impl Executor {
    pub async fn process(&mut self, e: &Value) -> anyhow::Result<Value> {
        let now = Utc::now();
        if let Some(r) = self.ledger.duplicate(e, now) {
            return Ok(r);
        }
        let request = &e["body"];
        // Invalid transport records cannot reach service dispatch. Malformed IDs are left unacked.
        anyhow::ensure!(
            e["id"].is_string()
                && request["nonce"].is_string()
                && e["agent"]["grantFamily"].is_string(),
            "invalid_envelope"
        );
        let agent = self
            .agents
            .iter()
            .find(|a| {
                a.grant_families
                    .iter()
                    .any(|f| e["agent"]["grantFamily"] == *f)
            })
            .cloned();
        if let Some(a) = &agent
            && self.ledger.rows.iter().any(|row| {
                row.event.agent == a.id
                    && row.nonce == request["nonce"]
                    && row.at > now - Duration::hours(24)
            })
        {
            return Ok(contract::result(
                &request["id"],
                "nonce_reused",
                "never",
                now,
            ));
        }
        let mut live = None;
        let validation = contract::validate("envelope", e, now, &json!({"staging":false}));
        let mut out = if let Err(code) = validation {
            contract::result(
                &request["id"],
                if request.get("domain").is_some() || request["params"].get("domain").is_some() {
                    "never_tier"
                } else if !policy::ACTIONS.contains(&request["action"].as_str().unwrap_or("")) {
                    "unknown_action"
                } else {
                    code
                },
                "low",
                now,
            )
        } else if let Some(a) = &agent {
            match self.ha.read(a).await {
                Ok(mut l) => {
                    l.received_at = contract::time(&e["receivedAt"]);
                    l.grant_expires_at = contract::time(&e["agent"]["grantExpiresAt"]);
                    let r = policy::decide(request, &l, a, &self.ledger.events(), Utc::now());
                    live = Some(l);
                    r
                }
                Err(_) => contract::result(&request["id"], "ha_unavailable", "low", now),
            }
        } else {
            contract::result(&request["id"], "agent_disabled", "low", now)
        };
        let original = if request["action"] == "undo" {
            self.ledger
                .rows
                .iter()
                .find(|row| {
                    row.id == request["undoOf"].as_str().unwrap_or("")
                        && row.family == e["agent"]["grantFamily"]
                        && row.result["undo"]["available"] == true
                })
                .map(|row| row.result.clone())
        } else {
            None
        };
        if let Some(original) = &original
            && out["code"] == "undo_unavailable"
            && let (Some(l), Some(a)) = (&live, &agent)
        {
            out = match self.ha.restore_request(request, original, l) {
                Ok(restore) => {
                    let mut identity = a.clone();
                    if original["tier"] == "medium" {
                        identity.ask_first = true;
                    }
                    policy::decide(&restore, l, &identity, &self.ledger.events(), now)
                }
                Err(_) => contract::result(&request["id"], "undo_unavailable", "low", now),
            };
        }
        if out["status"] == "pending_confirm" {
            let waiting: Vec<_> = self
                .ledger
                .rows
                .iter()
                .filter(|row| {
                    row.event.agent == agent.as_ref().map(|a| a.id.as_str()).unwrap_or("unknown")
                        && row.result["status"] == "pending_confirm"
                        && contract::time(&row.result["confirm"]["expiresAt"])
                            .is_some_and(|t| t > now)
                })
                .collect();
            if waiting.len() >= 3
                || waiting
                    .iter()
                    .any(|row| row.event.action == request["action"])
            {
                out = contract::result(&request["id"], "rate_limited", "medium", now);
            }
        }
        let execute = out["status"] == "done";
        // A crash after this reservation produces a fixed failed receipt, never a repeated HA call.
        // Physical exactly-once cannot be proven across HA + disk: ambiguous outcomes fail closed.
        let reservation = if execute {
            let mut r = contract::result(&request["id"], "state_changed", "low", now);
            r["status"] = json!("failed");
            r["message"] = json!(
                "Execution was interrupted. Check the house before requesting another action."
            );
            r
        } else {
            out.clone()
        };
        let history = self.ledger.events();
        let index = self.ledger.reserve(
            e,
            agent.as_ref().map(|a| a.id.as_str()).unwrap_or("unknown"),
            reservation,
            execute,
        )?;
        if execute {
            if let Some(original) = &original
                && let Some(live) = &live
                && let Ok(restore) = self.ha.restore_request(request, original, live)
            {
                self.ledger.rows[index].event.action =
                    restore["action"].as_str().unwrap_or("undo").into();
                self.ledger.rows[index].event.period =
                    restore["params"]["period"].as_str().unwrap_or("").into();
                self.ledger.rows[index].event.delta =
                    restore["params"]["delta"].as_f64().unwrap_or(0.0);
                self.ledger.save()?;
            }
            out = match if let Some(original) = &original {
                self.ha
                    .undo_low(
                        request,
                        original,
                        agent.as_ref().unwrap(),
                        live.as_ref().unwrap(),
                        &history,
                    )
                    .await
            } else {
                self.ha
                    .execute_low(request, agent.as_ref().unwrap(), live.as_ref().unwrap())
                    .await
            } {
                Ok(r) => r,
                Err(_) => {
                    let mut r =
                        contract::result(&request["id"], "ha_unavailable", "low", Utc::now());
                    r["status"] = json!("failed");
                    r["message"] = json!(
                        "The action could not be verified. Check the house before trying again."
                    );
                    r
                }
            };
            self.ledger.rows[index].result = out.clone();
            self.ledger.rows[index].event.code = out["code"].as_str().unwrap().into();
            self.ledger.save()?;
        }
        let events = self.ledger.events();
        let id = agent.as_ref().map(|a| a.id.as_str()).unwrap_or("unknown");
        let hour = events
            .iter()
            .filter(|e| e.agent == id && e.at > now - Duration::hours(1))
            .count();
        let tz = live
            .as_ref()
            .map(|l| l.tz)
            .unwrap_or(chrono_tz::America::New_York);
        let day = events
            .iter()
            .filter(|e| {
                e.agent == id
                    && e.at.with_timezone(&tz).date_naive() == now.with_timezone(&tz).date_naive()
            })
            .count();
        out["budget"] =
            json!({"hourLeft":30usize.saturating_sub(hour),"dayLeft":100usize.saturating_sub(day)});
        if out["code"] == "rate_limited" {
            out["retryAt"] = json!((now + Duration::hours(1)).to_rfc3339());
        }
        self.ledger.rows[index].result = out.clone();
        self.ledger.save()?;
        Ok(out)
    }
}
fn private_bytes(p: &Path) -> anyhow::Result<Vec<u8>> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        anyhow::ensure!(
            std::fs::metadata(p)?.permissions().mode() & 0o077 == 0,
            "agent secret permissions must be private"
        );
    }
    std::fs::read(p).map_err(|_| anyhow::anyhow!("agent secret unavailable"))
}
pub fn start(
    config: Option<Config>,
    ha_url: Option<String>,
    data_dir: PathBuf,
    tx: tokio::sync::broadcast::Sender<Value>,
) -> anyhow::Result<Option<service::Shared>> {
    let Some(c) = config else { return Ok(None) };
    let key = signing::load(&c.device_key_file)?;
    let relay = relay::Relay::new(&c.relay_url, String::new(), key)?;
    let dir = data_dir.join("agent");
    let ledger = Ledger::open(&dir)?;
    let agents: Vec<policy::Agent> = match std::fs::read(dir.join("agents.json")) {
        Ok(b) => serde_json::from_slice(&b)?,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => vec![],
        Err(e) => return Err(e.into()),
    };
    anyhow::ensure!(
        agents
            .iter()
            .all(|a| contract::matches(r"^[a-z][a-z0-9_]{1,15}$", &a.id)),
        "invalid agent registry"
    );
    let targets = if let Some(targets) = c.entities {
        targets
    } else {
        match std::fs::read(dir.join("targets.json")) {
            Ok(b) => serde_json::from_slice(&b)?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => ha::Targets::default(),
            Err(e) => return Err(e.into()),
        }
    };
    let ha = ha::Ha::new(
        &ha_url.ok_or_else(|| anyhow::anyhow!("agent HA URL required"))?,
        String::from_utf8(private_bytes(&c.ha_token_file)?)?
            .trim()
            .into(),
        targets,
    )?;
    let executor = Executor { ledger, ha, agents };
    let signing = match (c.result_key_file, c.result_kid) {
        (Some(p), Some(kid)) => Some((kid, signing::load(&p)?)),
        (None, None) => None,
        _ => anyhow::bail!("result signing needs key and kid"),
    };
    let shared = std::sync::Arc::new(tokio::sync::Mutex::new(service::Service::new(
        executor, relay, signing, tx,
    )?));
    let worker = shared.clone();
    tokio::spawn(async move {
        let mut next_pull = Utc::now();
        loop {
            {
                let mut s = worker.lock().await;
                if s.sweep().await.is_err() {
                    break;
                }
                let _ = s.poll_pairing().await;
                if let Err(error) = s.flush().await
                    && error.to_string() != "reconsent_required"
                {
                    s.relay_failed().ok();
                }
                let _ = s.publish().await;
                if s.pulling_allowed() && Utc::now() >= next_pull {
                    match s.relay.pull().await {
                        Ok(mut items) => {
                            s.relay_recovered().ok();
                            let quiet = if let Some(a) = s.executor.agents.first() {
                                s.executor
                                    .ha
                                    .read(a)
                                    .await
                                    .map(|l| l.projection["quiet"]["active"] == true)
                                    .unwrap_or(true)
                            } else {
                                true
                            };
                            let delay = s.relay.poll.success(items.is_empty(), quiet);
                            next_pull = Utc::now() + Duration::seconds(delay as i64);
                            items.sort_by_key(|e| contract::time(&e["body"]["issuedAt"]));
                            for e in items {
                                if s.process(&e).await.is_ok() {
                                    if s.flush().await.is_ok() {
                                        let _ = s.relay.ack(&e["id"]).await;
                                    }
                                } else {
                                    break;
                                }
                            }
                        }
                        Err(e) => {
                            if e.to_string() == "reconsent_required" {
                                s.reconsent().ok();
                            } else {
                                s.relay_failed().ok();
                                if s.relay.poll.not_before.is_none_or(|t| t <= Utc::now()) {
                                    s.relay.poll.failure(None, Utc::now());
                                }
                                next_pull = s
                                    .relay
                                    .poll
                                    .not_before
                                    .unwrap_or(Utc::now() + Duration::seconds(60));
                            }
                        }
                    }
                }
            }
            tokio::time::sleep(std::time::Duration::from_secs(5)).await;
        }
    });
    Ok(Some(shared))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn crash_reservation_nonce_and_eight_day_retention() {
        let dir = tempfile::tempdir().unwrap();
        let now = Utc::now();
        let body = json!({"id":"00000000-0000-4000-8000-000000000001","nonce":"sample_nonce_0000000001","action":"house.ping","params":{}});
        let envelope = json!({"id":body["id"],"body":body,"agent":{"grantFamily":"00000000-0000-4000-8000-000000000010"}});
        let mut ledger = Ledger::open(dir.path()).unwrap();
        let failed = contract::result(&body["id"], "state_changed", "low", now);
        ledger
            .reserve(&envelope, "dot", failed.clone(), true)
            .unwrap();
        drop(ledger);
        let mut ledger = Ledger::open(dir.path()).unwrap();
        assert_eq!(ledger.duplicate(&envelope, now), Some(failed));
        let mut replay = envelope.clone();
        replay["id"] = json!("00000000-0000-4000-8000-000000000002");
        replay["body"]["id"] = replay["id"].clone();
        assert_eq!(
            ledger.duplicate(&replay, now).unwrap()["code"],
            "nonce_reused"
        );
        ledger.rows[0].at = now - Duration::days(9);
        ledger.save().unwrap();
        assert!(ledger.rows.is_empty());
    }
}
