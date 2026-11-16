//! Pure policy over fresh, receiver-owned state. Agent prose never enters decisions.
use super::{contract, ha::Live};
use chrono::{DateTime, Duration, Timelike, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Agent {
    pub id: String,
    pub grant_families: Vec<String>,
    pub enabled: bool,
    pub ask_first: bool,
}
#[derive(Clone, Serialize, Deserialize)]
pub struct Event {
    pub at: DateTime<Utc>,
    pub agent: String,
    pub action: String,
    pub code: String,
    pub period: String,
    pub delta: f64,
    pub reserved: bool,
}
pub fn wake_tier(t: &str, weekly: &str) -> &'static str {
    let m = |s: &str| {
        s.split_once(':')
            .and_then(|(h, m)| Some(h.parse::<i32>().ok()? * 60 + m.parse::<i32>().ok()?))
    };
    match (m(t), m(weekly)) {
        (Some(t), Some(w)) if (240..=660).contains(&t) && (t - w).abs() <= 90 => "low",
        _ => "medium",
    }
}
fn path<'a>(mut v: &'a Value, p: &str) -> Option<&'a Value> {
    for k in p.split('.') {
        v = if let Some(a) = v.as_array() {
            a.iter().find(|x| x["key"] == k)?
        } else {
            v.get(k)?
        };
    }
    Some(v)
}
pub fn decide(
    r: &Value,
    live: &Live,
    agent: &Agent,
    events: &[Event],
    now: DateTime<Utc>,
) -> Value {
    decide_inner(r, live, agent, events, now, false)
}
pub(super) fn decide_confirmation(
    r: &Value,
    live: &Live,
    agent: &Agent,
    events: &[Event],
    now: DateTime<Utc>,
) -> Value {
    decide_inner(r, live, agent, events, now, true)
}
fn decide_inner(
    r: &Value,
    live: &Live,
    agent: &Agent,
    events: &[Event],
    now: DateTime<Utc>,
    confirming: bool,
) -> Value {
    let a = r["action"].as_str().unwrap_or("");
    let p = &r["params"];
    let s = &live.projection;
    let mut tier = if ["thermostat.set_mode", "alarm.set_day", "goodnight.start"].contains(&a) {
        "medium"
    } else {
        "low"
    };
    let decide = || -> Result<(), &'static str> {
        if !contract::valid_schema("action-request", r) {
            return Err(if r.get("domain").is_some() || p.get("domain").is_some() {
                "never_tier"
            } else if !ACTIONS.contains(&a) {
                "unknown_action"
            } else {
                "invalid"
            });
        }
        let mut context = json!({"staging":live.staging,"mode":s["comfort"]["mode"]});
        if let Some(t) = live.received_at {
            context["receivedAt"] = json!(t);
        }
        if a == "comfort.nudge" {
            let period = p["period"].as_str().unwrap();
            let h = live.helpers.get(period).ok_or("ha_unavailable")?;
            if s["comfort"]["unit"] != h.unit {
                return Err("ha_unavailable");
            }
            context["unit"] = s["comfort"]["unit"].clone();
            context["helperUnit"] = json!(h.unit);
            context["current"] = json!(h.value);
            context["helperMin"] = json!(h.min);
            context["helperMax"] = json!(h.max);
            context["step"] = json!(h.step);
            for (key, days) in [("dayChange", 1), ("weekChange", 7)] {
                context[key] = json!(
                    events
                        .iter()
                        .filter(|e| e.period == period
                            && e.reserved
                            && if days == 1 {
                                e.at.with_timezone(&live.tz).date_naive()
                                    == now.with_timezone(&live.tz).date_naive()
                            } else {
                                e.at > now - Duration::days(days)
                            })
                        .map(|e| e.delta.abs())
                        .sum::<f64>()
                );
            }
        }
        contract::validate("action-request", r, now, &context)?;
        if live.fetched_at > now + Duration::seconds(5)
            || now - live.fetched_at > Duration::seconds(120)
        {
            return Err("ha_unavailable");
        }
        if s["agents"]["enabled"] != true {
            return Err("agents_off");
        }
        if live.grant_expires_at.is_some_and(|t| t <= now) {
            return Err("agent_disabled");
        }
        if !agent.enabled || !live.agent_enabled {
            return Err("agent_disabled");
        }
        let mine: Vec<_> = events.iter().filter(|e| e.agent == agent.id).collect();
        let refusals: Vec<_> = mine
            .iter()
            .filter(|e| {
                ["never_tier", "policy_denied", "invalid", "unknown_action"]
                    .contains(&e.code.as_str())
            })
            .collect();
        if refusals.iter().any(|trigger| {
            trigger.at > now - Duration::hours(1)
                && refusals
                    .iter()
                    .filter(|e| e.at <= trigger.at && e.at > trigger.at - Duration::minutes(10))
                    .count()
                    >= 5
        }) {
            return Err("paused");
        }

        if mine
            .iter()
            .filter(|e| e.at > now - Duration::hours(1))
            .count()
            >= 30
            || mine
                .iter()
                .filter(|e| {
                    e.at.with_timezone(&live.tz).date_naive()
                        == now.with_timezone(&live.tz).date_naive()
                })
                .count()
                >= 100
        {
            return Err("rate_limited");
        }
        let (cap, hour) = match a {
            "light.set" | "light.scene" => (20, true),
            "vacuum.clean_rooms" => (3, false),
            "comfort.nudge" => (6, false),
            "schedule.set_tomorrow_wake" | "schedule.clear_tomorrow_wake" => (5, false),
            "note.post" => (10, false),
            "thermostat.set_mode" | "alarm.set_day" => (4, false),
            "goodnight.start" => (1, false),
            _ => (100, false),
        };
        if events
            .iter()
            .filter(|e| {
                e.reserved
                    && (a == "vacuum.clean_rooms" || e.agent == agent.id)
                    && (e.action == a
                        || (a.starts_with("light.") && e.action.starts_with("light."))
                        || (a.starts_with("schedule.") && e.action.starts_with("schedule.")))
                    && if hour {
                        e.at > now - Duration::hours(1)
                    } else {
                        e.at.with_timezone(&live.tz).date_naive()
                            == now.with_timezone(&live.tz).date_naive()
                    }
            })
            .count()
            >= cap
        {
            return Err("quota_exceeded");
        }
        if let Some(expected) = r["expect"]["values"].as_object() {
            for (k, v) in expected {
                if path(s, k).ok_or("invalid")? != v {
                    return Err("state_changed");
                }
            }
        }
        // Without projection history, a stateAsOf is acceptable only when no targeted state changed since it.
        if let Some(t) = contract::time(&r["expect"]["stateAsOf"]) {
            if t > now || now - t > Duration::minutes(15) {
                return Err("stale_state");
            }
            if live.changed_at > t {
                return Err("state_changed");
            }
        }
        match a {
            "light.set" | "light.scene" => {
                let list = if a == "light.set" { "lights" } else { "scenes" };
                let target = p["target"].as_str().unwrap();
                let item = s[list]
                    .as_array()
                    .and_then(|a| a.iter().find(|x| x["key"] == target))
                    .ok_or("unknown_target")?;
                if live.recent_manual.contains(target) {
                    return Err("recent_manual");
                }
                if s["quiet"]["active"] == true && item["bedroom"] == true {
                    return Err("pending");
                }
            }
            "thermostat.set_mode" => {
                if !["heat", "cool", "off"].contains(&s["comfort"]["mode"].as_str().unwrap_or("")) {
                    return Err("ha_unavailable");
                }
                match s["comfort"]["status"].as_str() {
                    Some("manual_hold") => return Err("manual_hold"),
                    Some("fresh_air") => return Err("fresh_air_open"),
                    Some("fault") | None => return Err("ha_unavailable"),
                    _ => {}
                }
                if !live
                    .hvac_modes
                    .contains(&p["mode"].as_str().unwrap().to_owned())
                {
                    return Err("invalid");
                }
            }
            "comfort.nudge"
                if events.iter().any(|e| {
                    e.reserved
                        && e.period == p["period"].as_str().unwrap()
                        && e.at > now - Duration::minutes(15)
                }) =>
            {
                return Err("quota_exceeded");
            }
            "vacuum.clean_rooms" => {
                if s["sleep"]["sleepMode"] == true {
                    return Err("quiet_hours");
                }
                if !["idle", "docked"].contains(&s["vacuum"]["state"].as_str().unwrap_or(""))
                    || s["vacuum"]["battery"].as_u64().unwrap_or(0) < 30
                    || !s["vacuum"]["error"].is_null()
                {
                    return Err("policy_denied");
                }
                for k in p["rooms"].as_array().unwrap() {
                    if !live.rooms.contains_key(k.as_str().unwrap()) {
                        return Err("unknown_target");
                    }
                }
                if s["quiet"]["active"] == true {
                    return Err("pending");
                }
            }
            "vacuum.dock"
                if !["cleaning", "paused", "returning"]
                    .contains(&s["vacuum"]["state"].as_str().unwrap_or("")) =>
            {
                return Err("policy_denied");
            }
            "vacuum.pause" if s["vacuum"]["state"] != "cleaning" => {
                return Err("policy_denied");
            }
            "schedule.set_tomorrow_wake" | "schedule.clear_tomorrow_wake" => {
                if s["sleep"]["launchState"] != "idle" {
                    return Err("launch_active");
                }
                if !live.alarm_master || s["sleep"]["tomorrow"]["alarmOn"] != true {
                    return Err("policy_denied");
                }
                let tomorrow = now
                    .with_timezone(&live.tz)
                    .date_naive()
                    .succ_opt()
                    .ok_or("invalid")?;
                let wake = chrono::NaiveTime::parse_from_str(
                    s["sleep"]["tomorrow"]["wake"]
                        .as_str()
                        .ok_or("ha_unavailable")?,
                    "%H:%M",
                )
                .map_err(|_| "ha_unavailable")?;
                let at = tomorrow
                    .and_time(wake)
                    .and_local_timezone(live.tz)
                    .single()
                    .ok_or("ha_unavailable")?;
                if (at.with_timezone(&Utc) - now).num_minutes() < 60 {
                    return Err("launch_active");
                }
                if a == "schedule.clear_tomorrow_wake"
                    && s["sleep"]["tomorrow"]["override"].is_null()
                {
                    return Err("policy_denied");
                }
                if s["sleep"]["sleepMode"] == true
                    || a == "schedule.set_tomorrow_wake"
                        && wake_tier(p["time"].as_str().unwrap(), &live.weekly_wake) == "medium"
                {
                    return Err("pending");
                }
            }
            "goodnight.start" => {
                if s["sleep"]["launchState"] != "idle" {
                    return Err("launch_active");
                }
                if now.with_timezone(&live.tz).hour() < 19 {
                    return Err("too_early");
                }
            }
            "alarm.set_day"
                if p["day"]
                    == now
                        .with_timezone(&live.tz)
                        .format("%a")
                        .to_string()
                        .to_lowercase()
                    && s["sleep"]["launchState"] != "idle" =>
            {
                return Err("launch_active");
            }
            "undo" => return Err("undo_unavailable"), // Resolved against the durable execution receipt by the executor.
            "note.post" => {
                let text = p["text"].as_str().unwrap_or("").to_lowercase();
                if p["key"].as_str().unwrap_or("").starts_with("reconsent_")
                    || ["access ends", "access ended", "pair again"]
                        .iter()
                        .any(|s| text.contains(s))
                {
                    return Err("invalid");
                }
            }
            "note.clear" => {}
            _ => {}
        }
        Ok(())
    };
    let code = match decide() {
        Ok(()) => "ok",
        Err(c) => c,
    };
    let pending = code == "pending" || code == "ok" && (tier == "medium" || agent.ask_first);
    if pending {
        tier = "medium";
        if !confirming
            && contract::time(&r["expiresAt"]).is_none_or(|t| (t - now).num_seconds() < 60)
        {
            let mut result = contract::result(&r["id"], "expired", tier, now);
            result["message"] =
                json!("Too little time left to ask. Send it again with a longer expiry.");
            return result;
        }
        let mut out = contract::result(&r["id"], "ok", tier, now);
        out["status"] = json!("pending_confirm");
        out["confirm"] = json!({"expiresAt":r["expiresAt"],"surfaces":["panel","apps"]});
        out["message"] = json!("That needs a confirm on a screen or in the Flight Day app.");
        return out;
    }
    if ["off_sacred", "never_tier", "unknown_action"].contains(&code) {
        tier = "never";
    }
    contract::result(&r["id"], code, tier, now)
}
pub const ACTIONS: [&str; 15] = [
    "light.set",
    "light.scene",
    "vacuum.clean_rooms",
    "vacuum.dock",
    "vacuum.pause",
    "note.post",
    "note.clear",
    "schedule.set_tomorrow_wake",
    "schedule.clear_tomorrow_wake",
    "comfort.nudge",
    "house.ping",
    "thermostat.set_mode",
    "alarm.set_day",
    "goodnight.start",
    "undo",
];
