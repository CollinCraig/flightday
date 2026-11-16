//! Serialized LAN control plane. Persistent intent before any physical dispatch.
use super::{policy::Agent, *};
use axum::{
    Json,
    extract::{Request, State},
    http::StatusCode,
    response::{IntoResponse, Response},
};
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, sync::Arc};
use subtle::ConstantTimeEq;
use tokio::sync::Mutex;
#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Pending {
    envelope: Value,
    before: Value,
}
#[derive(Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Data {
    pending: BTreeMap<String, Pending>,
    #[serde(default)]
    public_keys: Vec<Value>,
    outbox: BTreeMap<String, Value>,
    blocked: BTreeMap<String, String>,
    lines: BTreeMap<String, Value>,
    #[serde(default)]
    note_history: BTreeMap<String, Value>,
    #[serde(default)]
    request_text: BTreeMap<String, Value>,
    metadata: BTreeMap<String, Value>,
    binding: Option<(String, DateTime<Utc>)>,
    #[serde(default)]
    approved_binding: Option<(String, String, DateTime<Utc>)>,
    #[serde(default)]
    pairing_snapshot: Vec<Value>,
    #[serde(default)]
    revokes: BTreeMap<String, String>,
    #[serde(default)]
    retired_families: Vec<String>,
    #[serde(default)]
    revoke_not_before: Option<DateTime<Utc>>,
    #[serde(default)]
    off: bool,
    #[serde(default)]
    relay_error: Option<DateTime<Utc>>,
}
pub struct Service {
    pub executor: Executor,
    pub relay: relay::Relay,
    data: Data,
    projection_hash: Option<String>,
    projection_written_at: DateTime<Utc>,
    projection_dirty: bool,
    last_prune: DateTime<Utc>,
    started_at: std::time::Instant,
    pairing_polled_at: Option<DateTime<Utc>>,
    pairing_current: Vec<Value>,
    signing: Option<(String, ed25519_dalek::SigningKey)>,
    pub tx: tokio::sync::broadcast::Sender<Value>,
}
pub type Shared = Arc<Mutex<Service>>;
fn atomic(dir: &Path, name: &str, v: &impl Serialize) -> anyhow::Result<()> {
    let mut f = tempfile::NamedTempFile::new_in(dir)?;
    f.write_all(&serde_json::to_vec(v)?)?;
    f.as_file().sync_all()?;
    f.persist(dir.join(name))?;
    File::open(dir)?.sync_all()?;
    Ok(())
}
impl Service {
    pub fn new(
        mut executor: Executor,
        relay: relay::Relay,
        signing: Option<(String, ed25519_dalek::SigningKey)>,
        tx: tokio::sync::broadcast::Sender<Value>,
    ) -> anyhow::Result<Self> {
        if let Some((kid, _)) = &signing {
            anyhow::ensure!(
                contract::matches(r"^[a-z0-9][a-z0-9-]{2,39}$", kid),
                "invalid result kid"
            );
        }
        let path = executor.ledger.dir.join("control.json");
        let mut data: Data = match std::fs::read(path) {
            Ok(b) => serde_json::from_slice(&b)?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Data::default(),
            Err(e) => return Err(e.into()),
        };
        // control.json is saved before agents.json; never restore retired access
        // after a crash between those writes or after relay revocation succeeds.
        for agent in &mut executor.agents {
            agent
                .grant_families
                .retain(|family| !data.retired_families.contains(family));
        }
        for metadata in data.metadata.values() {
            anyhow::ensure!(metadata.is_object(), "invalid agent metadata");
            for field in [
                "createdAt",
                "pairedAt",
                "askFirstUntil",
                "pausedUntil",
                "grantExpiresAt",
                "warningHiddenUntil",
            ] {
                if let Some(value) = metadata.get(field)
                    && !value.is_null()
                {
                    anyhow::ensure!(contract::time(value).is_some(), "invalid agent metadata");
                }
            }
            if let Some(value) = metadata.get("tokenHash") {
                anyhow::ensure!(
                    value
                        .as_str()
                        .is_some_and(|v| contract::matches(r"^[a-f0-9]{64}$", v)),
                    "invalid credential hash"
                );
            }
            if let Some(value) = metadata.get("reconsent_required") {
                anyhow::ensure!(value.is_boolean(), "invalid agent metadata");
            }
        }
        for (id, result) in &data.outbox {
            anyhow::ensure!(
                contract::valid_schema("action-result", result)
                    && result["requestId"] == *id
                    && executor
                        .ledger
                        .rows
                        .iter()
                        .any(|row| row.id == *id && row.result == *result),
                "invalid frozen outbox"
            );
        }
        let now = Utc::now();
        for public in &mut data.public_keys {
            if signing
                .as_ref()
                .is_none_or(|(kid, _)| public["kid"] != *kid)
                && public["retireAt"].is_null()
            {
                public["retireAt"] = json!(now + Duration::days(7));
            }
        }
        data.public_keys
            .retain(|k| contract::time(&k["retireAt"]).is_none_or(|t| t > now));
        if let Some((kid, key)) = &signing {
            let public = signing::public(kid, key);
            if let Some(old) = data.public_keys.iter_mut().find(|k| k["kid"] == *kid) {
                anyhow::ensure!(
                    old["publicKey"] == public["publicKey"],
                    "result kid cannot be reused"
                );
                old["retireAt"] = Value::Null;
            } else {
                data.public_keys.push(public);
            }
        }
        data.outbox.retain(|id, _| {
            executor
                .ledger
                .rows
                .iter()
                .find(|r| r.id == *id)
                .is_none_or(|r| {
                    !data.metadata.values().any(|m| m["localFamily"] == r.family)
                        && !r.family.starts_with("local:")
                })
        });
        for row in &mut executor.ledger.rows {
            if row.result["status"] == "pending_confirm" && !data.pending.contains_key(&row.id) {
                let seq = row.result["seq"].as_u64().unwrap_or(1) + 1;
                let mut r = contract::result(&json!(row.id), "state_changed", "medium", Utc::now());
                r["status"] = json!("failed");
                r["seq"] = json!(seq);
                row.result = r;
            }
            if row.at > Utc::now() - Duration::hours(48)
                && !data.outbox.contains_key(&row.id)
                && !data
                    .metadata
                    .values()
                    .any(|m| m["localFamily"] == row.family)
                && !row.family.starts_with("local:")
            {
                // Already frozen: enabling signing cannot change a previously delivered seq.
                data.outbox.insert(row.id.clone(), row.result.clone());
            }
        }
        executor.ledger.save()?;
        let service = Self {
            executor,
            relay,
            data,
            projection_hash: None,
            projection_written_at: Utc::now() - Duration::minutes(5),
            projection_dirty: true,
            last_prune: Utc::now() - Duration::days(1),
            started_at: std::time::Instant::now(),
            pairing_polled_at: None,
            pairing_current: vec![],
            signing,
            tx,
        };
        service.save()?;
        Ok(service)
    }
    pub async fn poll_pairing(&mut self) -> anyhow::Result<()> {
        let now = Utc::now();
        if self
            .data
            .binding
            .as_ref()
            .is_none_or(|(_, until)| *until <= now)
        {
            self.pairing_current.clear();
            return Ok(());
        }
        if self
            .pairing_polled_at
            .is_some_and(|last| now - last < Duration::seconds(5))
        {
            return Ok(());
        }
        self.pairing_polled_at = Some(now);
        let body = self
            .relay
            .send("GET", "/products/flightday/device/pending", None)
            .await?;
        let incoming = pairing::items(&body)?;
        let changed = incoming != self.pairing_current;
        self.pairing_current = incoming.clone();
        self.data
            .pairing_snapshot
            .retain(|item| contract::time(&item["expiresAt"]).is_some_and(|t| t > now));
        for item in incoming {
            if !self
                .data
                .pairing_snapshot
                .iter()
                .any(|old| old["id"] == item["id"])
            {
                self.data.pairing_snapshot.push(item);
            }
        }
        self.save()?;
        if changed {
            let _ = self
                .tx
                .send(json!({"topic":"agent","changed":"pairing","silent":true,"wake":false}));
        }
        Ok(())
    }
    async fn record_pair_decision(
        &self,
        path: &str,
        body: &Value,
        outcome: Result<(), &str>,
    ) -> anyhow::Result<()> {
        let pending_id = body["pendingId"]
            .as_str()
            .or_else(|| path.strip_prefix("/v1/agent/pair/"))
            .unwrap_or("");
        let item = self
            .data
            .pairing_snapshot
            .iter()
            .find(|p| p["id"] == pending_id);
        let agent = body["_agent"].as_str().unwrap_or("unknown");
        let approve = path.ends_with("/approve") || body["decision"] == "approve";
        let event = match outcome {
            Ok(()) => {
                if approve {
                    "pair_approved"
                } else {
                    "pair_denied"
                }
            }
            Err("expired") => "pair_expired",
            Err(_) => "pair_requested",
        };
        let by = body["by"].as_str().unwrap_or("");
        // AGENT-CONTROL AGX-5: every pair_* decision, refused ones included, gets one
        // logbook line so the owner sees pairing attempts. The text is server-authored:
        // `agent` is the stored binding and `screen_label` a fixed map, never request text.
        self.executor
            .ha
            .pair_log(
                agent,
                &format!(
                    "{} on {}",
                    if outcome.is_ok() {
                        if approve { "approved" } else { "denied" }
                    } else {
                        "refused"
                    },
                    screen_label(by)
                ),
            )
            .await;
        let fingerprint = item
            .map(|p| &p["fingerprint"])
            .unwrap_or(&body["fingerprint"]);
        let client = item.map(|p| &p["clientId"]).unwrap_or(&body["clientId"]);
        let mut f = OpenOptions::new()
            .create(true)
            .append(true)
            .open(self.executor.ledger.dir.join("audit.jsonl"))?;
        writeln!(
            f,
            "{}",
            json!({"event":event,"at":Utc::now(),"clientId":client.as_str().unwrap_or("unknown"),"fingerprintHash":format!("{:x}",Sha256::digest(fingerprint.as_str().unwrap_or("").as_bytes())),"agent":agent,"by":if by.is_empty(){"unknown"}else{by},"code":outcome.err().unwrap_or(if approve{"ok"}else{"denied"})})
        )?;
        f.sync_all()?;
        Ok(())
    }
    fn save(&self) -> anyhow::Result<()> {
        atomic(&self.executor.ledger.dir, "control.json", &self.data)?;
        atomic(
            &self.executor.ledger.dir,
            "pending.json",
            &self.data.pending,
        )?;
        atomic(
            &self.executor.ledger.dir,
            "agents.json",
            &self.executor.agents,
        )
    }
    fn audit(&self, result: &Value, agent: &str, action: &str) -> anyhow::Result<()> {
        let p = self.executor.ledger.dir.join("audit.jsonl");
        let mut f = OpenOptions::new().create(true).append(true).open(p)?;
        writeln!(
            f,
            "{}",
            json!({"at":Utc::now(),"agent":agent,"requestId":result["requestId"],"action":action,"tier":result["tier"],"decision":result["status"],"code":result["code"],"confirmedBy":result["confirmedBy"],"before":result["changes"].as_array().map(|a|a.iter().map(|c|json!({"target":c["target"],"values":c["from"]})).collect::<Vec<_>>()),"after":result["changes"].as_array().map(|a|a.iter().map(|c|json!({"target":c["target"],"values":c["to"]})).collect::<Vec<_>>()),"calls":self.executor.ha.audit_calls.lock().map_err(|_|anyhow::anyhow!("audit unavailable"))?.clone(),"params":self.executor.ledger.rows.iter().find(|row|row.id==result["requestId"]).map(|row|row.params.clone()).filter(Value::is_object).unwrap_or(json!({})),"undoOf":if action=="undo"{self.executor.ledger.rows.iter().find(|row|row.id==result["requestId"]).map(|row|if row.undo_of.is_null(){result["requestId"].clone()}else{row.undo_of.clone()}).unwrap_or(Value::Null)}else{Value::Null},"latencyMs":self.started_at.elapsed().as_millis().min(u64::MAX as u128) as u64,"logbook":self.executor.ha.logbook_ok.load(std::sync::atomic::Ordering::Relaxed)})
        )?;
        f.sync_all()?;
        Ok(())
    }
    fn freeze(&mut self, mut result: Value, agent: &str, action: &str) -> anyhow::Result<Value> {
        let id = result["requestId"]
            .as_str()
            .ok_or_else(|| anyhow::anyhow!("invalid"))?
            .to_owned();
        let owner = self
            .executor
            .ledger
            .rows
            .iter()
            .find(|row| row.id == id)
            .map(|row| row.event.agent.as_str())
            .unwrap_or(agent);
        if self.executor.agents.iter().any(|a| a.id == owner) {
            let events = self.executor.ledger.events();
            let now = Utc::now();
            let hour = events
                .iter()
                .filter(|e| e.agent == owner && e.at > now - Duration::hours(1))
                .count();
            let zone = self
                .data
                .metadata
                .get(owner)
                .and_then(|m| m["timeZone"].as_str())
                .and_then(|t| t.parse::<chrono_tz::Tz>().ok());
            let day = zone
                .map(|zone| {
                    events
                        .iter()
                        .filter(|e| {
                            e.agent == owner
                                && e.at.with_timezone(&zone).date_naive()
                                    == now.with_timezone(&zone).date_naive()
                        })
                        .count()
                })
                .unwrap_or(100);
            result["budget"] = json!({"hourLeft":30usize.saturating_sub(hour),"dayLeft":100usize.saturating_sub(day)});
        }
        result
            .as_object_mut()
            .ok_or_else(|| anyhow::anyhow!("invalid result"))?
            .remove("sig");
        result.as_object_mut().unwrap().remove("kid");
        if let Some((kid, key)) = &self.signing {
            signing::sign(&mut result, kid, key)?;
        }
        anyhow::ensure!(
            result["seq"]
                .as_u64()
                .is_some_and(|n| n <= 9007199254740991),
            "invalid seq"
        );
        if self
            .executor
            .ledger
            .rows
            .iter()
            .find(|row| row.id == id)
            .is_none_or(|row| {
                !self.local_family(&json!(row.family)) && !row.family.starts_with("local:")
            })
        {
            self.data.outbox.insert(id.clone(), result.clone());
        }
        self.projection_dirty = true;
        if let Some(row) = self.executor.ledger.rows.iter_mut().find(|r| r.id == id) {
            row.result = result.clone();
            row.event.code = result["code"].as_str().unwrap_or("invalid").into();
        }
        self.executor.ledger.save()?;
        self.save()?;
        self.audit(&result, agent, action)?;
        // Only invalidation metadata is broadcast: never a card or agent prose to a bedroom/TV subscriber.
        let _=self.tx.send(json!({"topic":"agent","data":{"pending":true,"activity":true,"paused":true,"silent":true,"wake":false,"surfaces":["panel","apps"]}}));
        Ok(result)
    }
    fn agent(&self, e: &Value) -> Option<Agent> {
        self.executor
            .agents
            .iter()
            .find(|a| {
                a.grant_families
                    .iter()
                    .any(|f| e["agent"]["grantFamily"] == *f)
            })
            .cloned()
    }
    pub async fn process(&mut self, e: &Value) -> anyhow::Result<Value> {
        self.started_at = std::time::Instant::now();
        self.executor
            .ha
            .audit_calls
            .lock()
            .map_err(|_| anyhow::anyhow!("audit unavailable"))?
            .clear();
        self.executor
            .ha
            .logbook_ok
            .store(false, std::sync::atomic::Ordering::Relaxed);
        if let Some(r) = self.executor.ledger.duplicate(e, Utc::now()) {
            if r["code"] == "nonce_reused"
                && !self
                    .executor
                    .ledger
                    .rows
                    .iter()
                    .any(|row| row.id == e["id"])
                && contract::validate("envelope", e, Utc::now(), &json!({"staging":false})).is_ok()
            {
                let owner = self.agent(e).map(|a| a.id).unwrap_or("unknown".into());
                self.executor.ledger.reserve(e, &owner, r.clone(), false)?;
                return self.freeze(r, &owner, e["body"]["action"].as_str().unwrap_or("unknown"));
            }

            if r["code"] != "id_conflict" {
                let id = r["requestId"].as_str().unwrap_or("");
                if !self.data.outbox.contains_key(id)
                    && !self.local_family(&e["agent"]["grantFamily"])
                {
                    self.data.outbox.insert(id.into(), r.clone());
                    self.save()?;
                }
            }
            return Ok(r);
        }
        if contract::validate("envelope", e, Utc::now(), &json!({"staging":false})).is_ok()
            && let Some(reason) = e["body"].get("reason").filter(|v| v.is_string())
        {
            self.data.request_text.insert(
                e["id"].as_str().unwrap().into(),
                json!({"at":Utc::now(),"reason":reason}),
            );
            self.save()?;
        }
        if self.agent(e).is_none()
            && let Some((id, client, until)) = &self.data.approved_binding
            && *until > Utc::now()
            && e["agent"]["clientId"] == *client
            && contract::validate("envelope", e, Utc::now(), &json!({"staging":false})).is_ok()
        {
            let id = id.clone();
            let new_family = e["agent"]["grantFamily"].as_str().unwrap().to_owned();
            if let Some(a) = self.executor.agents.iter_mut().find(|a| a.id == id) {
                for old in &a.grant_families {
                    if *old != new_family {
                        self.data.revokes.insert(old.clone(), id.clone());
                        if !self.data.retired_families.contains(old) {
                            self.data.retired_families.push(old.clone());
                        }
                    }
                }
                a.grant_families = vec![new_family];
            }
            self.data.metadata.entry(id.clone()).or_insert(json!({}))["reconsent_required"] =
                json!(false);
            self.data.binding = None;
            self.data.approved_binding = None;
            self.save()?;
            self.flush_revokes().await?;
        }
        let valid_envelope =
            contract::validate("envelope", e, Utc::now(), &json!({"staging":false})).is_ok();
        let agent = self.agent(e);
        if let Some(a) = &agent
            && self.data.metadata.get(&a.id).is_some_and(|m| {
                contract::time(&m["askFirstUntil"]).is_some_and(|t| t > Utc::now())
            })
            && let Some(a) = self.executor.agents.iter_mut().find(|x| x.id == a.id)
        {
            a.ask_first = true;
        }

        if let Some(a) = &agent {
            if valid_envelope
                && !self.local_family(&e["agent"]["grantFamily"])
                && let Some(expiry) = e["agent"].get("grantExpiresAt")
            {
                let m = self.data.metadata.entry(a.id.clone()).or_insert(json!({}));
                if contract::time(&m["grantExpiresAt"]).is_some()
                    && contract::time(expiry) > contract::time(&m["grantExpiresAt"])
                {
                    m["reconsent_required"] = json!(false);
                }
                if contract::time(expiry) > contract::time(&m["grantExpiresAt"]) {
                    m["grantExpiresAt"] = expiry.clone();
                }
            }
            if valid_envelope
                && (self.data.off
                    || self.data.metadata.get(&a.id).is_some_and(|m| {
                        m["reconsent_required"] == true
                            || contract::time(&m["grantExpiresAt"]).is_some_and(|t| t <= Utc::now())
                            || contract::time(&m["pausedUntil"]).is_some_and(|t| t > Utc::now())
                    }))
            {
                let code = if self.data.off {
                    "agents_off"
                } else if self.data.metadata.get(&a.id).is_some_and(|m| {
                    m["reconsent_required"] == true
                        || contract::time(&m["grantExpiresAt"]).is_some_and(|t| t <= Utc::now())
                }) {
                    "agent_disabled"
                } else {
                    "paused"
                };
                let out = contract::result(&e["id"], code, "low", Utc::now());
                self.executor.ledger.reserve(e, &a.id, out.clone(), false)?;
                return self.freeze(
                    out,
                    &a.id,
                    e["body"]["action"].as_str().unwrap_or("unknown"),
                );
            }
        }
        self.executor
            .ha
            .audit_calls
            .lock()
            .map_err(|_| anyhow::anyhow!("audit unavailable"))?
            .clear();
        let before = if let Some(a) = &agent {
            self.executor.ha.read(a).await.ok()
        } else {
            None
        };
        if let (Some(a), Some(l)) = (&agent, &before) {
            self.data.metadata.entry(a.id.clone()).or_insert(json!({}))["timeZone"] =
                json!(l.tz.name());
        }
        if valid_envelope {
            let mut received = contract::result(&e["id"], "ok", "low", Utc::now());
            received["status"] = json!("received");
            self.audit(
                &received,
                agent.as_ref().map(|a| a.id.as_str()).unwrap_or("unknown"),
                e["body"]["action"].as_str().unwrap_or("unknown"),
            )?;
        }
        let mut result = self.executor.process(e).await?;
        let name = agent.as_ref().map(|a| a.id.as_str()).unwrap_or("unknown");
        let mut local_request = None;
        if e["body"]["action"] == "undo"
            && result["code"] == "undo_unavailable"
            && let Some(restore) = self.note_restore(&e["body"], name)?
            && let (Some(l), Some(a)) = (&before, &agent)
        {
            let mut l = l.clone();
            l.received_at = contract::time(&e["receivedAt"]);
            let mut identity = a.clone();
            if self.executor.ledger.rows.iter().any(|row| {
                row.id == e["body"]["undoOf"].as_str().unwrap_or("")
                    && row.result["tier"] == "medium"
            }) {
                identity.ask_first = true;
            }
            let at = self
                .executor
                .ledger
                .rows
                .iter()
                .find(|row| row.id == e["id"])
                .map(|row| row.at);
            let history = self
                .executor
                .ledger
                .events()
                .into_iter()
                .filter(|event| Some(event.at) != at)
                .collect::<Vec<_>>();
            let budget = result["budget"].clone();
            result = policy::decide(&restore, &l, &identity, &history, Utc::now());
            result["budget"] = budget;
            local_request = Some(restore);
        }
        if result["status"] == "pending_confirm" {
            if let Some(l) = before {
                self.data.pending.insert(
                    e["id"].as_str().unwrap().into(),
                    Pending {
                        envelope: e.clone(),
                        before: l.projection,
                    },
                );
            } else {
                result = contract::result(&e["id"], "ha_unavailable", "medium", Utc::now());
            }
        }
        let effective = local_request.as_ref().unwrap_or(&e["body"]);
        if effective["action"]
            .as_str()
            .is_some_and(|s| s.starts_with("note."))
            && result["status"] == "done"
        {
            let budget = result["budget"].clone();
            let mut envelope = e.clone();
            envelope["body"] = effective.clone();
            result = self.note(&envelope, name)?;
            result["budget"] = budget;
            self.executor
                .ha
                .note_log(name, effective["action"] == "note.clear")
                .await;
            if let Some(row) = self
                .executor
                .ledger
                .rows
                .iter_mut()
                .find(|row| row.id == e["id"])
            {
                row.event.action = effective["action"].as_str().unwrap().into();
                row.event.reserved = true;
            }
            if e["body"]["action"] == "undo" {
                result["status"] = json!("undone");
                result["undo"] = json!({"available":false,"until":null});
                if let Some(row) = self
                    .executor
                    .ledger
                    .rows
                    .iter_mut()
                    .find(|row| row.id == e["body"]["undoOf"].as_str().unwrap_or(""))
                {
                    row.result["undo"] = json!({"available":false,"until":null});
                }
            }
        }
        if result["code"] == "paused" {
            let m = self.data.metadata.entry(name.into()).or_insert(json!({}));
            m["pausedUntil"] = json!(Utc::now() + Duration::hours(1));
            m["pauseReason"] = json!("repeated_refusals");
        }
        let result = self.freeze(
            result,
            name,
            e["body"]["action"].as_str().unwrap_or("unknown"),
        )?;
        let _ = self.publish().await;
        Ok(result)
    }
    fn note(&mut self, e: &Value, agent: &str) -> anyhow::Result<Value> {
        let r = &e["body"];
        let p = &r["params"];
        let key = format!("{agent}:{}", p["key"].as_str().unwrap_or(""));
        let before = self.data.lines.get(&key).cloned().unwrap_or(Value::Null);
        if r["action"] == "note.clear" {
            self.data.lines.remove(&key);
        } else {
            let active = self
                .data
                .lines
                .iter()
                .filter(|(k, v)| {
                    k.starts_with(&format!("{agent}:"))
                        && contract::time(&v["until"]).is_some_and(|t| t > Utc::now())
                })
                .count();
            if active >= 3 && !self.data.lines.contains_key(&key) {
                return Ok(contract::result(
                    &r["id"],
                    "quota_exceeded",
                    "low",
                    Utc::now(),
                ));
            }
            self.data.lines.insert(key.clone(),json!({"key":p["key"],"text":p["text"],"until":p["until"],"by":agent,"label":format!("From {agent}"),"show":p["show"],"source":"agent_note","silent":true,"excludeSurfaces":["night","bedroom"]}));
        }
        let after = self.data.lines.get(&key).cloned().unwrap_or(Value::Null);
        self.data.note_history.insert(
            r["id"].as_str().unwrap().into(),
            json!({"at":Utc::now(),"agent":agent,"key":key,"before":before,"after":after}),
        );
        self.save()?;
        let mut out = contract::result(&r["id"], "ok", "low", Utc::now());
        out["changes"] = json!([{"target":p["key"],"from":{"until":before["until"]},"to":{"until":after["until"]}}]);
        let until = contract::time(if after.is_null() {
            &before["until"]
        } else {
            &after["until"]
        })
        .unwrap_or(Utc::now())
        .min(Utc::now() + Duration::minutes(30));
        out["undo"] = json!({"available":until>Utc::now(),"until":if until>Utc::now(){json!(until)}else{Value::Null}});
        Ok(out)
    }
    fn note_restore(&self, wire: &Value, agent: &str) -> anyhow::Result<Option<Value>> {
        if wire["action"] != "undo" {
            return Ok(None);
        }
        let Some(snapshot) = self
            .data
            .note_history
            .get(wire["undoOf"].as_str().unwrap_or(""))
        else {
            return Ok(None);
        };
        anyhow::ensure!(snapshot["agent"] == agent, "undo_unavailable");
        let original = self
            .executor
            .ledger
            .rows
            .iter()
            .find(|row| row.id == wire["undoOf"].as_str().unwrap_or("") && row.event.agent == agent)
            .ok_or_else(|| anyhow::anyhow!("undo_unavailable"))?;
        anyhow::ensure!(
            original.result["undo"]["available"] == true
                && contract::time(&original.result["undo"]["until"])
                    .is_some_and(|t| t > Utc::now()),
            "undo_unavailable"
        );
        let current = self
            .data
            .lines
            .get(snapshot["key"].as_str().unwrap_or(""))
            .cloned()
            .unwrap_or(Value::Null);
        anyhow::ensure!(current == snapshot["after"], "state_changed");
        let before = &snapshot["before"];
        let key = if before.is_null() {
            &snapshot["after"]["key"]
        } else {
            &before["key"]
        };
        let mut restore = wire.clone();
        restore.as_object_mut().unwrap().remove("undoOf");
        if before.is_null() || contract::time(&before["until"]).is_none_or(|t| t <= Utc::now()) {
            restore["action"] = json!("note.clear");
            restore["params"] = json!({"key":key});
        } else {
            restore["action"] = json!("note.post");
            restore["params"] = json!({"key":key,"text":before["text"],"show":before["show"],"until":before["until"]});
        }
        Ok(Some(restore))
    }
    async fn decide(&mut self, id: &str, allow: bool, by: &str) -> anyhow::Result<Value> {
        self.started_at = std::time::Instant::now();
        self.executor
            .ha
            .audit_calls
            .lock()
            .map_err(|_| anyhow::anyhow!("audit unavailable"))?
            .clear();
        self.executor
            .ha
            .logbook_ok
            .store(false, std::sync::atomic::Ordering::Relaxed);
        let pending = self.data.pending.get(id).cloned();
        let Some(p) = pending else {
            if self
                .executor
                .ledger
                .rows
                .iter()
                .any(|r| r.id == id && r.result["code"] == "confirm_expired")
            {
                anyhow::bail!("confirm_expired")
            }
            anyhow::bail!("not_found")
        };
        let r = &p.envelope["body"];
        let now = Utc::now();
        let a = self
            .agent(&p.envelope)
            .ok_or_else(|| anyhow::anyhow!("agent_disabled"))?;
        let old = self
            .executor
            .ledger
            .rows
            .iter()
            .find(|r| r.id == id)
            .ok_or_else(|| anyhow::anyhow!("not_found"))?
            .result
            .clone();
        let seq = old["seq"].as_u64().unwrap_or(1) + 1;
        let mut live = None;
        let mut dispatch_request = r.clone();
        let mut result = if contract::time(&r["expiresAt"]).is_none_or(|t| t <= now) {
            contract::result(&r["id"], "confirm_expired", "medium", now)
        } else if contract::validate("envelope", &p.envelope, now, &json!({"staging":false}))
            .is_err()
        {
            contract::result(&r["id"], "invalid", "medium", now)
        } else if !allow {
            contract::result(&r["id"], "confirm_denied", "medium", now)
        } else {
            match self.executor.ha.read(&a).await {
                Ok(mut l) => {
                    l.received_at = contract::time(&p.envelope["receivedAt"]);
                    l.grant_expires_at = contract::time(&p.envelope["agent"]["grantExpiresAt"]);
                    let mut identity = a.clone();
                    if r["action"] == "undo" {
                        let original = self
                            .executor
                            .ledger
                            .rows
                            .iter()
                            .find(|row| {
                                row.id == r["undoOf"].as_str().unwrap_or("")
                                    && row.family == p.envelope["agent"]["grantFamily"]
                            })
                            .ok_or_else(|| anyhow::anyhow!("undo_unavailable"))?;
                        dispatch_request = if let Some(restore) = self.note_restore(r, &a.id)? {
                            restore
                        } else {
                            self.executor.ha.restore_request(r, &original.result, &l)?
                        };
                        if original.result["tier"] == "medium" {
                            identity.ask_first = true;
                        }
                    }
                    let events = self
                        .executor
                        .ledger
                        .events()
                        .into_iter()
                        .filter(|e| !(e.agent == a.id && e.action == r["action"] && !e.reserved))
                        .collect::<Vec<_>>();
                    let mut d =
                        policy::decide_confirmation(&dispatch_request, &l, &identity, &events, now);
                    if self.data.off
                        || self.data.metadata.get(&a.id).is_some_and(|m| {
                            m["reconsent_required"] == true
                                || contract::time(&m["grantExpiresAt"]).is_some_and(|t| t <= now)
                                || contract::time(&m["pausedUntil"]).is_some_and(|t| t > now)
                        })
                    {
                        d = contract::result(&r["id"], "agents_off", "medium", now)
                    } else if l.projection != p.before {
                        d = contract::result(&r["id"], "state_changed", "medium", now)
                    }
                    if d["status"] == "pending_confirm" || d["status"] == "done" {
                        live = Some(l);
                    }
                    d
                }
                Err(_) => contract::result(&r["id"], "ha_unavailable", "medium", now),
            }
        };
        if result["code"] == "expired" {
            result = contract::result(&r["id"], "confirm_expired", "medium", Utc::now());
            result["status"] = json!("expired");
            live = None;
        }
        self.data.pending.remove(id);
        self.save()?;
        if let Some(l) = live {
            if let Some(row) = self.executor.ledger.rows.iter_mut().find(|r| r.id == id) {
                row.event.reserved = true;
                row.event.action = dispatch_request["action"]
                    .as_str()
                    .unwrap_or("unknown")
                    .into();
                row.event.period = dispatch_request["params"]["period"]
                    .as_str()
                    .unwrap_or("")
                    .into();
                row.event.delta = dispatch_request["params"]["delta"].as_f64().unwrap_or(0.0);
            }
            // Durable ambiguous receipt before dispatch prevents replay after a crash.
            let mut interrupted = contract::result(&r["id"], "state_changed", "medium", now);
            interrupted["status"] = json!("failed");
            interrupted["message"] =
                json!("Execution was interrupted. Check the house before trying again.");
            interrupted["seq"] = json!(seq);
            self.freeze(interrupted, &a.id, r["action"].as_str().unwrap())?;
            result = match self
                .executor
                .ha
                .execute_confirmed(&dispatch_request, &a, &l)
                .await
            {
                Ok(v) => v,
                Err(error) => {
                    let attempted = !self
                        .executor
                        .ha
                        .audit_calls
                        .lock()
                        .map_err(|_| anyhow::anyhow!("audit unavailable"))?
                        .is_empty();
                    let code = error.to_string();
                    let expired = !attempted
                        && contract::time(&r["expiresAt"]).is_none_or(|t| t <= Utc::now());
                    let mut out = contract::result(
                        &r["id"],
                        if expired {
                            "confirm_expired"
                        } else if attempted || code == "ha_unavailable" {
                            "ha_unavailable"
                        } else {
                            "state_changed"
                        },
                        "medium",
                        Utc::now(),
                    );
                    if expired {
                        out["status"] = json!("expired");
                    } else if attempted || code == "ha_unavailable" {
                        out["status"] = json!("failed");
                        out["message"] = json!(
                            "The action could not be verified. Check the house before trying again."
                        );
                    }
                    out
                }
            };
            if dispatch_request["action"]
                .as_str()
                .is_some_and(|s| s.starts_with("note."))
                && result["status"] == "done"
            {
                let mut envelope = p.envelope.clone();
                envelope["body"] = dispatch_request.clone();
                result = self.note(&envelope, &a.id)?;
                self.executor
                    .ha
                    .note_log(&a.id, dispatch_request["action"] == "note.clear")
                    .await;
            }
            if r["action"] == "undo" && result["status"] == "done" {
                result["status"] = json!("undone");
                result["undo"] = json!({"available":false,"until":null});
                if let Some(original) = self
                    .executor
                    .ledger
                    .rows
                    .iter_mut()
                    .find(|row| row.id == r["undoOf"].as_str().unwrap_or(""))
                {
                    original.result["undo"] = json!({"available":false,"until":null});
                }
            }
            result["confirmedBy"] = json!(screen_label(by));
        }
        result["budget"] = old["budget"].clone();
        result["seq"] = json!(seq);
        result["tier"] = json!("medium");
        result["confirm"] = Value::Null;
        if result["code"] == "confirm_expired" {
            result["status"] = json!("expired")
        }
        if result["code"] == "confirm_denied" {
            result["status"] = json!("denied")
        }
        let out = self.freeze(result, &a.id, r["action"].as_str().unwrap())?;
        let denied = self
            .executor
            .ledger
            .rows
            .iter()
            .filter(|row| {
                row.event.agent == a.id
                    && row.event.code == "confirm_denied"
                    && row.at.date_naive() == now.date_naive()
            })
            .count();
        if denied >= 3 {
            self.data.metadata.entry(a.id.clone()).or_insert(json!({}))["pausedUntil"] =
                json!(now + Duration::hours(1));
            self.save()?;
        }
        let _ = self.publish().await;
        Ok(out)
    }
    fn local_family(&self, family: &Value) -> bool {
        family.is_string()
            && self
                .data
                .metadata
                .values()
                .any(|m| m["localFamily"] == *family)
    }
    fn audit_revoke(&self, agent: &str, code: &str) -> anyhow::Result<()> {
        let mut f = OpenOptions::new()
            .create(true)
            .append(true)
            .open(self.executor.ledger.dir.join("audit.jsonl"))?;
        writeln!(
            f,
            "{}",
            json!({"event":"pair_requested","at":Utc::now(),
            "clientId":self.data.metadata.get(agent).and_then(|m|m["clientId"].as_str()).unwrap_or("unknown"),
            "fingerprintHash":format!("{:x}",Sha256::digest(b"")),
            "agent":agent,"by":"executor","code":code})
        )?;
        f.sync_all()?;
        Ok(())
    }
    pub async fn flush_revokes(&mut self) -> anyhow::Result<()> {
        if self.data.revoke_not_before.is_some_and(|t| t > Utc::now()) {
            return Ok(());
        }
        for (family, agent) in self.data.revokes.clone() {
            if !contract::matches(
                r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
                &family,
            ) {
                self.audit_revoke(&agent, "invalid")?;
                self.data.revokes.remove(&family);
                self.save()?;
                continue;
            }
            match self
                .relay
                .send(
                    "POST",
                    "/products/flightday/device/revoke",
                    Some(&json!({"grantId":family})),
                )
                .await
            {
                Ok(_) => {
                    self.audit_revoke(&agent, "ok")?;
                    self.data.revokes.remove(&family);
                    self.data.revoke_not_before = None;
                    self.save()?;
                }
                Err(error) => {
                    let code = error.to_string();
                    let code = match code.as_str() {
                        "relay_backoff"
                        | "relay_unavailable"
                        | "relay_refused"
                        | "relay_invalid"
                        | "unauthorized"
                        | "reconsent_required"
                        | "expired"
                        | "fingerprint_mismatch"
                        | "ambiguous" => code.as_str(),
                        _ => "relay_invalid",
                    };
                    self.audit_revoke(&agent, code)?;
                    let retry = self
                        .relay
                        .poll
                        .not_before
                        .map(|t| (t - Utc::now()).num_seconds().max(1).to_string());
                    self.relay.poll.failure(retry.as_deref(), Utc::now());
                    self.data.revoke_not_before = self.relay.poll.not_before;
                    self.save()?;
                    break;
                }
            }
        }
        Ok(())
    }
    pub async fn sweep(&mut self) -> anyhow::Result<()> {
        self.flush_revokes().await?;
        let now = Utc::now();
        self.data
            .request_text
            .retain(|_, v| contract::time(&v["at"]).is_some_and(|t| t > now - Duration::days(30)));
        self.data
            .note_history
            .retain(|_, v| contract::time(&v["at"]).is_some_and(|t| t > now - Duration::days(30)));
        for a in &mut self.executor.agents {
            if let Some(m) = self.data.metadata.get_mut(&a.id)
                && contract::time(&m["askFirstUntil"]).is_some_and(|t| t <= now)
            {
                a.ask_first = false;
                m["askFirstUntil"] = Value::Null;
            }
        }
        let killed = if let Some(a) = self.executor.agents.first() {
            self.executor
                .ha
                .read(a)
                .await
                .map(|l| l.projection["agents"]["enabled"] != true)
                .unwrap_or(true)
        } else {
            true
        };
        if killed {
            let ids = self.data.pending.keys().cloned().collect::<Vec<_>>();
            for id in ids {
                if let Some(p) = self.data.pending.remove(&id) {
                    let mut r = contract::result(&p.envelope["id"], "agents_off", "medium", now);
                    r["seq"] = json!(
                        self.executor
                            .ledger
                            .rows
                            .iter()
                            .find(|r| r.id == id)
                            .and_then(|r| r.result["seq"].as_u64())
                            .unwrap_or(1)
                            + 1
                    );
                    self.freeze(
                        r,
                        "system",
                        p.envelope["body"]["action"].as_str().unwrap_or("unknown"),
                    )?;
                }
            }
        }
        let ids = self
            .data
            .pending
            .iter()
            .filter(|(_, p)| {
                contract::time(&p.envelope["body"]["expiresAt"]).is_none_or(|t| t <= now)
            })
            .map(|(id, _)| id.clone())
            .collect::<Vec<_>>();
        for id in ids {
            self.decide(&id, false, "panel").await?;
        }
        self.data
            .lines
            .retain(|_, v| contract::time(&v["until"]).is_some_and(|t| t > now));
        if now - self.last_prune >= Duration::days(1) {
            let path = self.executor.ledger.dir.join("audit.jsonl");
            if let Ok(text) = std::fs::read_to_string(&path) {
                let mut rows = vec![];
                for line in text.lines() {
                    let mut v: Value = serde_json::from_str(line)?;
                    if contract::time(&v["at"]).is_some_and(|t| t > now - Duration::days(90)) {
                        if contract::time(&v["at"]).is_some_and(|t| t < now - Duration::days(30)) {
                            v.as_object_mut().unwrap().remove("text");
                            v.as_object_mut().unwrap().remove("reason");
                        }
                        rows.push(v)
                    }
                }
                let mut f = tempfile::NamedTempFile::new_in(&self.executor.ledger.dir)?;
                for v in rows {
                    writeln!(f, "{v}")?;
                }
                f.as_file().sync_all()?;
                f.persist(path)?;
            }
            self.last_prune = now;
        }
        self.save()
    }
    pub async fn publish(&mut self) -> anyhow::Result<()> {
        if !self.pulling_allowed() {
            return Ok(());
        }
        let agent = self
            .executor
            .agents
            .first()
            .ok_or_else(|| anyhow::anyhow!("not_configured"))?;
        let mut live = self.executor.ha.read(agent).await?;
        if self.data.off {
            live.projection["agents"]["enabled"] = json!(false);
        }
        let document = projection::build(&live, &self.executor.ledger.events(), Utc::now())?;
        let mut stable = document.clone();
        let object = stable.as_object_mut().unwrap();
        object.remove("asOf");
        object.remove("expiresAt");
        let hash = contract::hash(&stable);
        if self.projection_dirty
            || self.projection_hash.as_ref() != Some(&hash)
            || Utc::now() - self.projection_written_at >= Duration::minutes(5)
        {
            if let Err(error) = self.relay.state(&document).await {
                if error.to_string() == "reconsent_required" {
                    self.reconsent()?;
                }
                return Err(error);
            }

            self.projection_hash = Some(hash);
            self.projection_dirty = false;
            self.projection_written_at = Utc::now();
        }
        Ok(())
    }
    pub async fn flush(&mut self) -> anyhow::Result<()> {
        for (id, r) in self.data.outbox.clone() {
            let owner = self
                .executor
                .ledger
                .rows
                .iter()
                .find(|row| row.id == id)
                .map(|row| row.event.agent.as_str());
            if owner
                .and_then(|id| self.data.metadata.get(id))
                .is_some_and(|m| {
                    m["reconsent_required"] == true
                        || contract::time(&m["grantExpiresAt"]).is_some_and(|t| t <= Utc::now())
                })
            {
                continue;
            }
            if self.data.blocked.contains_key(&id) {
                continue;
            }
            if contract::time(&r["decidedAt"]).is_some_and(|t| t < Utc::now() - Duration::hours(48))
            {
                self.data.outbox.remove(&id);
                continue;
            }
            match self.relay.result(&r).await {
                Ok(()) => {
                    self.data.outbox.remove(&id);
                    self.save()?;
                }
                Err(e) => {
                    let code = e.to_string();
                    if code == "reconsent_required" {
                        self.reconsent()?;
                        return Err(e);
                    }
                    if ["id_conflict", "seq_stale", "not_found"].contains(&code.as_str()) {
                        self.executor
                            .ha
                            .audit_calls
                            .lock()
                            .map_err(|_| anyhow::anyhow!("audit unavailable"))?
                            .clear();
                        self.executor
                            .ha
                            .logbook_ok
                            .store(false, std::sync::atomic::Ordering::Relaxed);
                        let mut failure = r.clone();
                        failure["status"] = json!("failed");
                        failure["code"] = json!(code);
                        failure["changes"] = json!([]);
                        let owner = self
                            .executor
                            .ledger
                            .rows
                            .iter()
                            .find(|row| row.id == id)
                            .map(|row| row.event.agent.as_str())
                            .unwrap_or("unknown");
                        self.audit(&failure, owner, "result_delivery")?;
                        self.data.blocked.insert(id, code);
                        self.save()?;
                    } else {
                        return Err(e);
                    }
                }
            }
        }
        Ok(())
    }
    fn activity(&self) -> anyhow::Result<Value> {
        let path = self.executor.ledger.dir.join("audit.jsonl");
        let text = match std::fs::read_to_string(path) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
            Err(e) => return Err(e.into()),
        };
        let mut latest = BTreeMap::new();
        for line in text.lines() {
            let row: Value = serde_json::from_str(line)?;
            if contract::time(&row["at"]).is_some_and(|t| t > Utc::now() - Duration::days(30))
                && let Some(id) = row["requestId"].as_str()
            {
                latest.insert(id.to_owned(), row);
            }
        }
        let mut rows = latest
            .into_values()
            .map(|mut row| {
                row["undo"] = self
                    .executor
                    .ledger
                    .rows
                    .iter()
                    .find(|r| r.id == row["requestId"].as_str().unwrap_or(""))
                    .map(|r| r.result["undo"].clone())
                    .unwrap_or(json!({"available":false,"until":null}));
                row
            })
            .collect::<Vec<_>>();
        rows.sort_by_key(|row| std::cmp::Reverse(contract::time(&row["at"])));
        Ok(json!({"activity":rows}))
    }
    fn lines(&self) -> Value {
        let now = Utc::now();
        let mut v = self
            .data
            .lines
            .values()
            .filter(|v| contract::time(&v["until"]).is_some_and(|t| t > now))
            .cloned()
            .collect::<Vec<_>>();
        for row in &self.executor.ledger.rows {
            if let Some(line) = activity_line(row, now) {
                v.push(line);
            }
        }
        for (id, m) in &self.data.metadata {
            if contract::time(&m["pausedUntil"]).is_some_and(|t| t > now) {
                v.push(json!({"source":"flightday_agents","key":format!("paused_{id}"),"text":format!("{id} paused · Resume in Agents"),"show":["home","briefing"],"excludeSurfaces":["night","bedroom"],"silent":true,"action":"resume"}));
            }
            if let Some(w) = warning(id, m, now) {
                v.push(w)
            }
        }
        json!({"lines":v})
    }
}
pub fn warning(id: &str, m: &Value, now: DateTime<Utc>) -> Option<Value> {
    let expired = m["reconsent_required"] == true
        || contract::time(&m["grantExpiresAt"]).is_some_and(|t| t <= now);
    let end = contract::time(&m["grantExpiresAt"]);
    if !expired && contract::time(&m["warningHiddenUntil"]).is_some_and(|t| t > now) {
        return None;
    }
    if !expired && end.is_none_or(|t| t - now > Duration::hours(72)) {
        return None;
    }
    Some(
        json!({"source":"flightday_agents","key":format!("reconsent_{id}"),"text":if expired {format!("{id}'s access ended · pair again")} else {format!("{id}'s access ends {} · pair again in Settings → Agents",end.unwrap().with_timezone(&m["timeZone"].as_str().and_then(|s|s.parse::<chrono_tz::Tz>().ok()).unwrap_or(chrono_tz::UTC)).format("%a %b %-d at %-I:%M %p"))},"show":["home","briefing"],"excludeSurfaces":["night","bedroom"],"silent":true,"action":"pair","status":if expired {"needs_setup"}else{"warning"}}),
    )
}
fn error(status: u16, code: &str) -> Response {
    let mut r = (
        StatusCode::from_u16(status).unwrap(),
        Json(json!({"error":{"code":code,"message":if code=="request_replaced"{"That request was replaced"}else{"Agent request refused."},"path":""}})),
    )
        .into_response();
    if status == 503 || status == 429 {
        r.headers_mut().insert("retry-after", "60".parse().unwrap());
    }
    r
}
pub async fn endpoint(State(app): State<crate::hub::App>, req: Request) -> Response {
    let Some(shared) = &app.agent else {
        return error(503, "not_configured");
    };
    let path = req.uri().path().to_owned();
    let method = req.method().to_string();
    let prefs = app.prefs_authorized(req.headers());
    let credential = req
        .headers()
        .get("authorization")
        .and_then(|h| h.to_str().ok())
        .and_then(|s| s.strip_prefix("Bearer "))
        .unwrap_or("")
        .to_owned();
    let mut s = shared.lock().await;
    let local = s
        .data
        .metadata
        .iter()
        .find(|(_, m)| {
            m["tokenHash"].as_str().is_some_and(|h| {
                bool::from(
                    h.as_bytes()
                        .ct_eq(format!("{:x}", Sha256::digest(credential.as_bytes())).as_bytes()),
                )
            })
        })
        .map(|(id, _)| id.clone());
    let local_route = path == "/v1/agent/requests"
        || path == "/v1/agent/state"
        || path.starts_with("/v1/agent/results/");
    if if local_route { local.is_none() } else { !prefs } {
        return error(401, "unauthorized");
    }
    let body = match axum::body::to_bytes(req.into_body(), 8192).await {
        Ok(b) => b,
        Err(_) => return error(413, "too_large"),
    };
    let doc: Value = if body.is_empty() {
        json!({})
    } else {
        match serde_json::from_slice(&body) {
            Ok(v) => v,
            Err(_) => return error(422, "invalid"),
        }
    };
    s.started_at = std::time::Instant::now();
    if let Ok(mut calls) = s.executor.ha.audit_calls.lock() {
        calls.clear();
    }
    s.executor
        .ha
        .logbook_ok
        .store(false, std::sync::atomic::Ordering::Relaxed);
    let is_pair_decision = method == "POST"
        && path.starts_with("/v1/agent/pair/")
        && !["/v1/agent/pair/window", "/v1/agent/pair/pending"].contains(&path.as_str());
    let mut pair_body = doc.clone();
    if is_pair_decision && pair_body.is_object() {
        pair_body["_agent"] = json!(
            s.data
                .binding
                .as_ref()
                .map(|b| b.0.clone())
                .unwrap_or_else(|| "unknown".into())
        );
    }
    let response = dispatch(&mut s, &method, &path, doc, local).await;
    if is_pair_decision {
        let failure = response.as_ref().err().map(ToString::to_string);
        if s.record_pair_decision(&path, &pair_body, failure.as_deref().map_or(Ok(()), Err))
            .await
            .is_err()
        {
            return error(503, "audit_unavailable");
        }
    }
    match response {
        Ok(v) => Json(v).into_response(),
        Err(e) => {
            let code = e.to_string();
            if code == "relay_backoff" {
                let status = s.relay.retry_status;
                let mut response = error(
                    status,
                    if status == 429 {
                        "rate_limited"
                    } else {
                        "product_disabled"
                    },
                );
                let seconds = s
                    .relay
                    .poll
                    .not_before
                    .map(|t| (t - Utc::now()).num_seconds().saturating_add(1).max(1))
                    .unwrap_or(60);
                response
                    .headers_mut()
                    .insert("retry-after", seconds.to_string().parse().unwrap());
                return response;
            }
            error(
                match code.as_str() {
                    "not_found" | "stale" => 404,
                    "confirm_expired" => 410,
                    "state_changed" => 409,
                    "unauthorized" => 401,
                    "expired" => 410,
                    "fingerprint_mismatch" | "ambiguous" | "request_replaced" => 409,
                    _ => 422,
                },
                match code.as_str() {
                    "not_found"
                    | "stale"
                    | "confirm_expired"
                    | "state_changed"
                    | "unauthorized"
                    | "expired"
                    | "fingerprint_mismatch"
                    | "ambiguous"
                    | "request_replaced" => &code,
                    _ => "invalid",
                },
            )
        }
    }
}
async fn dispatch(
    s: &mut Service,
    method: &str,
    path: &str,
    d: Value,
    local: Option<String>,
) -> anyhow::Result<Value> {
    let mut d = d;
    let mut tail = path.strip_prefix("/v1/agent/").unwrap_or("");
    if tail == "pair/window" {
        tail = "pair";
    } else if method == "GET" && tail == "pair" {
        tail = "pair/pending";
    } else if method == "POST"
        && tail.starts_with("pair/")
        && !["pair/pending", "pair/approve", "pair/deny"].contains(&tail)
    {
        anyhow::ensure!(d.is_object(), "invalid");
        let pending_id = &tail[5..];
        d["pendingId"] = json!(pending_id);
        if let Some(item) = s
            .data
            .pairing_snapshot
            .iter()
            .find(|p| p["id"] == pending_id)
        {
            d["clientId"] = item["clientId"].clone();
            d["fingerprint"] = item["fingerprint"].clone();
        }
        tail = match d["decision"].as_str() {
            Some("approve") => "pair/approve",
            Some("deny") => "pair/deny",
            _ => anyhow::bail!("invalid"),
        };
        d.as_object_mut().unwrap().remove("decision");
    }
    let pairing_name = d.get("name").cloned();
    if ["pair/approve", "pair/deny"].contains(&tail)
        && let Some(name) = &pairing_name
    {
        anyhow::ensure!(
            name.as_str().is_some_and(|n| !n.is_empty()
                && n.chars().count() <= 24
                && n.chars().all(|c| c.is_alphanumeric() || " _-".contains(c))),
            "invalid"
        );
    }
    if ["pair/approve", "pair/deny"].contains(&tail) {
        d.as_object_mut()
            .ok_or_else(|| anyhow::anyhow!("invalid"))?
            .remove("name");
    }
    match (method, tail) {
        ("GET", "pending") => {
            s.sweep().await?;
            Ok(
                json!({"pending":s.data.pending.iter().map(|(id,p)|json!({"requestId":id,"expiresAt":p.envelope["body"]["expiresAt"],"action":p.envelope["body"]["action"],"agent":s.agent(&p.envelope).map(|a|json!({"id":a.id,"name":display(&a.id)})),"params":p.envelope["body"]["params"],"headline":format!("{} · {}",s.agent(&p.envelope).map(|a|display(&a.id)).unwrap_or("Agent".into()),headline(&p.envelope["body"])),"plainText":true,"reasonQuoted":p.envelope["body"]["reason"],"surfaces":["panel","apps"],"excludeSurfaces":["tv","bedroom","watch"],"silent":true,"wake":false})).collect::<Vec<_>>()}),
            )
        }
        ("POST", t) if t.starts_with("pending/") => {
            anyhow::ensure!(contract::valid_schema("confirm-request", &d), "invalid");
            let by = d["by"].as_str().unwrap();
            anyhow::ensure!(
                ["panel", "iphone", "ipad", "mac"].contains(&by),
                "unauthorized"
            );
            let result = s.decide(&t[8..], d["decision"] == "allow", by).await?;
            if result["code"] == "confirm_expired" {
                anyhow::bail!("confirm_expired")
            }
            if result["code"] == "state_changed" {
                anyhow::bail!("state_changed")
            }
            Ok(json!({"result":result}))
        }
        ("POST", t) if t.starts_with("activity/") && t.ends_with("/undo") => {
            let by = d["by"].as_str().unwrap_or("");
            anyhow::ensure!(
                ["panel", "iphone", "ipad", "mac"].contains(&by),
                "unauthorized"
            );
            let id = t
                .strip_prefix("activity/")
                .unwrap()
                .strip_suffix("/undo")
                .unwrap();
            let row = s
                .executor
                .ledger
                .rows
                .iter()
                .find(|r| r.id == id)
                .cloned()
                .ok_or_else(|| anyhow::anyhow!("not_found"))?;
            let a = s
                .executor
                .agents
                .iter()
                .find(|a| a.id == row.event.agent)
                .cloned()
                .ok_or_else(|| anyhow::anyhow!("not_found"))?;
            let original = row.result;
            anyhow::ensure!(original["undo"]["available"] == true, "undo_unavailable");
            let now = Utc::now();
            let request = json!({"schema":"flightday.action-request/v1","id":id,"nonce":"person_undo_00000000000000","issuedAt":now,"expiresAt":now+Duration::minutes(10),"action":"undo","params":{},"undoOf":id});
            let local_restore = s.note_restore(&request, &a.id)?;
            let history = s.executor.ledger.events();
            if let (Some(from), Some(to), Some(period)) = (
                original["changes"][0]["from"]["value"].as_f64(),
                original["changes"][0]["to"]["value"].as_f64(),
                original["changes"][0]["target"].as_str(),
            ) && let Some(row) = s.executor.ledger.rows.iter_mut().find(|row| row.id == id)
            {
                row.extra_events.push(policy::Event {
                    at: now,
                    agent: a.id.clone(),
                    action: "comfort.nudge".into(),
                    code: "ok".into(),
                    period: period.into(),
                    delta: from - to,
                    reserved: true,
                });
            }
            let mut reservation = original.clone();
            reservation["changes"] = json!([]);
            reservation["undo"] = json!({"available":false,"until":null});
            reservation["seq"] = json!(original["seq"].as_u64().unwrap() + 1);
            reservation["status"] = json!("failed");
            reservation["code"] = json!("ha_unavailable");
            reservation["message"] =
                json!("Undo was interrupted. Check the house before trying again.");
            reservation["confirmedBy"] = json!(screen_label(by));
            reservation["decidedAt"] = json!(now);
            s.freeze(reservation, &a.id, "undo")?;
            let mut result = if let Some(restore) = local_restore {
                let e = json!({"body":restore});
                let mut out = s.note(&e, &a.id)?;
                s.executor
                    .ha
                    .note_log(&a.id, e["body"]["action"] == "note.clear")
                    .await;
                out["status"] = json!("undone");
                out["undo"] = json!({"available":false,"until":null});
                out
            } else {
                s.executor
                    .ha
                    .undo_person(&request, &original, &a, &history)
                    .await?
            };
            result["seq"] = json!(original["seq"].as_u64().unwrap() + 1);
            result["confirmedBy"] = json!(screen_label(by));
            s.freeze(result, &a.id, "undo")
        }
        ("GET", "activity") => s.activity(),
        ("GET", "lines") => Ok(s.lines()),
        ("PATCH", "agents") => {
            let enabled = d["enabled"]
                .as_bool()
                .ok_or_else(|| anyhow::anyhow!("invalid"))?;
            s.data.off = !enabled;
            s.save()?;
            s.sweep().await?;
            Ok(json!({"enabled":enabled}))
        }
        ("GET", "agents") => Ok(
            json!({"agents":s.executor.agents.iter().map(|a|registry_view(a,s.data.metadata.get(&a.id).unwrap_or(&Value::Null))).collect::<Vec<_>>(),"status":if !s.data.blocked.is_empty() || s.data.relay_error.is_some(){"error"}else if s.data.off{"off"}else if s.executor.agents.is_empty() || (!s.pulling_allowed() && s.executor.agents.iter().any(|a|s.data.metadata.get(&a.id).is_none_or(|m|m["kind"]!="local"))){"needs_setup"}else{"on"}}),
        ),
        ("POST", "agents") => {
            let id = d["id"].as_str().ok_or_else(|| anyhow::anyhow!("invalid"))?;
            anyhow::ensure!(contract::matches(r"^[a-z][a-z0-9_]{1,15}$", id), "invalid");
            anyhow::ensure!(!s.executor.agents.iter().any(|a| a.id == id), "invalid");
            s.executor.agents.push(Agent {
                id: id.into(),
                grant_families: vec![],
                enabled: true,
                ask_first: true,
            });
            s.data.metadata.insert(id.into(),json!({"createdAt":Utc::now(),"pairedAt":Utc::now(),"kind":"local","askFirstUntil":Utc::now()+Duration::hours(48)}));
            use base64::Engine;
            let token =
                base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(rand::random::<[u8; 32]>());
            s.data.metadata.get_mut(id).unwrap()["tokenHash"] =
                json!(format!("{:x}", Sha256::digest(token.as_bytes())));
            s.save()?;
            Ok(json!({"id":id,"bearer":token}))
        }
        ("PATCH", t) if t.starts_with("agents/") => {
            let id = &t[7..];
            let a = s
                .executor
                .agents
                .iter_mut()
                .find(|a| a.id == id)
                .ok_or_else(|| anyhow::anyhow!("not_found"))?;
            if let Some(v) = d["enabled"].as_bool() {
                a.enabled = v
            }
            if let Some(v) = d["askFirst"].as_bool() {
                anyhow::ensure!(v || ask_first_can_change(&s.data.metadata, id), "invalid");
                a.ask_first = v
            }
            let m = s.data.metadata.entry(id.into()).or_insert(json!({}));
            if d["dismissWarning"] == true {
                m["warningHiddenUntil"] = json!(
                    (Utc::now() + Duration::hours(24))
                        .min(contract::time(&m["grantExpiresAt"]).unwrap_or(Utc::now()))
                );
            }
            if d["pause"] == true {
                m["pausedUntil"] = json!(Utc::now() + Duration::hours(1))
            }
            if d["resume"] == true {
                m["pausedUntil"] = Value::Null;
                for row in &mut s.executor.ledger.rows {
                    if row.event.agent == id
                        && [
                            "never_tier",
                            "policy_denied",
                            "invalid",
                            "unknown_action",
                            "confirm_denied",
                        ]
                        .contains(&row.event.code.as_str())
                    {
                        row.event.code = "resumed".into();
                    }
                }
                s.executor.ledger.save()?;
            }
            s.save()?;
            Ok(json!({"stored":true}))
        }
        ("POST", "revoke-all") => {
            s.data.off = true;
            for m in s.data.metadata.values_mut() {
                if let Some(m) = m.as_object_mut() {
                    m.remove("tokenHash");
                }
            }
            for a in &mut s.executor.agents {
                a.enabled = false;
            }
            let ids = s.data.pending.keys().cloned().collect::<Vec<_>>();
            for id in ids {
                s.decide(&id, false, "panel").await?;
            }
            s.save()?;
            s.relay.revoke_all().await?;
            Ok(json!({"stored":true}))
        }
        ("POST", "pair") => {
            anyhow::ensure!(
                contract::valid_schema("relay#hubPairWindowRequest", &d),
                "invalid"
            );
            anyhow::ensure!(
                ["panel", "iphone", "ipad", "mac"].contains(&d["by"].as_str().unwrap_or("")),
                "unauthorized"
            );
            let id = d["agent"].as_str().unwrap_or("dot");
            anyhow::ensure!(contract::matches(r"^[a-z][a-z0-9_]{1,15}$", id), "invalid");
            if !s.executor.agents.iter().any(|a| a.id == id) {
                s.executor.agents.push(Agent {
                    id: id.into(),
                    grant_families: vec![],
                    enabled: true,
                    ask_first: true,
                });
                s.data
                    .metadata
                    .insert(id.into(), json!({"createdAt":Utc::now(),"kind":"relay"}));
            }
            s.data.binding = Some((id.into(), Utc::now() + Duration::minutes(10)));
            s.pairing_polled_at = None;
            s.pairing_current.clear();
            s.save()?;
            Ok(json!({"expiresAt":Utc::now()+Duration::minutes(10)}))
        }
        ("GET", "pair/pending") => {
            anyhow::ensure!(
                s.data
                    .binding
                    .as_ref()
                    .is_some_and(|(_, t)| *t > Utc::now()),
                "not_found"
            );
            s.poll_pairing().await?;
            Ok(pairing::pending(s.pairing_current.clone()))
        }
        ("DELETE", "pair") => {
            s.data.binding = None;
            s.pairing_current.clear();
            s.save()?;
            Ok(json!({"closed":true}))
        }

        ("POST", "pair/approve" | "pair/deny") => {
            anyhow::ensure!(
                s.data
                    .binding
                    .as_ref()
                    .is_some_and(|(_, t)| *t > Utc::now()),
                "not_found"
            );
            let by = d["by"].as_str().unwrap_or("");
            anyhow::ensure!(
                ["panel", "iphone", "ipad", "mac"].contains(&by),
                "unauthorized"
            );
            let mut payload = d.clone();
            payload
                .as_object_mut()
                .ok_or_else(|| anyhow::anyhow!("invalid"))?
                .remove("by");
            let route = if tail == "pair/approve" {
                "/products/flightday/device/approve"
            } else {
                "/products/flightday/device/deny"
            };
            let current = s
                .relay
                .send("GET", "/products/flightday/device/pending", None)
                .await?;
            let entries = pairing::items(&current)?;
            let pending_id = payload["pendingId"].clone();
            if let Some(old) = s
                .data
                .pairing_snapshot
                .iter()
                .find(|p| p["id"] == pending_id)
                && !entries.iter().any(|p| p["id"] == pending_id)
                && (s.data.approved_binding.is_none()
                    || entries
                        .iter()
                        .any(|item| item["clientId"] == old["clientId"]))
            {
                if contract::time(&old["expiresAt"]).is_none_or(|t| t <= Utc::now()) {
                    anyhow::bail!("expired")
                }
                anyhow::bail!("request_replaced")
            }
            if tail == "pair/approve"
                && let Some(item) = entries.iter().find(|p| {
                    if pending_id.is_null() {
                        p["clientId"] == payload["clientId"]
                    } else {
                        p["id"] == pending_id
                    }
                })
            {
                anyhow::ensure!(
                    item["scopes"]
                        .as_array()
                        .is_some_and(|a| a.iter().all(|scope| scope
                            .as_str()
                            .is_some_and(|scope| pairing::SCOPES.contains(&scope)))),
                    "invalid"
                );
                anyhow::ensure!(
                    item["fingerprint"] == payload["fingerprint"],
                    "fingerprint_mismatch"
                );
                payload["fingerprint"] = item["fingerprint"].clone();
                payload["pendingId"] = item["id"].clone();
            }
            let result = s.relay.send("POST", route, Some(&payload)).await?;
            pairing::receipt(&result, tail == "pair/approve", &payload["pendingId"])?;
            let id = s.data.binding.as_ref().unwrap().0.clone();
            if tail == "pair/approve" {
                let client = payload["clientId"]
                    .as_str()
                    .ok_or_else(|| anyhow::anyhow!("invalid"))?;
                s.data.approved_binding = Some((
                    id.clone(),
                    client.into(),
                    Utc::now() + Duration::minutes(10),
                ));
                s.data.metadata.entry(id.clone()).or_insert(json!({}))["clientId"] = json!(client);
                let metadata = s.data.metadata.get_mut(&id).unwrap();
                metadata["kind"] = json!("relay");
                if metadata["pairedAt"].is_null() {
                    metadata["pairedAt"] = json!(Utc::now());
                    if s.executor
                        .agents
                        .iter()
                        .any(|a| a.id == id && a.grant_families.is_empty())
                    {
                        metadata["askFirstUntil"] = json!(Utc::now() + Duration::hours(48));
                    }
                }
                if let Some(name) = pairing_name {
                    metadata["name"] = name;
                }
            }
            s.data.binding = None;
            s.pairing_current.clear();
            s.save()?;
            Ok(result)
        }
        ("GET", "public-keys") => Ok(
            json!({"keys":s.data.public_keys.iter().filter(|k|contract::time(&k["retireAt"]).is_none_or(|t|t>Utc::now())).map(|k|{let mut k=k.clone();k.as_object_mut().unwrap().remove("retireAt");k}).collect::<Vec<_>>()}),
        ),
        ("POST", "requests") => {
            let id = local.unwrap();
            anyhow::ensure!(
                contract::validate("action-request", &d, Utc::now(), &json!({})).is_ok(),
                "invalid"
            );
            let metadata = s.data.metadata.entry(id.clone()).or_insert(json!({}));
            let family = metadata["localFamily"]
                .as_str()
                .map(str::to_owned)
                .unwrap_or_else(pairing::event_id);
            metadata["localFamily"] = json!(family);
            let a = s.executor.agents.iter_mut().find(|a| a.id == id).unwrap();
            if !a.grant_families.contains(&family) {
                a.grant_families.push(family.clone());
            }
            s.save()?;
            let e = json!({"id":d["id"],"product":"flightday","type":"flightday.action-request/v1","agent":{"clientId":"local","grantFamily":family,"grantExpiresAt":Utc::now()+Duration::days(30)},"receivedAt":Utc::now(),"sha256":contract::hash(&d),"body":d});
            s.process(&e).await
        }
        ("GET", t) if t.starts_with("results/") => {
            let id = local.unwrap();
            Ok(s.executor
                .ledger
                .rows
                .iter()
                .find(|r| r.id == t[8..] && r.event.agent == id)
                .ok_or_else(|| anyhow::anyhow!("not_found"))?
                .result
                .clone())
        }
        ("GET", "state") => {
            let a = s
                .executor
                .agents
                .iter()
                .find(|a| a.id == local.as_deref().unwrap())
                .unwrap();
            let l = s.executor.ha.read(a).await?;
            projection::build(&l, &s.executor.ledger.events(), Utc::now())
        }
        _ => anyhow::bail!("not_found"),
    }
}
impl Service {
    pub fn relay_failed(&mut self) -> anyhow::Result<()> {
        if self.data.relay_error.is_none() {
            self.data.relay_error = Some(Utc::now());
        }
        self.save()
    }
    pub fn relay_recovered(&mut self) -> anyhow::Result<()> {
        if self.data.outbox.is_empty() {
            self.data.relay_error = None;
        }
        self.save()
    }
    pub fn reconsent(&mut self) -> anyhow::Result<()> {
        self.data.relay_error = None;
        for a in &self.executor.agents {
            if self
                .data
                .metadata
                .get(&a.id)
                .is_some_and(|m| m["kind"] == "local")
            {
                continue;
            }
            self.data.metadata.entry(a.id.clone()).or_insert(json!({}))["reconsent_required"] =
                json!(true);
        }
        self.save()
    }
    pub fn pulling_allowed(&self) -> bool {
        self.executor.agents.iter().any(|a| {
            if self
                .data
                .metadata
                .get(&a.id)
                .is_some_and(|m| m["kind"] == "local")
            {
                return false;
            }
            !a.grant_families.is_empty()
                && self.data.metadata.get(&a.id).is_none_or(|m| {
                    m["reconsent_required"] != true
                        && contract::time(&m["grantExpiresAt"]).is_none_or(|t| t > Utc::now())
                })
        }) || self
            .data
            .approved_binding
            .as_ref()
            .is_some_and(|(_, _, until)| *until > Utc::now())
    }
}
pub fn openapi(v: &mut Value) {
    for (path, methods) in [
        ("pending", vec!["get"]),
        ("pending/{id}", vec!["post"]),
        ("activity", vec!["get"]),
        ("activity/{id}/undo", vec!["post"]),
        ("agents", vec!["get", "post", "patch"]),
        ("agents/{id}", vec!["patch"]),
        ("pair", vec!["get", "post", "delete"]),
        ("pair/window", vec!["post", "delete"]),
        ("pair/{pendingId}", vec!["post"]),
        ("pair/pending", vec!["get"]),
        ("pair/approve", vec!["post"]),
        ("pair/deny", vec!["post"]),
        ("lines", vec!["get"]),
        ("requests", vec!["post"]),
        ("results/{id}", vec!["get"]),
        ("state", vec!["get"]),
        ("revoke-all", vec!["post"]),
        ("public-keys", vec!["get"]),
    ] {
        for method in methods {
            v["paths"][format!("/v1/agent/{path}")][method] = json!({"summary":"Agent control; disabled unless configured","security":[{if ["requests","results/{id}","state"].contains(&path){"agent_token"}else{"prefs_token"}:[]}],"responses":{"200":{"description":"Resource"},"401":{"description":"Unauthorized"},"404":{"description":"Not found"},"409":{"description":"State changed"},"410":{"description":"Confirm expired"},"422":{"description":"Invalid"},"503":{"description":"Not configured; Retry-After"}}});
        }
    }
    v["components"]["securitySchemes"]["agent_token"] = json!({"type":"http","scheme":"bearer"});
}

