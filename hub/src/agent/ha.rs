//! Narrow HA adapter. No raw service API is exposed to callers.
use super::{contract, policy::Agent};
use chrono::{DateTime, Duration, Timelike, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};
#[derive(Clone, Serialize, Deserialize)]
pub struct Light {
    pub entity: String,
    pub bedroom: bool,
}
#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Targets {
    pub lights: BTreeMap<String, Light>,
    #[serde(default)]
    pub climate: Option<String>,
    #[serde(default)]
    pub roles: BTreeMap<String, String>,
    #[serde(default)]
    pub vacuum: Option<String>,
}
#[derive(Clone, Default)]
pub struct Helper {
    pub unit: String,
    pub value: f64,
    pub min: f64,
    pub max: f64,
    pub step: f64,
}
#[derive(Clone)]
pub struct Live {
    pub projection: Value,
    pub fetched_at: DateTime<Utc>,
    pub received_at: Option<DateTime<Utc>>,
    pub grant_expires_at: Option<DateTime<Utc>>,
    pub changed_at: DateTime<Utc>,
    pub tz: chrono_tz::Tz,
    pub staging: bool,
    pub agent_enabled: bool,
    pub alarm_master: bool,
    pub weekly_wake: String,
    pub helpers: BTreeMap<String, Helper>,
    pub hvac_modes: Vec<String>,
    pub rooms: BTreeMap<String, i64>,
    pub recent_manual: BTreeSet<String>,
    pub(crate) states: BTreeMap<String, Value>,
}
#[derive(Clone)]
pub struct Ha {
    client: reqwest::Client,
    url: String,
    token: String,
    pub targets: Targets,
    pub(super) audit_calls: std::sync::Arc<std::sync::Mutex<Vec<Value>>>,
    pub(super) logbook_ok: std::sync::Arc<std::sync::atomic::AtomicBool>,
}
impl Ha {
    pub(super) async fn note_log(&self, agent: &str, clear: bool) {
        let logged=self.call("logbook","log",json!({"name":"Flight Day","message":format!("{} {} a note",agent,if clear{"cleared"}else{"posted"})})).await.is_ok();
        self.logbook_ok
            .store(logged, std::sync::atomic::Ordering::Relaxed);
    }

    pub(super) async fn pair_log(&self, agent: &str, action: &str) {
        let logged = self
            .call(
                "logbook",
                "log",
                json!({"name":"Flight Day","message":format!("Agent {agent} pairing {action}")}),
            )
            .await
            .is_ok();
        self.logbook_ok
            .store(logged, std::sync::atomic::Ordering::Relaxed);
    }

