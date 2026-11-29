//! Cached pre-launch geometry and collector-authenticated, revalidated viewing prose.
use crate::{home::Home, hub::App};
use axum::{
    Json,
    body::Bytes,
    extract::{Path, State},
    http::{HeaderMap, StatusCode},
};
use chrono::{DateTime, Datelike, Duration, TimeZone, Timelike, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Clone, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    pub max_km: f64,
    pub step_out_lead_min: i64,
}
impl Default for Config {
    fn default() -> Self {
        Self {
            max_km: 320.0,
            step_out_lead_min: 5,
        }
    }
}
impl Config {
    pub fn validate(&self) -> anyhow::Result<()> {
        anyhow::ensure!(
            self.max_km.is_finite()
                && (2.0..=2000.0).contains(&self.max_km)
                && (0..=15).contains(&self.step_out_lead_min),
            "invalid viewing configuration"
        );
        Ok(())
    }
}
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Sky {
    pub hour_local: String,
    pub cloud_pct: f64,
    pub rain_pct: f64,
    pub source: String,
    pub as_of: DateTime<Utc>,
}
/// Wire body: the five output-schema fields plus the script's sky block.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Submission {
    pub launch_id: String,
    pub net: DateTime<Utc>,
    pub headline: String,
    pub tip: String,
    pub confidence: String,
    pub sky: Sky,
}
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Stored {
    pub submission: Submission,
    pub accepted_at: DateTime<Utc>,
}
impl std::ops::Deref for Stored {
    type Target = Submission;
    fn deref(&self) -> &Submission {
        &self.submission
    }
}
pub fn load(dir: &std::path::Path) -> anyhow::Result<Vec<Stored>> {
    match std::fs::read(dir.join("viewing_plans.json")) {
        Ok(b) => {
            let mut plans: Vec<Stored> = serde_json::from_slice(&b)?;
            prune(&mut plans, Utc::now());
            Ok(plans)
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(vec![]),
        Err(e) => Err(e.into()),
    }
}
fn prune(plans: &mut Vec<Stored>, now: DateTime<Utc>) {
    plans.retain(|p| now <= p.net + Duration::hours(1));
    plans.sort_by_key(|p| p.net);
    plans.truncate(4);
}
fn date(v: &Value) -> Option<DateTime<Utc>> {
    v.as_str()?.parse().ok()
}
fn number(v: &Value) -> Option<f64> {
    v.as_f64()
        .or_else(|| v.as_str()?.parse().ok())
        .filter(|x| x.is_finite())
}
const COMPASS: [&str; 16] = [
    "N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW",
    "NNW",
];
fn compass(b: f64) -> &'static str {
    COMPASS[(b / 22.5).round() as usize % 16]
}
fn home_zone(h: &Home) -> Option<chrono_tz::Tz> {
    h.time_zone.as_deref()?.parse().ok()
}
// Deliberately matches web/data.js sunTimes, including its approximate DST rule.
// Home::sun_times searches *next* crossings using NOAA and cannot reproduce this
// launch-date heuristic. Keep this compatibility rule here, not in the NOAA API.
fn lighting(h: &Home, net: DateTime<Utc>) -> &'static str {
    let tz = home_zone(h).expect("viewing requires a home time zone");
    let local = net.with_timezone(&tz);
    let midnight = tz
        .with_ymd_and_hms(local.year(), local.month(), local.day(), 0, 0, 0)
        .earliest()
        .unwrap();
    let jan = tz
        .with_ymd_and_hms(local.year() - 1, 12, 31, 0, 0, 0)
        .earliest()
        .unwrap();
    let day = (local.timestamp() - jan.timestamp()).div_euclid(86400) as f64;
    let decl = (-23.44 * ((360.0 / 365.0) * (day + 10.0)).to_radians().cos()).to_radians();
    let lat = h.lat.to_radians();
    let cos_h =
        ((-0.833_f64).to_radians().sin() - lat.sin() * decl.sin()) / (lat.cos() * decl.cos());
    let half = cos_h.clamp(-1.0, 1.0).acos().to_degrees() / 15.0;
    let noon =
        12.0 + if (3..=10).contains(&local.month()) {
            1.0
        } else {
            0.0
        } - 0.1;
    let mins = (net.timestamp_millis() - midnight.timestamp_millis()) as f64 / 60000.0;
    let after = mins - (noon + half) * 60.0;
    let before = (noon - half) * 60.0 - mins;
    if (15.0..=95.0).contains(&after) || (15.0..=95.0).contains(&before) {
        "twilight"
    } else if after > 15.0 || before > 15.0 {
        "night"
    } else {
        "day"
    }
}
pub fn view(
    row: &Value,
    stale: bool,
    home: Option<&Home>,
    cfg: &Config,
    plans: &[Stored],
    now: DateTime<Utc>,
) -> Value {
    let net = date(&row["net"]);
    let home = home.filter(|h| h.valid() && home_zone(h).is_some());
    let available = !stale && home.is_some();
    let mut out = json!({"available":available,"id":row["id"],"viewable":false,"net":null,"net_precision":null,"window_start":null,"window_end":null,"status":null,"km":null,"bearing_deg":null,"compass":null,"clear_sec":null,"clear_elevation_deg":null,"lighting":null,"boom":null,"travel":null,"travel_basis":null,"step_out_at":null,"visible_from":null,"source_stale":stale,"reason":null,"plan":null,"plan_valid":false,"plan_reason":null,"sky":null});
    if available {
        for key in ["net", "window_start", "window_end"] {
            out[key] = row[key].clone();
        }
        out["net_precision"] = row["net_precision"]["abbrev"].clone();
        out["status"] = row["status"]["name"].clone();
    }
    let pad = number(&row["pad"]["latitude"])
        .zip(number(&row["pad"]["longitude"]))
        .filter(|(a, b)| (-90.0..=90.0).contains(a) && (-180.0..=180.0).contains(b));
    let reason = if stale {
        Some("launch source stale")
    } else if home.is_none() {
        Some("no home location")
    } else if pad.is_none() {
        Some("too far to see")
    } else {
        None
    };
    out["reason"] = json!(reason);
    if reason.is_none() {
        let h = home.unwrap();
        let (p, l) = pad.unwrap();
        let (lat, lon, p, l) = (
            h.lat.to_radians(),
            h.lon.to_radians(),
            p.to_radians(),
            l.to_radians(),
        );
        let km = (lat.sin() * p.sin() + lat.cos() * p.cos() * (lon - l).cos())
            .clamp(-1.0, 1.0)
            .acos()
            * 6371.0;
        if km < 2.0 || km > cfg.max_km {
            out["reason"] = json!("too far to see");
        } else if [
            "Hold",
            "Failure",
            "Payload Deployed",
            "TBD",
            "Success",
            "Partial Failure",
            "In Flight",
        ]
        .contains(&row["status"]["abbrev"].as_str().unwrap_or(""))
        {
            out["reason"] = json!("on hold");
        } else if !["SEC", "MIN"].contains(&row["net_precision"]["abbrev"].as_str().unwrap_or("")) {
            out["reason"] = json!("time not firm");
        } else if let Some(net) = net {
            let bearing = ((l - lon).sin() * p.cos())
                .atan2(lat.cos() * p.sin() - lat.sin() * p.cos() * (l - lon).cos())
                .to_degrees()
                .rem_euclid(360.0);
            let clear =
                (((2.0 * (km * 5_f64.to_radians().tan() + km * km / (2.0 * 6371.0)) * 1000.0
                    / 5.0)
                    .sqrt()
                    / 5.0)
                    .round()
                    * 5.0) as i64;
            // mapLaunch keeps the first nonempty abbrev-or-name, not landing type.
            let landing = row["rocket"]["launcher_stage"]
                .as_array()
                .and_then(|stages| {
                    stages.iter().find_map(|stage| {
                        let loc = &stage["landing"]["landing_location"];
                        ["abbrev", "name"]
                            .iter()
                            .find_map(|k| loc[k].as_str().filter(|s| !s.is_empty()))
                    })
                })
                .unwrap_or("")
                .to_lowercase();
            let boom = landing.contains("lz")
                || landing.contains("landing zone")
                || landing.contains("rtls");
            out["available"] = json!(true);
            out["viewable"] = json!(true);
            for key in ["net", "window_start", "window_end"] {
                out[key] = row[key].clone();
            }
            out["km"] = json!(km.round() as i64);
            out["bearing_deg"] = json!((bearing.round() as i64).rem_euclid(360));
            out["compass"] = json!(compass(bearing));
            out["clear_sec"] = json!(clear);
            out["clear_elevation_deg"] = json!(5);
            out["lighting"] = json!(lighting(h, net));
            out["boom"] = json!(boom);
            match crate::trajectory::azimuth(row) {
                Ok((az, basis)) => {
                    out["travel"] = json!(compass(az));
                    out["travel_basis"] = json!(basis);
                }
                Err(e) => out["travel_basis"] = json!(e),
            }
            out["step_out_at"] = json!(net - Duration::minutes(cfg.step_out_lead_min));
            out["visible_from"] = json!(net + Duration::seconds(clear));
        } else {
            out["reason"] = json!("time not firm");
        }
    }
    let plan = plans.iter().find(|p| {
        Some(p.launch_id.as_str()) == row["id"].as_str() && now <= p.net + Duration::hours(1)
    });
    let why = if stale {
        Some("launch source stale")
    } else if out["viewable"] != true {
        Some("not viewable")
    } else if net.is_some_and(|t| t > now + Duration::hours(36)) {
        Some("forecast not out yet")
    } else if plan.is_some_and(|p| Some(p.net) != net) {
        Some("launch time changed")
    } else if plan.is_none() {
        Some("not planned yet")
    } else {
        None
    };
    out["plan_reason"] = json!(why);
    if let Some(p) = plan
        && why.is_none()
    {
        out["plan"] = json!({"launch_id":p.launch_id,"net":p.net,"headline":p.headline,"tip":p.tip,"confidence":p.confidence,"accepted_at":p.accepted_at});
        out["plan_valid"] = json!(true);
        out["sky"] = json!(p.sky);
    }
    out
}
#[utoipa::path(get,path="/v1/launches/{id}/viewing",params(("id"=String,Path,description="LL launch ID")),responses((status=200,body=Value),(status=404,description="Unknown launch")))]
pub async fn endpoint(State(a): State<App>, Path(id): Path<String>) -> (StatusCode, Json<Value>) {
    let cache = a.cache.read().await;
    let home = a.home.read().await;
    let mut plans = a.viewing_plans.lock().await;
    let mut retained = plans.clone();
    prune(&mut retained, Utc::now());
    if retained.len() != plans.len()
        && crate::hub::atomic(
            &a.config.data_dir.join("viewing_plans.json"),
            &serde_json::to_vec(&retained).unwrap(),
        )
        .await
        .is_ok()
    {
        *plans = retained;
    }
    for key in ["launches", "previous"] {
        if let Some(c) = cache.get(key)
            && let Some(row) = c.data["results"]
                .as_array()
                .and_then(|r| r.iter().find(|r| r["id"] == id))
        {
            return (
                StatusCode::OK,
                Json(view(
                    row,
                    c.view()["stale"] == true,
                    home.as_ref(),
                    &a.config.viewing,
                    &plans,
                    Utc::now(),
                )),
            );
        }
    }
    (
        StatusCode::NOT_FOUND,
        Json(json!({"error":"unknown launch"})),
    )
}
fn clean(s: &str, max: usize) -> bool {
    !s.is_empty()
        && s.chars().count() <= max
        && s.chars().all(|c| !c.is_control())
        && !s.contains(['<', '>', '*', '`', '[', ']', '\\'])
        && !s.to_lowercase().contains("http")
        && !s.to_lowercase().contains("www.")
        && !s.contains("://")
        && !s.contains(['#', '_', '|', '~'])
}
fn validate(
    p: &Submission,
    v: &Value,
    row: &Value,
    h: &Home,
    now: DateTime<Utc>,
) -> Result<(), &'static str> {
    if v["viewable"] != true
        || v["source_stale"] == true
        || date(&row["net"]) != Some(p.net)
        || p.net <= now
        || p.net > now + Duration::hours(36)
    {
        return Err("launch unavailable or NET changed");
    }
    if !clean(&p.headline, 90)
        || !clean(&p.tip, 140)
        || !["low", "medium", "high"].contains(&p.confidence.as_str())
        || !clean(&p.sky.hour_local, 24)
        || p.sky.source != "Open-Meteo"
        || ![p.sky.cloud_pct, p.sky.rain_pct]
            .iter()
            .all(|x| x.is_finite() && (0.0..=100.0).contains(x))
        || p.sky.as_of > now + Duration::minutes(5)
        || p.sky.as_of < now - Duration::hours(36)
    {
        return Err("invalid schema or unsafe text");
    }
    let text = format!("{} {}", p.headline, p.tip);
    let directions=regex::Regex::new(r"\b(?i:(?:east|west)[- ]?(?:north|south)[- ]?(?:east|west)|(?:north|south)(?:[- ]?(?:north|south))?[- ]?(?:east|west)|north|south|east|west|NNE|ENE|ESE|SSE|SSW|WSW|WNW|NNW|NE|SE|SW|NW)\b|\b[NESW]\b").unwrap();
    for m in directions.find_iter(&text) {
        let raw = m
            .as_str()
            .to_uppercase()
            .replace("NORTH", "N")
            .replace("SOUTH", "S")
            .replace("EAST", "E")
            .replace("WEST", "W")
            .replace(['-', ' '], "");
        if v["compass"] != raw && v["travel"] != raw {
            return Err("compass not in input");
        }
    }
    let claims = |pattern| regex::Regex::new(pattern).unwrap().is_match(&text);
    if (claims(r"(?i)\b(twilight|jellyfish)\b") && v["lighting"] != "twilight")
        || (claims(r"(?i)\b(dark|night)\b") && v["lighting"] != "night")
        || (claims(r"(?i)\bsonic boom\b") && v["boom"] != true)
    {
        return Err("lighting or boom not in input");
    }
    let units = regex::Regex::new(r"(?i)(-?\d+(?:\.\d+)?)\s*(km|s|secs?|seconds?)\b").unwrap();
    for c in units.captures_iter(&text) {
        let expected = if c[2].eq_ignore_ascii_case("km") {
            &v["km"]
        } else {
            &v["clear_sec"]
        };
        if (c[1].parse::<f64>().unwrap() - expected.as_f64().unwrap()).abs() > 1.0 {
            return Err("number not in input");
        }
    }
    let tz = home_zone(h).ok_or("no home location")?;
    if p.sky.hour_local != p.net.with_timezone(&tz).format("%-I %p").to_string() {
        return Err("sky hour not in input");
    }
    let allowed = [
        date(&v["step_out_at"]),
        date(&v["visible_from"]),
        Some(p.net),
        date(&row["window_end"]),
    ];
    let start = date(&row["window_start"]).ok_or("window unavailable")? - Duration::minutes(15);
    let end = date(&row["window_end"]).ok_or("window unavailable")? + Duration::minutes(5);
    let clocks =
        regex::Regex::new(r"(?i)\b(\d{1,2})(?::(\d{2}))?\s*(AM|PM)\b|\b(\d{1,2}):(\d{2})\b")
            .unwrap();
    let mut headline_step = false;
    for c in clocks.captures_iter(&text) {
        let (hour, min) = if let Some(ap) = c.get(3) {
            let hr = c[1].parse::<u32>().unwrap();
            if !(1..=12).contains(&hr) {
                return Err("time not in input");
            }
            (
                hr % 12
                    + if ap.as_str().eq_ignore_ascii_case("PM") {
                        12
                    } else {
                        0
                    },
                c.get(2).map_or(0, |m| m.as_str().parse().unwrap()),
            )
        } else {
            (c[4].parse().unwrap(), c[5].parse().unwrap())
        };
        if hour > 23 || min > 59 {
            return Err("time not in input");
        }
        let matches = |t: DateTime<Utc>| {
            let l = t.with_timezone(&tz);
            let delta =
                (hour as i64 * 60 + min as i64) - (l.hour() as i64 * 60 + l.minute() as i64);
            let candidate = t
                - Duration::seconds(t.second() as i64)
                - Duration::nanoseconds(t.nanosecond() as i64)
                + Duration::minutes(delta);
            (candidate - t).num_milliseconds().abs() <= 60_000 && t >= start && t <= end
        };
        if !allowed.iter().flatten().copied().any(matches) {
            return Err("time not in input");
        }
        if c.get(0).unwrap().end() <= p.headline.len()
            && date(&v["step_out_at"]).is_some_and(matches)
        {
            headline_step = true;
        }
    }
    if !headline_step
        || !directions
            .find_iter(&p.headline)
            .any(|m| m.as_str() == v["compass"].as_str().unwrap_or(""))
    {
        return Err("headline must contain step-out clock and compass");
    }
    Ok(())
}
#[utoipa::path(post,path="/v1/launches/viewing-plan",responses((status=200,body=Value),(status=401,description="Collector bearer required"),(status=422,description="Invalid plan")))]
pub async fn receive(
    State(a): State<App>,
    headers: HeaderMap,
    body: Bytes,
) -> (StatusCode, Json<Value>) {
    let err = |code, msg| (code, Json(json!({"error":msg})));
    if a.collector_host(&headers).is_none() {
        return err(StatusCode::UNAUTHORIZED, "unauthorized");
    }
    if body.len() > 64 * 1024 {
        return err(StatusCode::PAYLOAD_TOO_LARGE, "body too large");
    }
    let p: Submission = match serde_json::from_slice(&body) {
        Ok(p) => p,
        Err(_) => return err(StatusCode::UNPROCESSABLE_ENTITY, "invalid plan schema"),
    };
    // Keep the cache/home read locks through persistence: a refresh cannot race validation.
    let cache = a.cache.read().await;
    let home = a.home.read().await;
    let mut plans = a.viewing_plans.lock().await;
    let now = Utc::now();
    let Some(c) = cache.get("launches") else {
        return err(StatusCode::UNPROCESSABLE_ENTITY, "unknown launch");
    };
    let Some(row) = c.data["results"]
        .as_array()
        .and_then(|r| r.iter().find(|r| r["id"] == p.launch_id))
    else {
        return err(StatusCode::UNPROCESSABLE_ENTITY, "unknown launch");
    };
    let Some(h) = home.as_ref() else {
        return err(StatusCode::UNPROCESSABLE_ENTITY, "no home location");
    };
    let v = view(
        row,
        c.view()["stale"] == true,
        Some(h),
        &a.config.viewing,
        &plans,
        now,
    );
    if let Err(e) = validate(&p, &v, row, h, now) {
        return err(StatusCode::UNPROCESSABLE_ENTITY, e);
    }
    let mut next = plans.clone();
    next.retain(|old| old.launch_id != p.launch_id);
    next.push(Stored {
        submission: p.clone(),
        accepted_at: now,
    });
    prune(&mut next, now);
    if !next.iter().any(|x| x.launch_id == p.launch_id) {
        return err(StatusCode::UNPROCESSABLE_ENTITY, "plan capacity reached");
    }
    if crate::hub::atomic(
        &a.config.data_dir.join("viewing_plans.json"),
        &serde_json::to_vec(&next).unwrap(),
    )
    .await
    .is_err()
    {
        return err(StatusCode::INSUFFICIENT_STORAGE, "storage failure");
    }
    *plans = next;
    let _ =
        a.tx.send(json!({"topic":"viewing_plan","data":{"id":p.launch_id}}));
    (StatusCode::OK, Json(json!({"accepted":true})))
}