fn ask_first_can_change(metadata: &BTreeMap<String, Value>, id: &str) -> bool {
    metadata
        .get(id)
        .is_none_or(|m| contract::time(&m["askFirstUntil"]).is_none_or(|t| t <= Utc::now()))
}

fn screen_label(by: &str) -> &str {
    match by {
        "panel" => "Kitchen panel",
        "iphone" => "iPhone",
        "ipad" => "iPad",
        "mac" => "Mac",
        _ => "Screen",
    }
}
fn headline(r: &Value) -> String {
    let p = &r["params"];
    match r["action"].as_str().unwrap_or("") {
        "thermostat.set_mode" => format!(
            "Switch the thermostat to {}?",
            p["mode"].as_str().unwrap_or("Off")
        ),
        "alarm.set_day" => format!(
            "Turn {} the {} alarm every week?",
            if p["on"] == true { "on" } else { "off" },
            p["day"].as_str().unwrap_or("day")
        ),
        "goodnight.start" => "Start Goodnight?".into(),
        "note.post" => "Post this note?".into(),
        "note.clear" => "Remove this note?".into(),
        "house.ping" => "Check the agent connection?".into(),
        "light.set" => format!(
            "Turn {} {}?",
            if p["on"] == true { "on" } else { "off" },
            p["target"].as_str().unwrap_or("light").replace('_', " ")
        ),
        "vacuum.clean_rooms" => "Clean the selected rooms?".into(),
        "schedule.set_tomorrow_wake" => format!(
            "Wake at {} tomorrow only?",
            p["time"].as_str().unwrap_or("the selected time")
        ),
        _ => "Allow this house change?".into(),
    }
}