    pub fn new(url: &str, token: String, targets: Targets) -> anyhow::Result<Self> {
        let u = reqwest::Url::parse(url)?;
        anyhow::ensure!(
            matches!(u.scheme(), "http" | "https")
                && u.username().is_empty()
                && u.password().is_none(),
            "invalid HA configuration"
        );
        for l in targets.lights.values() {
            anyhow::ensure!(
                contract::matches(r"^(light|switch)\.[a-z0-9_]+$", &l.entity),
                "invalid target mapping"
            )
        }
        Ok(Self {
            client: reqwest::Client::builder()
                .timeout(std::time::Duration::from_secs(8))
                .redirect(reqwest::redirect::Policy::none())
                .build()?,
            url: url.trim_end_matches('/').into(),
            token,
            targets,
            audit_calls: std::sync::Arc::default(),
            logbook_ok: std::sync::Arc::new(std::sync::atomic::AtomicBool::new(true)),
        })
    }
    async fn get(&self, path: &str) -> anyhow::Result<Value> {
        self.client
            .get(format!("{}{path}", self.url))
            .bearer_auth(&self.token)
            .send()
            .await
            .map_err(|_| anyhow::anyhow!("ha_unavailable"))?
            .error_for_status()
            .map_err(|_| anyhow::anyhow!("ha_unavailable"))?
            .json()
            .await
            .map_err(|_| anyhow::anyhow!("ha_unavailable"))
    }
    pub async fn read(&self, agent: &Agent) -> anyhow::Result<Live> {
        let config = self.get("/api/config").await?;
        let raw = self.get("/api/states").await?;
        let now = Utc::now();
        let states: BTreeMap<String, Value> = raw
            .as_array()
            .ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?
            .iter()
            .filter_map(|x| Some((x["entity_id"].as_str()?.to_owned(), x.clone())))
            .collect();
        let mut states = states;
        for (role, entity) in &self.targets.roles {
            if let Some(v) = states.get(entity).cloned() {
                states.insert(role.clone(), v);
            }
        }
        let st = |id: &str| {
            states
                .get(id)
                .and_then(|v| v["state"].as_str())
                .filter(|s| !matches!(*s, "unavailable" | "unknown"))
        };
        let tz: chrono_tz::Tz = config["time_zone"]
            .as_str()
            .ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?
            .parse()?;
        let local = now.with_timezone(&tz);
        let tomorrow = local.date_naive().succ_opt().unwrap();
        let day = tomorrow.format("%a").to_string().to_lowercase();
        let weekly = st(&format!("wake_{day}")).ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?;
        let weekly = weekly
            .get(..5)
            .ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?
            .to_owned();
        let override_raw = st("wake_override").ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?;
        let over = if override_raw.starts_with(&tomorrow.to_string()) {
            override_raw.get(11..16).map(str::to_owned)
        } else {
            None
        };
        let wake = over.clone().unwrap_or(weekly.clone());
        let sleep = st("sleep_mode").ok_or_else(|| anyhow::anyhow!("ha_unavailable"))? == "on";
        let launch = st("launch_state").ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?;
        // Before the morning wake, quiet ends at today's effective wake + 30m. At night it continues until tomorrow.
        let today_day = local.format("%a").to_string().to_lowercase();
        let today_weekly =
            st(&format!("wake_{today_day}")).ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?;
        let today_wake = if override_raw.starts_with(&local.date_naive().to_string()) {
            override_raw.get(11..16).unwrap_or("")
        } else {
            today_weekly.get(..5).unwrap_or("")
        };
        let parsed = chrono::NaiveTime::parse_from_str(today_wake, "%H:%M")?;
        let quiet = sleep
            || launch != "up"
                && (local.hour() >= 22 || local.time() < parsed + Duration::minutes(30));
        let unit = match config["unit_system"]["temperature"].as_str() {
            Some("°F") => "F",
            Some("°C") => "C",
            _ => anyhow::bail!("ha_unavailable"),
        };
        let mut helpers = BTreeMap::new();
        let mut targets = json!({});
        for p in ["night", "wake", "day"] {
            let id = format!("temperature_{p}");
            let h = states
                .get(&id)
                .ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?;
            let attr = &h["attributes"];
            let helper = Helper {
                unit: attr["unit_of_measurement"]
                    .as_str()
                    .unwrap_or("")
                    .trim_start_matches('°')
                    .into(),
                value: st(&id)
                    .ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?
                    .parse()?,
                min: attr["min"]
                    .as_f64()
                    .ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?,
                max: attr["max"]
                    .as_f64()
                    .ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?,
                step: attr["step"]
                    .as_f64()
                    .ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?,
            };
            anyhow::ensure!(
                [helper.value, helper.min, helper.max, helper.step]
                    .iter()
                    .all(|n| n.is_finite())
                    && helper.step > 0.,
                "ha_unavailable"
            );
            targets[p] = json!(helper.value);
            helpers.insert(p.into(), helper);
        }
        // Names are used only as an exclusion list, never exported with the projection.
        let private_words = states
            .iter()
            .filter(|(entity, _)| entity.starts_with("person."))
            .filter_map(|(_, v)| v["attributes"]["friendly_name"].as_str())
            .flat_map(|name| name.split_whitespace().map(str::to_ascii_lowercase))
            .filter(|word| word.len() >= 2)
            .collect::<Vec<_>>();
        let safe_key = |key: &str| {
            !private_words
                .iter()
                .any(|word| format!("_{key}_").contains(&format!("_{word}_")))
        };
        let mut recent = BTreeSet::new();
        let mut lights = vec![];
        let mut changed = DateTime::<Utc>::MIN_UTC;
        for (k, l) in &self.targets.lights {
            if !safe_key(k) {
                continue;
            }
            let Some(v) = states.get(&l.entity) else {
                continue;
            };
            let Some(state) = st(&l.entity) else { continue };
            let t = contract::time(&v["last_changed"]).unwrap_or(now);
            changed = changed.max(t);
            // Unattributed recent changes are conservatively treated as manual.
            if now - t < Duration::minutes(2) {
                recent.insert(k.clone());
            }
            lights.push(json!({"key":k,"on":state=="on","bedroom":l.bedroom,"brightness_pct":v["attributes"]["brightness"].as_f64().map(|b|(b/255.*100.).round()as i64)}));
        }
        for id in [
            self.targets.climate.as_deref().unwrap_or(""),
            "wake_override",
            "comfort_status",
        ] {
            changed = changed.max(
                states
                    .get(id)
                    .and_then(|v| contract::time(&v["last_changed"]))
                    .unwrap_or(now),
            );
        }
        let vac = states
            .get(self.targets.vacuum.as_deref().unwrap_or(""))
            .cloned()
            .unwrap_or(Value::Null);
        // Room IDs must be supplied by the current HA map attributes, never by a request or a stale local file.
        let mut rooms = BTreeMap::new();
        if self.targets.vacuum.is_some()
            && let Ok(response) = self
                .client
                .post(format!(
                    "{}/api/services/roborock/get_maps?return_response",
                    self.url
                ))
                .bearer_auth(&self.token)
                .json(&json!({"entity_id":self.targets.vacuum.as_deref().unwrap_or("")}))
                .send()
                .await
            && response.status().is_success()
            && let Ok(value) = response.json::<Value>().await
            && let Some(maps) = value["service_response"]
                [self.targets.vacuum.as_deref().unwrap_or("")]["maps"]
                .as_array()
                .or_else(|| {
                    value["response"][self.targets.vacuum.as_deref().unwrap_or("")]["maps"]
                        .as_array()
                })
            && let Some(rows) = maps
                .iter()
                .find(|m| m["flag"] == 0)
                .and_then(|m| m["rooms"].as_object())
        {
            let mut collisions = BTreeSet::new();
            for (id, name) in rows {
                if let (Ok(id), Some(name)) = (id.parse::<i64>(), name.as_str()) {
                    let key = name
                        .to_ascii_lowercase()
                        .split_whitespace()
                        .collect::<Vec<_>>()
                        .join("_");
                    if id > 0
                        && safe_key(&key)
                        && contract::matches(r"^[a-z0-9_]{1,40}$", &key)
                        && rooms.insert(key.clone(), id).is_some()
                    {
                        collisions.insert(key);
                    }
                }
            }
            for key in collisions {
                rooms.remove(&key);
            }
        }
        let mut alarm_days = json!({});
        for day in ["mon", "tue", "wed", "thu", "fri", "sat", "sun"] {
            alarm_days[day] =
                json!({"on":st(&format!("alarm_{day}")),"wake":st(&format!("wake_{day}"))});
        }
        let projection = json!({"agents":{"enabled":st("agents")==Some("on")},"quiet":{"active":quiet},"sleep":{"sleepMode":sleep,"launchState":launch,"tomorrow":{"date":tomorrow.to_string(),"alarmOn":st(&format!("alarm_{day}"))==Some("on"),"wake":wake,"override":over}},"comfort":{"mode":st(self.targets.climate.as_deref().unwrap_or("")),"status":st("comfort_status"),"unit":unit,"targets":targets},"lights":lights,"alarmDays":alarm_days,"scenes":[],"vacuum":{"state":st(self.targets.vacuum.as_deref().unwrap_or("")),"battery":vac["attributes"]["battery_level"],"error":vac["attributes"]["error"]}});
        Ok(Live {
            projection,
            fetched_at: now,
            received_at: None,
            grant_expires_at: None,
            changed_at: changed,
            tz,
            staging: false,
            agent_enabled: st(&format!("agent_{}", agent.id)) == Some("on"),
            alarm_master: st("alarm_master") == Some("on"),
            weekly_wake: weekly,
            helpers,
            hvac_modes: states
                .get(self.targets.climate.as_deref().unwrap_or(""))
                .and_then(|v| v["attributes"]["hvac_modes"].as_array())
                .map(|a| {
                    a.iter()
                        .filter_map(Value::as_str)
                        .map(str::to_owned)
                        .collect()
                })
                .unwrap_or_default(),
            rooms,
            recent_manual: recent,
            states,
        })
    }
    async fn call(&self, domain: &str, service: &str, mut data: Value) -> anyhow::Result<()> {
        if let Some(entity) = data["entity_id"].as_str() {
            if let Some(mapped) = self.targets.roles.get(entity) {
                data["entity_id"] = json!(mapped);
            } else {
                anyhow::ensure!(entity.contains('.') && !entity.is_empty(), "not_configured");
            }
        }

        if domain != "logbook" {
            self.audit_calls
                .lock()
                .map_err(|_| anyhow::anyhow!("audit unavailable"))?
                .push(json!({"domain":domain,"service":service,"entity":data["entity_id"]}));
        }
        self.client
            .post(format!("{}/api/services/{domain}/{service}", self.url))
            .bearer_auth(&self.token)
            .json(&data)
            .send()
            .await
            .map_err(|_| anyhow::anyhow!("ha_unavailable"))?
            .error_for_status()
            .map_err(|_| anyhow::anyhow!("ha_unavailable"))?;
        Ok(())
    }
    pub async fn execute_low(
        &self,
        r: &Value,
        agent: &Agent,
        before: &Live,
    ) -> anyhow::Result<Value> {
        self.execute_guarded(r, agent, before, None, false).await
    }
    pub(super) async fn execute_confirmed(
        &self,
        r: &Value,
        agent: &Agent,
        before: &Live,
    ) -> anyhow::Result<Value> {
        self.execute_guarded(r, agent, before, None, true).await
    }
    async fn execute_guarded(
        &self,
        r: &Value,
        agent: &Agent,
        before: &Live,
        undo_target: Option<&str>,
        confirmed: bool,
    ) -> anyhow::Result<Value> {
        // Re-read kill switches and guards immediately before dispatch. Medium is structurally excluded.
        let mut live = self.read(agent).await?;
        live.received_at = before.received_at;
        live.grant_expires_at = before.grant_expires_at;
        if let Some(target) = undo_target {
            anyhow::ensure!(
                confirmed || !live.recent_manual.contains(target),
                "recent_manual"
            );
            live.recent_manual.remove(target);
        }
        let decision = if confirmed {
            super::policy::decide_confirmation(r, &live, agent, &[], Utc::now())
        } else {
            super::policy::decide(r, &live, agent, &[], Utc::now())
        };
        if !((decision["status"] == "done" && decision["tier"] == "low")
            || (confirmed && decision["status"] == "pending_confirm"))
        {
            anyhow::bail!("{}", decision["code"].as_str().unwrap_or("policy_denied"));
        }
        anyhow::ensure!(
            contract::time(&r["expiresAt"]).is_some_and(|t| t > Utc::now()),
            "expired"
        );
        let a = r["action"].as_str().unwrap_or("");
        let p = &r["params"];
        let mut changes = vec![];
        let (domain, service, data, target, from, to): (
            String,
            String,
            Value,
            String,
            Value,
            Value,
        ) = match a {
            "house.ping" | "note.post" | "note.clear" => {
                let mut out = decision;
                out["status"] = json!("done");
                out["confirm"] = Value::Null;
                return Ok(out);
            }
            "light.set" => {
                let key = p["target"].as_str().unwrap();
                let light = self
                    .targets
                    .lights
                    .get(key)
                    .ok_or_else(|| anyhow::anyhow!("unknown_target"))?;
                let entity = &light.entity;
                let domain = entity.split('.').next().unwrap();
                let on = p["on"] == true;
                anyhow::ensure!(
                    domain != "switch" || p.get("brightness_pct").is_none(),
                    "invalid"
                );
                let v = &live.states[entity];
                let mut data = json!({"entity_id":entity});
                if domain == "light" && on {
                    let modes = v["attributes"]["supported_color_modes"]
                        .as_array()
                        .ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?;
                    if modes.contains(&json!("color_temp")) {
                        data["color_temp_kelvin"] = v["attributes"]["min_color_temp_kelvin"]
                            .as_u64()
                            .filter(|n| *n > 0 && *n <= 3000)
                            .map(Value::from)
                            .ok_or_else(|| anyhow::anyhow!("ha_unavailable"))?;
                    } else {
                        anyhow::ensure!(
                            !modes.iter().any(|m| ["rgb", "rgbw", "rgbww", "hs", "xy"]
                                .contains(&m.as_str().unwrap_or(""))),
                            "warm_unavailable"
                        );
                    }
                    if let Some(b) = p.get("brightness_pct") {
                        data["brightness_pct"] = b.clone();
                    }
                }
                if let Some(t) = p.get("transition_s")
                    && domain == "light"
                {
                    data["transition"] = t.clone();
                }
                let mut from = json!({"on":v["state"]=="on"});
                if v["state"] == "on"
                    && let Some(b) = v["attributes"]["brightness"]
                        .as_f64()
                        .filter(|b| *b > 0.0 && *b <= 255.0)
                {
                    from["brightness_pct"] =
                        json!((b / 255.0 * 100.0).round().clamp(1.0, 100.0) as u64);
                }
                let mut to = json!({"on":on});
                if on && let Some(b) = p.get("brightness_pct") {
                    to["brightness_pct"] = b.clone();
                }
                (
                    domain.to_owned(),
                    if on { "turn_on" } else { "turn_off" }.into(),
                    data,
                    key.to_owned(),
                    from,
                    to,
                )
            }
            "comfort.nudge" => {
                let period = p["period"].as_str().unwrap();
                let h = &live.helpers[period];
                let value = h.value + p["delta"].as_f64().unwrap();
                (
                    "input_number".into(),
                    "set_value".into(),
                    json!({"entity_id":format!("temperature_{period}"),"value":value}),
                    period.into(),
                    json!({"value":h.value}),
                    json!({"value":value}),
                )
            }
            "schedule.set_tomorrow_wake" | "schedule.clear_tomorrow_wake" => {
                let t = if a == "schedule.set_tomorrow_wake" {
                    format!(
                        "{} {}:00",
                        live.projection["sleep"]["tomorrow"]["date"]
                            .as_str()
                            .unwrap(),
                        p["time"].as_str().unwrap()
                    )
                } else {
                    "2000-01-01 00:00:00".into()
                };
                (
                    "input_datetime".into(),
                    "set_datetime".into(),
                    json!({"entity_id":"wake_override","datetime":t}),
                    "tomorrow_wake".into(),
                    json!({"time":live.projection["sleep"]["tomorrow"]["override"]}),
                    json!({"time":p["time"]}),
                )
            }
            "vacuum.clean_rooms" => (
                "vacuum".into(),
                "send_command".into(),
                json!({"entity_id":self.targets.vacuum.as_deref().unwrap_or(""),"command":"app_segment_clean","params":[{"segments":p["rooms"].as_array().unwrap().iter().map(|k|live.rooms[k.as_str().unwrap()]).collect::<Vec<_>>(),"repeat":1}]}),
                "vacuum".into(),
                json!({"state":live.projection["vacuum"]["state"]}),
                json!({"state":"cleaning"}),
            ),
            "vacuum.dock" | "vacuum.pause" => (
                "vacuum".into(),
                if a == "vacuum.dock" {
                    "return_to_base"
                } else {
                    "pause"
                }
                .into(),
                json!({"entity_id":self.targets.vacuum.as_deref().unwrap_or("")}),
                "vacuum".into(),
                json!({"state":live.projection["vacuum"]["state"]}),
                json!({"state":if a=="vacuum.dock"{"returning"}else{"paused"}}),
            ),
            "thermostat.set_mode" if confirmed => (
                "climate".into(),
                "set_hvac_mode".into(),
                json!({"entity_id":self.targets.climate.as_deref().unwrap_or(""),"hvac_mode":p["mode"]}),
                "thermostat".into(),
                json!({"mode":live.projection["comfort"]["mode"]}),
                json!({"mode":p["mode"]}),
            ),
            "alarm.set_day" if confirmed => {
                let day = p["day"].as_str().unwrap();
                let entity = format!("alarm_{day}");
                (
                    "input_boolean".into(),
                    if p["on"] == true {
                        "turn_on"
                    } else {
                        "turn_off"
                    }
                    .into(),
                    json!({"entity_id":entity}),
                    day.into(),
                    json!({"on":live.states[&entity]["state"]=="on"}),
                    json!({"on":p["on"]}),
                )
            }
            "goodnight.start" if confirmed => (
                "script".into(),
                "turn_on".into(),
                json!({"entity_id":"goodnight"}),
                "goodnight".into(),
                json!({}),
                json!({}),
            ),
            _ => anyhow::bail!("policy_denied"),
        };
        // State used for policy and precondition may not change between validation and dispatch.
        anyhow::ensure!(before.projection == live.projection, "state_changed");
        anyhow::ensure!(
            contract::time(&r["expiresAt"]).is_some_and(|t| t > Utc::now()),
            "expired"
        );
        let entity = data["entity_id"].clone();
        anyhow::ensure!(
            live.grant_expires_at.is_none_or(|t| t > Utc::now()),
            "agent_disabled"
        );
        self.call(&domain, &service, data).await?;
        let summary = match a {
            "light.set" => format!(
                "{} {}",
                if p["on"] == true {
                    "turned on"
                } else {
                    "turned off"
                },
                display_target(&target)
            ),
            "thermostat.set_mode" => {
                format!("switched the thermostat to {}", p["mode"].as_str().unwrap())
            }
            "goodnight.start" => "started Goodnight".into(),
            _ => format!("changed {}", display_target(&target)),
        };
        let logged=self.call("logbook","log",json!({"name":"Flight Day","message":format!("{} {}",if agent.id=="dot"{"Dot"}else{&agent.id},summary),"entity_id":entity})).await.is_ok();
        // Keep attribution outcome out of the closed wire result.
        self.logbook_ok
            .store(logged, std::sync::atomic::Ordering::Relaxed);
        let after = self.read(agent).await?;
        let verified = match a {
            "light.set" => after.projection["lights"].as_array().is_some_and(|a| {
                a.iter().any(|x| {
                    x["key"] == target
                        && x["on"] == to["on"]
                        && (to["brightness_pct"].is_null()
                            || x["brightness_pct"] == to["brightness_pct"])
                })
            }),
            "comfort.nudge" => after.helpers[&target].value == to["value"].as_f64().unwrap(),
            "schedule.set_tomorrow_wake" | "schedule.clear_tomorrow_wake" => {
                after.projection["sleep"]["tomorrow"]["override"] == to["time"]
            }
            "thermostat.set_mode" => after.projection["comfort"]["mode"] == to["mode"],
            "alarm.set_day" => {
                (after.states[entity.as_str().unwrap()]["state"] == "on")
                    == p["on"].as_bool().unwrap()
            }
            "goodnight.start" => true,
            _ => after.projection["vacuum"]["state"] == to["state"],
        };
        anyhow::ensure!(verified, "state_changed");
        if a == "light.set" && p["on"] == true {
            let entity = &self.targets.lights[p["target"].as_str().unwrap()].entity;
            let before = &live.states[entity]["attributes"];
            if before["supported_color_modes"]
                .as_array()
                .is_some_and(|a| a.contains(&json!("color_temp")))
            {
                anyhow::ensure!(
                    after.states[entity]["attributes"]["color_temp_kelvin"]
                        == before["min_color_temp_kelvin"]
                        && after.states[entity]["attributes"]["color_mode"] == "color_temp",
                    "state_changed"
                );
            }
        }
        changes.push(json!({"target":target,"from":from,"to":to}));
        let mut out = decision;
        out["status"] = json!("done");
        out["confirm"] = Value::Null;
        out["changes"] = json!(changes);
        if [
            "light.set",
            "comfort.nudge",
            "schedule.set_tomorrow_wake",
            "schedule.clear_tomorrow_wake",
            "vacuum.clean_rooms",
            "thermostat.set_mode",
            "alarm.set_day",
        ]
        .contains(&a)
        {
            let now = Utc::now();
            let until = if a == "comfort.nudge" {
                now.with_timezone(&live.tz)
                    .date_naive()
                    .succ_opt()
                    .unwrap()
                    .and_hms_opt(0, 0, 0)
                    .unwrap()
                    .and_local_timezone(live.tz)
                    .single()
                    .map(|t| t.with_timezone(&Utc))
                    .unwrap_or(now)
            } else if a.starts_with("schedule.") {
                let t = chrono::NaiveTime::parse_from_str(
                    live.projection["sleep"]["tomorrow"]["wake"]
                        .as_str()
                        .unwrap(),
                    "%H:%M",
                )?;
                now.with_timezone(&live.tz)
                    .date_naive()
                    .succ_opt()
                    .unwrap()
                    .and_time(t)
                    .and_local_timezone(live.tz)
                    .single()
                    .map(|t| t.with_timezone(&Utc) - Duration::minutes(10))
                    .unwrap_or(now)
            } else {
                now + Duration::minutes(30)
            };
            out["undo"] = json!({"available":until>now,"until":until.to_rfc3339()});
        }
        if a == "comfort.nudge" && live.projection["comfort"]["mode"] == "off" {
            out["message"] =
                json!("Saved the schedule target. The thermostat is Off, so nothing changes now.");
        }
        // Native services reject unknown `by` fields. Attribution goes to logbook; no prose from requests.
        Ok(out)
    }
}