#[cfg(test)]
mod tests {
    use super::*;
    fn fixtures() -> Value {
        serde_json::from_str(include_str!("../tests/fixtures/viewing-parity.json")).unwrap()
    }
    fn setup() -> (Value, Home, DateTime<Utc>) {
        let f = fixtures();
        (
            f["fixtures"][0]["row"].clone(),
            serde_json::from_value(f["home"].clone()).unwrap(),
            "2026-11-15T12:00:00Z".parse().unwrap(),
        )
    }
    fn result(
        row: &Value,
        h: Option<&Home>,
        stale: bool,
        plans: &[Submission],
        now: DateTime<Utc>,
    ) -> Value {
        view(
            row,
            stale,
            h,
            &Config::default(),
            &plans
                .iter()
                .cloned()
                .map(|submission| Stored {
                    submission,
                    accepted_at: now,
                })
                .collect::<Vec<_>>(),
            now,
        )
    }
    fn plan(v: &Value, now: DateTime<Utc>, h: &Home) -> Submission {
        let t = date(&v["step_out_at"]).unwrap().with_timezone(
            &h.time_zone
                .as_ref()
                .unwrap()
                .parse::<chrono_tz::Tz>()
                .unwrap(),
        );
        Submission {
            launch_id: v["id"].as_str().unwrap().into(),
            net: date(&v["net"]).unwrap(),
            headline: format!(
                "Step out at {} and look {}.",
                t.format("%-I:%M %p"),
                v["compass"].as_str().unwrap()
            ),
            tip: "Look for the bright exhaust trail.".into(),
            confidence: "medium".into(),
            sky: Sky {
                hour_local: date(&v["net"])
                    .unwrap()
                    .with_timezone(&home_zone(h).unwrap())
                    .format("%-I %p")
                    .to_string(),
                cloud_pct: 40.0,
                rain_pct: 10.0,
                source: "Open-Meteo".into(),
                as_of: now,
            },
        }
    }
    #[test]
    fn launches_match_production_js() {
        let f = fixtures();
        let h: Home = serde_json::from_value(f["home"].clone()).unwrap();
        let now = "2026-11-15T12:00:00Z".parse().unwrap();
        for x in f["fixtures"].as_array().unwrap() {
            let v = result(&x["row"], Some(&h), false, &[], now);
            println!("FIXTURE_RESPONSE {}", v);
            let e = &x["expected"];
            for (a, b) in [
                ("km", "km"),
                ("bearing_deg", "bearing"),
                ("compass", "compass"),
                ("clear_sec", "clearSec"),
                ("boom", "boom"),
            ] {
                assert_eq!(v[a], e[b], "{} {a}", x["row"]["id"]);
            }
            assert_eq!(
                v["lighting"],
                if e["twilight"] == true {
                    json!("twilight")
                } else if e["night"] == true {
                    json!("night")
                } else {
                    json!("day")
                }
            );
        }
    }
    #[test]
    fn vulcan_has_no_invented_travel() {
        let (r, h, n) = setup();
        let v = result(&r, Some(&h), false, &[], n);
        assert_eq!(v["travel"], Value::Null);
        assert_eq!(v["travel_basis"], "target inclination unavailable");
        assert_eq!(v["step_out_at"], "2026-11-15T17:06:30Z");
        assert_eq!(v["lighting"], "day");
    }
    #[test]
    fn full_failure_shapes() {
        let (r, h, n) = setup();
        let mut cases = vec![
            (r.clone(), Some(&h), true, "launch source stale"),
            (r.clone(), None, false, "no home location"),
        ];
        let mut far = r.clone();
        far["pad"] = json!({"latitude":34.632,"longitude":-120.61});
        cases.push((far, Some(&h), false, "too far to see"));
        for precision in ["HR", "DAY"] {
            let mut row = r.clone();
            row["net_precision"]["abbrev"] = json!(precision);
            cases.push((row, Some(&h), false, "time not firm"));
        }
        for status in [
            "Hold",
            "Failure",
            "Payload Deployed",
            "TBD",
            "Success",
            "Partial Failure",
            "In Flight",
        ] {
            let mut row = r.clone();
            row["status"]["abbrev"] = json!(status);
            cases.push((row, Some(&h), false, "on hold"));
        }
        let count = result(&r, Some(&h), false, &[], n)
            .as_object()
            .unwrap()
            .len();
        for (row, home, stale, reason) in cases {
            let v = result(&row, home, stale, &[], n);
            assert_eq!(v.as_object().unwrap().len(), count);
            assert_eq!(count, 25);
            assert_eq!(v["available"], !stale && home.is_some());
            assert_eq!(v["reason"], reason);
            if stale || home.is_none() {
                for (key, value) in v.as_object().unwrap() {
                    if ![
                        "id",
                        "available",
                        "viewable",
                        "source_stale",
                        "reason",
                        "plan_valid",
                        "plan_reason",
                    ]
                    .contains(&key.as_str())
                    {
                        assert!(value.is_null(), "{key}");
                    }
                }
            } else {
                for key in [
                    "net",
                    "net_precision",
                    "window_start",
                    "window_end",
                    "status",
                ] {
                    assert!(!v[key].is_null(), "{key}");
                }
            }
            for key in [
                "km",
                "bearing_deg",
                "clear_sec",
                "step_out_at",
                "visible_from",
                "sky",
            ] {
                assert!(v[key].is_null(), "{key}");
            }
        }
    }
    #[test]
    fn every_plan_reason_and_sky_nulling() {
        let (mut r, h, n) = setup();
        let v = result(&r, Some(&h), false, &[], n);
        assert_eq!(v["plan_reason"], "not planned yet");
        let p = plan(&v, n, &h);
        let plans = [p];
        let good = result(&r, Some(&h), false, &plans, n);
        assert_eq!(good["plan_reason"], Value::Null);
        assert_eq!(good["plan_valid"], true);
        assert_eq!(good["sky"]["source"], "Open-Meteo");
        let stale = result(&r, Some(&h), true, &plans, n);
        assert_eq!(stale["plan_reason"], "launch source stale");
        assert!(stale["sky"].is_null());
        let far = result(&r, Some(&h), false, &[], n - Duration::hours(40));
        assert_eq!(far["plan_reason"], "forecast not out yet");
        let nohome = result(&r, None, false, &plans, n);
        assert_eq!(nohome["plan_reason"], "not viewable");
        assert!(nohome["sky"].is_null());
        r["net"] = json!(plans[0].net + Duration::minutes(20));
        let slipped = result(&r, Some(&h), false, &plans, n);
        assert_eq!(slipped["plan_reason"], "launch time changed");
        assert!(slipped["sky"].is_null());
    }
    #[test]
    fn receiver_fact_validation() {
        let (r, h, n) = setup();
        let v = result(&r, Some(&h), false, &[], n);
        let good = plan(&v, n, &h);
        validate(&good, &v, &r, &h, n).unwrap();
        let mut with_units = good.clone();
        with_units.tip = format!(
            "Look about {} s after liftoff, {} km away.",
            v["clear_sec"], v["km"]
        );
        validate(&with_units, &v, &r, &h, n).unwrap();
        let mut spelled = good.clone();
        spelled.tip = "Look east-north-east.".into();
        validate(&spelled, &v, &r, &h, n).unwrap();
        let mut negative = good.clone();
        negative.tip = format!("About -{} km away.", v["km"]);
        assert!(validate(&negative, &v, &r, &h, n).is_err());
        for tip in [
            "Step out at 6:41 PM",
            "Look NE",
            "A jellyfish plume",
            "In the dark night",
            "A sonic boom",
            "Visible in 900 s",
            "About 600 km away",
            "Visit https://example.com",
            "**bold**",
            "Look north-east",
        ] {
            let mut p = good.clone();
            p.tip = tip.into();
            assert!(validate(&p, &v, &r, &h, n).is_err(), "{tip}");
        }
        let mut p = good.clone();
        p.net += Duration::minutes(20);
        assert!(validate(&p, &v, &r, &h, n).is_err());
        let mut body = json!(good);
        body["unknown"] = json!(true);
        assert!(serde_json::from_value::<Submission>(body).is_err());
        let mut body = json!(good);
        body["sky"]["unknown"] = json!(true);
        assert!(serde_json::from_value::<Submission>(body).is_err());
    }
    #[test]
    fn finished_cached_launch_hides_stored_plan() {
        let (mut r, h, n) = setup();
        let initial = result(&r, Some(&h), false, &[], n);
        let p = plan(&initial, n, &h);
        for status in ["Failure", "Payload Deployed"] {
            r["status"] = json!({"abbrev":status,"name":"Launch Failure"});
            let v = result(&r, Some(&h), false, std::slice::from_ref(&p), n);
            assert_eq!(v["viewable"], false);
            assert_eq!(v["reason"], "on hold");
            assert_eq!(v["plan_reason"], "not viewable");
            for key in ["plan", "sky", "km", "bearing_deg", "clear_sec"] {
                assert!(v[key].is_null());
            }
            assert!(validate(&p, &v, &r, &h, n).is_err());
        }
    }
    #[test]
    fn home_zone_required_and_local_lighting() {
        let (mut r, mut h, n) = setup();
        r["net"] = json!("2026-11-15T23:10:00Z");
        assert_eq!(result(&r, Some(&h), false, &[], n)["lighting"], "twilight");
        for zone in [None, Some("invalid/zone".into())] {
            h.time_zone = zone;
            let v = result(&r, Some(&h), false, &[], n);
            assert_eq!(v["available"], false);
            assert_eq!(v["reason"], "no home location");
            assert!(v["net"].is_null());
            assert!(v["lighting"].is_null());
        }
    }
    #[test]
    fn north_bearing_wraps() {
        let (mut r, h, n) = setup();
        r["pad"] = json!({"latitude":29.5,"longitude":-81.008});
        let v = result(&r, Some(&h), false, &[], n);
        assert_eq!(v["bearing_deg"], 0);
        assert_eq!(v["compass"], "N");
    }
    #[test]
    fn receiver_review_edges() {
        let (r, h, n) = setup();
        let v = result(&r, Some(&h), false, &[], n);
        let good = plan(&v, n, &h);
        let mut p = good.clone();
        p.sky.hour_local = "3 AM".into();
        assert_eq!(validate(&p, &v, &r, &h, n), Err("sky hour not in input"));
        for text in [
            "Visible in 900 sec",
            "Visible in 900 secs",
            "Look ENE ~ low",
        ] {
            let mut p = good.clone();
            p.tip = text.into();
            assert!(validate(&p, &v, &r, &h, n).is_err());
        }
        for text in ["Try again tonight.", "Try again at midnight."] {
            let mut p = good.clone();
            p.tip = text.into();
            validate(&p, &v, &r, &h, n).unwrap();
        }
        let v = view(
            &r,
            false,
            Some(&h),
            &Config {
                step_out_lead_min: 15,
                ..Default::default()
            },
            &[],
            n,
        );
        let p = plan(&v, n, &h);
        validate(&p, &v, &r, &h, n).unwrap();
    }
    #[test]
    fn retention_and_capacity() {
        let (r, h, n) = setup();
        let v = result(&r, Some(&h), false, &[], n);
        let p = plan(&v, n, &h);
        let mut plans = vec![];
        for i in 0..6 {
            let mut x = p.clone();
            x.launch_id = format!("fixture-{i}");
            x.net += Duration::hours(i);
            plans.push(Stored {
                submission: x,
                accepted_at: n,
            });
        }
        prune(&mut plans, n);
        assert_eq!(plans.len(), 4);
        prune(&mut plans, p.net + Duration::hours(2));
        assert_eq!(plans.len(), 3);
    }
    #[tokio::test]
    async fn http_auth_404_strict_body_persistence_broadcast() {
        use axum::{
            body::{Body, to_bytes},
            http::Request,
        };
        use tower::ServiceExt;
        let dir = tempfile::tempdir().unwrap();
        let keys = dir.path().join("keys");
        let token = "fixture-only-collector-bearer-00000000";
        std::fs::write(&keys, json!({"fixture":token}).to_string()).unwrap();
        let (r, h, _) = setup();
        let a = App::new(crate::hub::Config {
            data_dir: dir.path().join("data"),
            home: Some(h.clone()),
            collector_tokens_file: Some(keys),
            ..Default::default()
        })
        .await
        .unwrap();
        let now = Utc::now();
        let mut r = r;
        let net = now + Duration::hours(2);
        r["net"] = json!(net);
        r["window_start"] = json!(net);
        r["window_end"] = json!(net + Duration::minutes(20));
        a.cache.write().await.insert(
            "launches".into(),
            crate::hub::Cached {
                data: json!({"results":[r.clone()]}),
                fetched_at: Some(now),
                next_attempt: now,
                error: None,
                ttl_seconds: 600,
            },
        );
        let v = result(&r, Some(&h), false, &[], now);
        let p = plan(&v, now, &h);
        let routes = crate::hub::router(a.clone()).unwrap();
        let response = routes
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/v1/launches/missing/viewing")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), 404);
        let body = to_bytes(response.into_body(), 4096).await.unwrap();
        assert_eq!(
            serde_json::from_slice::<Value>(&body).unwrap(),
            json!({"error":"unknown launch"})
        );
        let send = |body: Value, bearer: &str| {
            Request::builder()
                .method("POST")
                .uri("/v1/launches/viewing-plan")
                .header("authorization", format!("Bearer {bearer}"))
                .body(Body::from(body.to_string()))
                .unwrap()
        };
        assert_eq!(
            routes
                .clone()
                .oneshot(send(json!(p), "wrong"))
                .await
                .unwrap()
                .status(),
            401
        );
        let mut bad = json!(p);
        bad["extra"] = json!(1);
        assert_eq!(
            routes
                .clone()
                .oneshot(send(bad, token))
                .await
                .unwrap()
                .status(),
            422
        );
        let mut bad = json!(p);
        bad["launch_id"] = json!("missing");
        assert_eq!(
            routes
                .clone()
                .oneshot(send(bad, token))
                .await
                .unwrap()
                .status(),
            422
        );
        let mut bad = json!(p);
        bad["net"] = json!(net + Duration::minutes(20));
        assert_eq!(
            routes
                .clone()
                .oneshot(send(bad, token))
                .await
                .unwrap()
                .status(),
            422
        );
        let mut rx = a.tx.subscribe();
        assert_eq!(
            routes
                .clone()
                .oneshot(send(json!(p), token))
                .await
                .unwrap()
                .status(),
            200
        );
        assert_eq!(rx.recv().await.unwrap()["topic"], "viewing_plan");
        assert_eq!(load(&a.config.data_dir).unwrap().len(), 1);
        let response = routes
            .clone()
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/v1/launches/viewing-plan")
                    .body(Body::from(vec![b' '; 65537]))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), 413);
        std::fs::write(a.config.data_dir.join("viewing_plans.json"), "bad").unwrap();
        assert!(load(&a.config.data_dir).is_err());
    }
    #[test]
    fn lv_at_14_exact_keys_null_rules_and_precedence() {
        let (mut r, h, n) = setup();
        let initial = result(&r, Some(&h), false, &[], n);
        let p = plan(&initial, n, &h);
        let plans = [p];
        let keys = [
            "available",
            "id",
            "viewable",
            "net",
            "net_precision",
            "window_start",
            "window_end",
            "status",
            "km",
            "bearing_deg",
            "compass",
            "clear_sec",
            "clear_elevation_deg",
            "lighting",
            "boom",
            "travel",
            "travel_basis",
            "step_out_at",
            "visible_from",
            "source_stale",
            "reason",
            "plan",
            "plan_valid",
            "plan_reason",
            "sky",
        ];
        let check = |v: &Value| {
            let o = v.as_object().unwrap();
            assert_eq!(o.len(), 25);
            for k in keys {
                assert!(o.contains_key(k), "{k}");
            }
            assert_eq!(v["plan_valid"], v["plan_reason"].is_null());
            if v["plan_valid"] != true {
                assert!(v["plan"].is_null());
                assert!(v["sky"].is_null());
            }
            if v["available"] == false {
                for (k, val) in o {
                    if ![
                        "id",
                        "available",
                        "viewable",
                        "source_stale",
                        "reason",
                        "plan_valid",
                        "plan_reason",
                    ]
                    .contains(&k.as_str())
                    {
                        assert!(val.is_null(), "{k}");
                    }
                }
            } else if v["viewable"] == false {
                for k in &keys[8..19] {
                    assert!(v[k].is_null(), "{k}");
                }
            }
        };
        check(&initial);
        let good = result(&r, Some(&h), false, &plans, n);
        check(&good);
        assert!(!good["plan"]["accepted_at"].is_null());
        r["net"] = json!(plans[0].net + Duration::minutes(20));
        let slipped = result(&r, Some(&h), false, &plans, n);
        check(&slipped);
        assert_eq!(slipped["plan_reason"], "launch time changed");
        let distant = result(&r, Some(&h), false, &plans, n - Duration::hours(40));
        check(&distant);
        assert_eq!(distant["plan_reason"], "forecast not out yet");
        r["status"]["abbrev"] = json!("Hold");
        r["net_precision"]["abbrev"] = json!("HR");
        let hold = result(&r, Some(&h), false, &plans, n - Duration::hours(40));
        check(&hold);
        assert_eq!(hold["reason"], "on hold");
        assert_eq!(hold["plan_reason"], "not viewable");
        r["pad"] = json!({"latitude":34.632,"longitude":-120.61});
        let far = result(&r, Some(&h), false, &plans, n);
        check(&far);
        assert_eq!(far["reason"], "too far to see");
        let nohome = result(&r, None, false, &plans, n);
        check(&nohome);
        assert_eq!(nohome["reason"], "no home location");
        let stale = result(&r, None, true, &plans, n);
        check(&stale);
        assert_eq!(stale["reason"], "launch source stale");
        assert_eq!(stale["plan_reason"], "launch source stale");
    }
}