fn registry_view(a: &Agent, m: &Value) -> Value {
    json!({"id":a.id,"name":m["name"].as_str().unwrap_or(&a.id),"kind":m["kind"].as_str().unwrap_or("relay"),"clientId":m["clientId"],"grantFamilies":a.grant_families,"enabled":a.enabled,"askFirst":a.ask_first,"askFirstUntil":m["askFirstUntil"],"pausedUntil":m["pausedUntil"],"createdAt":m["createdAt"],"pairedAt":m["pairedAt"],"grantExpiresAt":m["grantExpiresAt"],"state":if m["reconsent_required"]==true{"reconsent_required"}else{"active"},"warning":warning(&a.id,m,Utc::now())})
}
fn display(value: &str) -> String {
    let mut value = value.replace('_', " ");
    if let Some(first) = value.get_mut(0..1) {
        first.make_ascii_uppercase();
    }
    value
}
fn activity_line(row: &Row, now: DateTime<Utc>) -> Option<Value> {
    let result = &row.result;
    let at = contract::time(&result["decidedAt"])?;
    if at < now - Duration::minutes(10)
        || !["done", "undone"].contains(&result["status"].as_str().unwrap_or(""))
        || row.event.action.starts_with("note.")
        || row.event.action == "house.ping"
    {
        return None;
    }
    let change = &result["changes"][0];
    let target = display(change["target"].as_str().unwrap_or("house"));
    let actor = display(&row.event.agent);
    let text = if result["status"] == "undone" {
        format!("Undid {actor}'s change")
    } else {
        format!(
            "{actor} {}",
            match row.event.action.as_str() {
                "light.set" => format!(
                    "turned {} {target}",
                    if change["to"]["on"] == true {
                        "on"
                    } else {
                        "off"
                    }
                ),
                "thermostat.set_mode" => format!(
                    "switched the thermostat to {}",
                    display(change["to"]["mode"].as_str().unwrap_or("off"))
                ),
                "comfort.nudge" => format!("updated the {target} target"),
                "schedule.set_tomorrow_wake" => "set tomorrow's wake".into(),
                "schedule.clear_tomorrow_wake" => "cleared tomorrow's wake override".into(),
                "vacuum.clean_rooms" => "started the vacuum".into(),
                "vacuum.dock" => "sent the vacuum home".into(),
                "vacuum.pause" => "paused the vacuum".into(),
                "goodnight.start" => "started Goodnight".into(),
                "alarm.set_day" => "changed a weekly alarm".into(),
                _ => "updated the house".into(),
            }
        )
    };
    let undo = if result["undo"]["available"] == true
        && contract::time(&result["undo"]["until"]).is_some_and(|t| t > now)
    {
        result["undo"].clone()
    } else {
        json!({"available":false,"until":null})
    };
    Some(
        json!({"source":"flightday_activity","key":format!("activity_{}",row.id),"requestId":row.id,"by":row.event.agent,"text":text,"at":at,"until":at+Duration::minutes(10),"show":["home"],"excludeSurfaces":["night","bedroom","tv"],"surfaces":["panel","apps"],"silent":true,"wake":false,"undo":undo,"undoLabel":if row.event.action=="vacuum.clean_rooms"{"Send it home"}else{"Undo"}}),
    )
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn monthly_warning_boundary_and_note_separation() {
        let now = Utc::now();
        assert!(
            warning(
                "test",
                &json!({"grantExpiresAt":now+Duration::hours(72)+Duration::seconds(1)}),
                now
            )
            .is_none()
        );
        let w = warning(
            "test",
            &json!({"grantExpiresAt":now+Duration::hours(72)}),
            now,
        )
        .unwrap();
        assert_eq!(w["source"], "flightday_agents");
        assert_eq!(w["excludeSurfaces"], json!(["night", "bedroom"]));
        assert_eq!(
            warning("test", &json!({"reconsent_required":true}), now).unwrap()["status"],
            "needs_setup"
        );
    }
}
