//! House-only allowlist. Raw HA attributes and all free text stay local.
use super::{contract, ha::Live, policy};
use chrono::{DateTime, Duration, Utc};
use serde_json::{Value, json};
pub fn build(l: &Live, events: &[policy::Event], now: DateTime<Utc>) -> anyhow::Result<Value> {
    anyhow::ensure!(now - l.fetched_at <= Duration::minutes(2), "stale_state");
    let s = &l.projection;
    let unit = s["comfort"]["unit"].as_str().unwrap_or("F");
    let c = unit == "C";
    let mut days = json!({});
    for day in ["mon", "tue", "wed", "thu", "fri", "sat", "sun"] {
        days[day] = json!({"on":l.states.get(&format!("alarm_{day}")).and_then(|v|v["state"].as_str()).and_then(|s|match s{"on"=>Some(true),"off"=>Some(false),_=>None}),"wake":l.states.get(&format!("wake_{day}")).and_then(|v|v["state"].as_str()).and_then(|s|s.get(..5))});
    }
    let mut actions = json!({});
    let mut house = l.clone();
    house.agent_enabled = true;
    house.received_at = Some(now);
    let identity = policy::Agent {
        id: "projection".into(),
        grant_families: vec![],
        enabled: true,
        ask_first: false,
    };
    let history = events
        .iter()
        .filter(|e| e.action == "vacuum.clean_rooms" || e.action == "comfort.nudge")
        .cloned()
        .collect::<Vec<_>>();
    for a in policy::ACTIONS {
        let params = match a {
            "light.set" => {
                json!({"target":s["lights"][0]["key"].as_str().unwrap_or("unconfigured"),"on":true})
            }
            "light.scene" => json!({"target":"unconfigured"}),
            "vacuum.clean_rooms" => {
                json!({"rooms":[l.rooms.keys().next().map(String::as_str).unwrap_or("unconfigured")]})
            }
            "note.post" => {
                json!({"key":"reminder","text":"Reminder","show":["home"],"until":now+Duration::hours(1)})
            }
            "note.clear" => json!({"key":"reminder"}),
            "schedule.set_tomorrow_wake" => json!({"time":l.weekly_wake}),
            "comfort.nudge" => json!({"period":"night","unit":unit,"delta":if c{0.5}else{1.0}}),
            "thermostat.set_mode" => {
                json!({"mode":if s["comfort"]["mode"]=="cool"{"heat"}else{"cool"}})
            }
            "alarm.set_day" => json!({"day":"mon","on":true}),
            _ => json!({}),
        };
        let mut request = json!({"schema":"flightday.action-request/v1","id":"00000000-0000-4000-8000-000000000001","nonce":"projection_nonce_00000000","issuedAt":now,"expiresAt":now+Duration::minutes(10),"action":a,"params":params});
        if a == "undo" {
            request["undoOf"] = json!("00000000-0000-4000-8000-000000000002");
        }
        let d = policy::decide(&request, &house, &identity, &history, now);
        actions[a] = match d["status"].as_str() {
            Some("done") => json!({"tier":d["tier"],"now":"allowed"}),
            Some("pending_confirm") => json!({"tier":d["tier"],"now":"confirm"}),
            _ => json!({"tier":d["tier"],"now":"refused","code":d["code"]}),
        };
    }
    let lights=s["lights"].as_array().map(|a|a.iter().map(|x|json!({"key":x["key"],"name":x["key"].as_str().unwrap_or("light").replace('_'," "),"on":x["on"],"brightness_pct":if x["on"]==true{x["brightness_pct"].clone()}else{Value::Null},"area":null,"bedroom":x["bedroom"]})).collect::<Vec<_>>()).unwrap_or_default();
    let used = events
        .iter()
        .filter(|e| {
            e.reserved
                && e.action == "vacuum.clean_rooms"
                && e.at.with_timezone(&l.tz).date_naive() == now.with_timezone(&l.tz).date_naive()
        })
        .count();
    let mut left = json!({});
    for p in ["night", "wake", "day"] {
        let used = events
            .iter()
            .filter(|e| {
                e.reserved
                    && e.period == p
                    && e.at.with_timezone(&l.tz).date_naive()
                        == now.with_timezone(&l.tz).date_naive()
            })
            .map(|e| e.delta.abs())
            .sum::<f64>();
        left[p] = json!(((if c { 1.0 } else { 2.0 }) - used).max(0.0));
    }
    let v = json!({"schema":"flightday.house-state/v1","asOf":now.to_rfc3339(),"expiresAt":(now+Duration::minutes(15)).to_rfc3339(),"home":{"timeZone":l.tz.name(),"timeFormat":"12h","units":if c{"metric"}else{"imperial"}},"agents":{"enabled":s["agents"]["enabled"]==true},"quiet":{"active":s["quiet"]["active"]==true,"reason":if s["sleep"]["sleepMode"]==true {json!("sleep_mode")}else if s["quiet"]["active"]==true {json!("night_window")}else{Value::Null},"from":"22:00","until":null},"sleep":{"sleepMode":s["sleep"]["sleepMode"],"launchState":s["sleep"]["launchState"],"tomorrow":{"date":s["sleep"]["tomorrow"]["date"],"weekday":chrono::NaiveDate::parse_from_str(s["sleep"]["tomorrow"]["date"].as_str().unwrap_or(""),"%Y-%m-%d")?.format("%a").to_string().to_lowercase(),"alarmOn":l.alarm_master && s["sleep"]["tomorrow"]["alarmOn"]==true,"wake":s["sleep"]["tomorrow"]["wake"],"override":s["sleep"]["tomorrow"]["override"],"setBy":null}},"alarmDays":days,"comfort":{"status":s["comfort"]["status"],"line":null,"mode":s["comfort"]["mode"],"unit":unit,"targets":s["comfort"]["targets"],"nudge":{"min":if c{19.0}else{66.0},"max":if c{25.5}else{78.0},"step":if c{0.5}else{1.0},"leftToday":left},"holdUntil":null,"indoor":null,"outdoor":null},"lights":lights,"scenes":[],"vacuum":if s["vacuum"]["state"].is_null(){Value::Null}else{json!({"state":s["vacuum"]["state"],"battery":s["vacuum"]["battery"],"error":null,"runsLeftToday":3usize.saturating_sub(used),"rooms":l.rooms.keys().map(|k|json!({"key":k,"name":k.replace('_'," ")})).collect::<Vec<_>>()})},"notes":[],"actions":actions});
    contract::validate("house-state", &v, now, &json!({}))
        .map_err(|_| anyhow::anyhow!("invalid_state"))?;
    Ok(v)
}
