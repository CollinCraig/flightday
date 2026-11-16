use crate::hub::Cached;
use chrono::{DateTime, Datelike, Timelike, Utc};
use serde_json::{Value, json};
use std::collections::BTreeMap;
fn text<'a>(v: &'a Value, key: &str) -> &'a str {
    v[key].as_str().unwrap_or("")
}
fn date(v: &Value) -> Option<DateTime<Utc>> {
    DateTime::parse_from_rfc3339(v.as_str()?)
        .ok()
        .map(|d| d.with_timezone(&Utc))
}
fn data<'a>(cache: &'a BTreeMap<String, Cached>, key: &str) -> &'a Value {
    cache.get(key).map(|c| &c.data).unwrap_or(&Value::Null)
}
pub fn scene(
    cache: &BTreeMap<String, Cached>,
    now: DateTime<Utc>,
    tz: chrono_tz::Tz,
    launch_hours: i64,
    recent: &[String],
    theme: &str,
) -> Value {
    scene_with_home(cache, now, tz, launch_hours, recent, theme, None)
}
#[allow(clippy::too_many_arguments)]
pub fn scene_with_home(
    cache: &BTreeMap<String, Cached>,
    now: DateTime<Utc>,
    tz: chrono_tz::Tz,
    launch_hours: i64,
    recent: &[String],
    theme: &str,
    home: Option<&crate::home::Home>,
) -> Value {
    let tz = home
        .and_then(|h| h.time_zone.as_ref())
        .and_then(|s| s.parse().ok())
        .unwrap_or(tz);
    let local = now.with_timezone(&tz);
    let mut rise = 360i64;
    let mut set = 1080i64;
    let mut weather = "";
    let mut events = Vec::new();
    if let Some(states) = data(cache, "ha").as_array() {
        for s in states {
            let id = text(s, "entity_id");
            if id == "sun.sun" {
                if let Some(t) = date(&s["attributes"]["next_rising"]) {
                    let t = t.with_timezone(&tz);
                    rise = (t.hour() * 60 + t.minute()) as i64
                }
                if let Some(t) = date(&s["attributes"]["next_setting"]) {
                    let t = t.with_timezone(&tz);
                    set = (t.hour() * 60 + t.minute()) as i64
                }
            }
            if id.starts_with("weather.") {
                weather = text(s, "state")
            }
        }
    }
    for (key, c) in cache {
        if key.starts_with("calendar_")
            && c.error.is_none()
            && let Some(a) = c.data.as_array()
        {
            events.extend(a.iter())
        }
    }
    events.sort_by_key(|e| date(&e["start"]["dateTime"]));
    let minute = (local.hour() * 60 + local.minute()) as i64;
    let part = if minute >= rise - 45 && minute < rise + 75 {
        "dawn"
    } else if minute >= rise + 75 && minute < set - 75 {
        "day"
    } else if minute >= set - 75 && minute < set + 45 {
        "dusk"
    } else {
        "night"
    };
    let part = home.map(|h| h.daypart(now)).unwrap_or(part);
    let sun_times = home.map(|h| h.sun_times(now));
    let rules = [
        (
            "birthday",
            vec![
                "birthday",
                "bday",
                "b-day",
                "party",
                "anniversary",
                "celebrat",
            ],
            vec!["celebration", "aurora"],
            720,
        ),
        (
            "trip",
            vec!["flight", "trip", "travel", "airport", "vacation"],
            vec!["voyage"],
            360,
        ),
        (
            "game day",
            vec![
                "game",
                "match",
                "kickoff",
                "playoff",
                "grand prix",
                "f1",
                "race day",
            ],
            vec!["rockets"],
            180,
        ),
        (
            "dinner",
            vec!["dinner", "date night", "restaurant", "supper"],
            vec!["dusk"],
            120,
        ),
        (
            "movie night",
            vec!["movie", "film", "cinema"],
            vec!["deepspace"],
            90,
        ),
        (
            "launch watch",
            vec!["launch", "starship", "liftoff", "rocket"],
            vec!["rockets"],
            240,
        ),
    ];
    let event = events.iter().find_map(|e| {
        let start = date(&e["start"]["dateTime"])
            .or_else(|| date(&json!(format!("{}T00:00:00Z", text(&e["start"], "date")))))?;
        let end = date(&e["end"]["dateTime"]).unwrap_or(start + chrono::Duration::days(1));
        if end < now {
            return None;
        }
        let title = text(e, "summary").to_lowercase();
        rules
            .iter()
            .find(|(_, keys, _, lead)| {
                start - now <= chrono::Duration::minutes(*lead)
                    && keys.iter().any(|k| title.contains(k))
            })
            .map(|r| (r, start))
    });
    let m = local.month();
    let d = local.day();
    let first = chrono::NaiveDate::from_ymd_opt(local.year(), 11, 1)
        .unwrap()
        .weekday()
        .num_days_from_sunday();
    let thanksgiving = 1 + (11 - first) % 7 + 21;
    let holiday = match (m, d) {
        (12, 31) | (1, 1) => vec!["celebration"],
        (2, 13..=14) => vec!["valentine"],
        (4, 12) => vec!["rockets", "voyage"],
        (7, 3..=4) => vec!["celebration", "rockets"],
        (7, 16..=24) => vec!["voyage", "rockets"],
        (10, 25..=31) => vec!["halloween"],
        (11, _) if d >= thanksgiving - 1 && d <= thanksgiving + 1 => vec!["autumn", "dusk"],
        (12, 12..=26) => vec!["christmas", "winter"],
        _ => vec![],
    };
    let season = if m == 12 || m <= 2 {
        "winter"
    } else if (9..=11).contains(&m) {
        "autumn"
    } else {
        ""
    };
    let mut pool: Vec<Value> =
        serde_json::from_str(include_str!("../assets/backgrounds.json")).unwrap();
    for p in &mut pool {
        p["source"] = json!("nasa");
    }
    pool.push(json!({"id":"omarchy:liftoff","source":"omarchy","theme":"tokyo-night","src":"img/liftoff-1920.webp","title":"Liftoff","credit":"Omarchy wallpaper","tags":["dusk","dawn","rockets","celebration"]}));
    pool.push(json!({"id":"omarchy:dawn","source":"omarchy","theme":"starship","src":"img/dawn-1920.webp","title":"Flight 14 at dawn","credit":"Omarchy wallpaper","tags":["dawn","day","rockets"]}));
    let apod = data(cache, "apod");
    if apod["media_type"] == "image" {
        pool.push(json!({"id":"apod","source":"apod","src":apod["url"],"title":apod["title"],"credit":apod["copyright"].as_str().unwrap_or("NASA APOD"),"tags":["night","deepspace"]}));
    }
    let launches = data(cache, "launches")["results"].as_array();
    let launch = launches.and_then(|a| {
        a.iter().find(|l| {
            date(&l["net"]).is_some_and(|t| {
                t - now <= chrono::Duration::hours(launch_hours)
                    && now - t < chrono::Duration::hours(2)
            }) && ![3, 4, 7].contains(&l["status"]["id"].as_i64().unwrap_or(0))
        })
    });
    let mut pin = None;
    if let Some(l) = launch {
        let src = l["image"]["image_url"].as_str().or(l["image"].as_str());
        if let Some(src) = src {
            let live = l["webcast_live"].as_bool().unwrap_or(false);
            let item = json!({"id":format!("launch:{}",l["id"]),"source":"launch","src":src,"title":l["name"],"credit":l["image"]["credit"],"tags":["rockets"],"net":l["net"],"status":l["status"],"webcasts":l.get("vid_urls").or(l.get("vidURLs")).cloned().unwrap_or(json!([])),"live":live});
            if live || date(&l["net"]).is_some_and(|t| t - now < chrono::Duration::hours(1)) {
                pin = Some(item.clone())
            }
            pool.push(item)
        }
    }
    // A provider-confirmed webcast is a live event; a scheduled time alone is not proof of live activity.
    if pin.is_none()
        && let Some(events) = data(cache, "events")["results"].as_array()
        && let Some(e) = events.iter().find(|e| {
            e["webcast_live"] == true
                && date(&e["date"]).is_some_and(|t| (now - t).num_minutes().abs() < 120)
        })
        && let Some(src) = e["image"]["image_url"].as_str()
    {
        pin = Some(
            json!({"id":format!("event:{}",e["id"]),"source":"event","src":src,"title":e["name"],"credit":e["image"]["credit"],"net":e["date"],"live":true,"webcasts":e["vid_urls"],"tags":["voyage"]}),
        );
    }
    let mut choices = Vec::new();
    let mut total = 0.0;
    for item in pool {
        let tags = item["tags"].as_array().cloned().unwrap_or_default();
        let has = |tag: &str| tags.iter().any(|t| t == tag);
        let source = text(&item, "source");
        let mut w = match source {
            "omarchy" => 4.0,
            "apod" => 6.0,
            _ => 1.0,
        };
        let mut why = source.to_owned();
        if source == "omarchy" && item["theme"] == theme {
            w *= 1.6
        }
        if has(part) {
            w *= 3.0;
            why = part.into()
        } else if source != "omarchy" && ["dawn", "day", "dusk", "night"].iter().any(|p| has(p)) {
            w *= 0.15
        }
        let storm = weather.contains("lightning") || weather == "hail";
        let rain = weather == "rainy" || weather == "pouring";
        if (storm && (has("storm") || has("rain"))) || (rain && has("rain")) {
            w *= 6.0;
            why = "weather".into()
        } else if weather.starts_with("snow") && has("winter") {
            w *= 5.0;
            why = "snow".into()
        } else if !storm && !rain && (has("storm") || has("rain")) {
            w *= 0.3
        }
        if has(season) {
            w *= 2.0
        }
        if holiday.iter().any(|t| has(t)) {
            w *= 6.0;
            why = "holiday".into()
        }
        if let Some((rule, _)) = event
            && rule.2.iter().any(|t| has(t))
        {
            w *= 8.0;
            why = rule.0.into()
        }
        if launch.is_some() {
            if source == "launch" {
                w = 400.0;
                why = "launch day".into()
            } else if has("rockets") {
                w *= 4.0
            }
        }
        if recent.iter().any(|s| s == text(&item, "id")) {
            continue;
        }
        total += w;
        choices.push((item, w, why));
    }
    let pinned = pin.is_some();
    let (item, reason) = if let Some(pin) = pin {
        {
            let reason = if pin["source"] == "event" {
                "live event"
            } else {
                "launch day"
            };
            (pin, reason.to_owned())
        }
    } else {
        let mut draw = rand::random::<f64>() * total;
        let picked = choices.into_iter().find(|(_, w, _)| {
            draw -= w;
            draw <= 0.0
        });
        picked
            .map(|(i, _, r)| (i, r))
            .unwrap_or((Value::Null, "unavailable".into()))
    };
    json!({"item":item,"reason":reason,"selected_at":now,"daypart":part,"event_start":event.map(|(_,s)|s),"scrim":0.65,"pinned":pinned,"next_sunrise":sun_times.and_then(|s|s.0),"next_sunset":sun_times.and_then(|s|s.1),"sun_source":if home.is_some(){"home-location-noaa-approximate"}else if cache.contains_key("ha"){"home-assistant-or-fallback"}else{"fallback-06:00-18:00"}})
}