impl Ha {
    /// Restore a low-tier execution receipt only while the house still matches its `to` state.
    /// Medium undo needs AGX-4; agent Off→on is never admitted here.
    pub(super) fn restore_request(
        &self,
        request: &Value,
        original: &Value,
        live: &Live,
    ) -> anyhow::Result<Value> {
        anyhow::ensure!(
            original["undo"]["available"] == true
                && contract::time(&original["undo"]["until"]).is_some_and(|t| t > Utc::now()),
            "undo_unavailable"
        );
        let change = original["changes"]
            .as_array()
            .and_then(|a| if a.len() == 1 { a.first() } else { None })
            .ok_or_else(|| anyhow::anyhow!("undo_unavailable"))?;
        let target = change["target"]
            .as_str()
            .ok_or_else(|| anyhow::anyhow!("undo_unavailable"))?;
        let mut restore = request.clone();
        restore.as_object_mut().unwrap().remove("undoOf");
        if change["to"].get("mode").is_some() {
            anyhow::ensure!(
                live.projection["comfort"]["mode"] == change["to"]["mode"],
                "state_changed"
            );
            restore["action"] = json!("thermostat.set_mode");
            restore["params"] = json!({"mode":change["from"]["mode"]});
        } else if original["tier"] == "medium"
            && change["to"].get("on").is_some()
            && !self.targets.lights.contains_key(target)
        {
            anyhow::ensure!(
                ["mon", "tue", "wed", "thu", "fri", "sat", "sun"].contains(&target),
                "undo_unavailable"
            );
            let entity = format!("alarm_{target}");
            anyhow::ensure!(
                (live.states[&entity]["state"] == "on")
                    == change["to"]["on"].as_bool().unwrap_or(false),
                "state_changed"
            );
            restore["action"] = json!("alarm.set_day");
            restore["params"] = json!({"day":target,"on":change["from"]["on"]});
        } else if change["to"].get("on").is_some() {
            let current = live.projection["lights"]
                .as_array()
                .and_then(|a| a.iter().find(|x| x["key"] == target))
                .ok_or_else(|| anyhow::anyhow!("state_changed"))?;
            anyhow::ensure!(
                current["on"] == change["to"]["on"]
                    && (change["to"]["brightness_pct"].is_null()
                        || current["brightness_pct"] == change["to"]["brightness_pct"]),
                "state_changed"
            );
            restore["action"] = json!("light.set");
            restore["params"] = json!({"target":target,"on":change["from"]["on"]});
            if let Some(b) = change["from"]["brightness_pct"].as_u64().filter(|b| *b > 0) {
                restore["params"]["brightness_pct"] = json!(b);
            }
        } else if change["to"].get("value").is_some() {
            let h = live
                .helpers
                .get(target)
                .ok_or_else(|| anyhow::anyhow!("undo_unavailable"))?;
            anyhow::ensure!(json!(h.value) == change["to"]["value"], "state_changed");
            restore["action"] = json!("comfort.nudge");
            restore["params"] = json!({"period":target,"unit":h.unit,"delta":change["from"]["value"].as_f64().unwrap()-h.value});
        } else if target == "vacuum" {
            anyhow::ensure!(
                live.projection["vacuum"]["state"] == "cleaning",
                "state_changed"
            );
            restore["action"] = json!("vacuum.dock");
            restore["params"] = json!({});
        } else if target == "tomorrow_wake" {
            anyhow::ensure!(
                live.projection["sleep"]["tomorrow"]["override"] == change["to"]["time"],
                "state_changed"
            );
            restore["action"] = json!(if change["from"]["time"].is_null() {
                "schedule.clear_tomorrow_wake"
            } else {
                "schedule.set_tomorrow_wake"
            });
            restore["params"] = if change["from"]["time"].is_null() {
                json!({})
            } else {
                json!({"time":change["from"]["time"]})
            };
        } else {
            anyhow::bail!("undo_unavailable")
        }
        Ok(restore)
    }
    pub async fn undo_low(
        &self,
        request: &Value,
        original: &Value,
        agent: &Agent,
        live: &Live,
        events: &[super::policy::Event],
    ) -> anyhow::Result<Value> {
        anyhow::ensure!(
            original["tier"] == "low"
                && original["undo"]["available"] == true
                && contract::time(&original["undo"]["until"]).is_some_and(|t| t > Utc::now()),
            "undo_unavailable"
        );
        let restore = self.restore_request(request, original, live)?;
        let target = original["changes"][0]["target"]
            .as_str()
            .ok_or_else(|| anyhow::anyhow!("undo_unavailable"))?;
        let decision = super::policy::decide(&restore, live, agent, events, Utc::now());
        anyhow::ensure!(
            decision["status"] == "done" && decision["tier"] == "low",
            "undo_unavailable"
        );
        self.execute_guarded(&restore, agent, live, Some(target), false)
            .await
    }
}
impl Ha {
    /// Person-only activity tap. The caller supplies a durable execution receipt, never arbitrary HA data.
    pub(super) async fn undo_person(
        &self,
        r: &Value,
        original: &Value,
        agent: &Agent,
        events: &[super::policy::Event],
    ) -> anyhow::Result<Value> {
        let live = self.read(agent).await?;
        anyhow::ensure!(
            live.projection["agents"]["enabled"] == true && agent.enabled && live.agent_enabled,
            "agents_off"
        );
        anyhow::ensure!(
            original["undo"]["available"] == true
                && contract::time(&original["undo"]["until"]).is_some_and(|t| t > Utc::now()),
            "undo_unavailable"
        );
        let c = &original["changes"][0];
        let mut out = if c["to"].get("mode").is_some() {
            anyhow::ensure!(
                live.projection["comfort"]["mode"] == c["to"]["mode"]
                    && !["manual_hold", "fresh_air", "fault"].contains(
                        &live.projection["comfort"]["status"]
                            .as_str()
                            .unwrap_or("fault")
                    ),
                "state_changed"
            );
            let entity = self
                .targets
                .climate
                .as_deref()
                .ok_or_else(|| anyhow::anyhow!("not_configured"))?;
            self.call(
                "climate",
                "set_hvac_mode",
                json!({"entity_id":entity,"hvac_mode":c["from"]["mode"]}),
            )
            .await?;
            let after = self.read(agent).await?;
            anyhow::ensure!(
                after.projection["comfort"]["mode"] == c["from"]["mode"],
                "state_changed"
            );
            let logged=self.call("logbook","log",json!({"name":"Flight Day","message":format!("Undid {} thermostat change",agent.id),"entity_id":entity})).await.is_ok();
            self.logbook_ok
                .store(logged, std::sync::atomic::Ordering::Relaxed);
            contract::result(&r["id"], "ok", "medium", Utc::now())
        } else if original["tier"] == "medium"
            && c["to"].get("on").is_some()
            && c["target"] != ""
            && !self
                .targets
                .lights
                .contains_key(c["target"].as_str().unwrap_or(""))
        {
            let day = c["target"].as_str().unwrap_or("");
            anyhow::ensure!(
                ["mon", "tue", "wed", "thu", "fri", "sat", "sun"].contains(&day),
                "undo_unavailable"
            );
            let role = format!("alarm_{day}");
            anyhow::ensure!(
                (live.states[&role]["state"] == "on") == c["to"]["on"].as_bool().unwrap_or(false),
                "state_changed"
            );
            self.call(
                "input_boolean",
                if c["from"]["on"] == true {
                    "turn_on"
                } else {
                    "turn_off"
                },
                json!({"entity_id":role}),
            )
            .await?;
            let logged=self.call("logbook","log",json!({"name":"Flight Day","message":format!("Undid {} alarm change",agent.id),"entity_id":role})).await.is_ok();
            self.logbook_ok
                .store(logged, std::sync::atomic::Ordering::Relaxed);
            contract::result(&r["id"], "ok", "medium", Utc::now())
        } else {
            let mut person = agent.clone();
            person.ask_first = false;
            let restore = self.restore_request(r, original, &live)?;
            let mut live = live.clone();
            let target = c["target"]
                .as_str()
                .ok_or_else(|| anyhow::anyhow!("undo_unavailable"))?;
            live.recent_manual.remove(target);
            let d =
                super::policy::decide_confirmation(&restore, &live, &person, events, Utc::now());
            anyhow::ensure!(
                d["status"] == "done" || d["status"] == "pending_confirm",
                "policy_denied"
            );
            self.execute_guarded(&restore, &person, &live, Some(target), true)
                .await?
        };
        out["status"] = json!("undone");
        out["changes"] = json!([{"target":c["target"],"from":c["to"],"to":c["from"]}]);
        out["undo"] = json!({"available":false,"until":null});
        Ok(out)
    }
}

fn display_target(target: &str) -> String {
    let mut text = target.replace('_', " ");
    if let Some(first) = text.get_mut(0..1) {
        first.make_ascii_uppercase();
    }
    text
}
