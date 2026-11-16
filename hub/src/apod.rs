//! NASA APOD with validation, last-good retention and a NASA Image Library fallback.
//!
//! The APOD API (api.nasa.gov/planetary/apod) intermittently returns HTTP 500 and, since APOD
//! moved to science.nasa.gov, can answer 200 with a scraped site placeholder (title
//! "NASA Science", the NASA logo as `url`). Such responses are rejected rather than shown.
use crate::hub::{App, Cached, atomic, bounded, retry_after, secret};
use chrono::{DateTime, Utc};
use serde_json::{Value, json};
use std::time::Duration;

pub const TTL: u64 = 21600;
const FIRST_RETRY: u64 = 1800;
const IMAGE_LIBRARY: &str =
    "https://images-api.nasa.gov/search?q=nebula%20galaxy&media_type=image&page_size=60";

fn https(v: &Value) -> Option<&str> {
    v.as_str().filter(|s| s.starts_with("https://"))
}

/// Normalize an APOD API object. Video days use the API thumbnail as the still `url`
/// (`media_type` becomes `image`, the original is kept as `original_media_type` and `video_url`).
pub fn normalize(raw: &Value) -> Result<Value, String> {
    let raw = match raw {
        Value::Array(a) => a.last().ok_or("empty APOD list")?,
        v => v,
    };
    let title = raw["title"].as_str().unwrap_or("").trim();
    let url = raw["url"].as_str().unwrap_or("");
    if title.is_empty() || title == "NASA Science" || url.contains("nasa-logo") {
        return Err("APOD upstream returned a placeholder".into());
    }
    let mut out = raw.clone();
    let obj = out.as_object_mut().ok_or("APOD payload is not an object")?;
    obj.remove("service_version");
    obj.insert("source".into(), json!("apod"));
    match raw["media_type"].as_str() {
        Some("image") => {
            https(&raw["url"]).ok_or("APOD image URL missing")?;
        }
        Some("video") => {
            let thumb = https(&raw["thumbnail_url"]).ok_or("APOD video without thumbnail")?;
            obj.insert("original_media_type".into(), json!("video"));
            obj.insert("video_url".into(), raw["url"].clone());
            obj.insert("url".into(), json!(thumb));
            obj.insert("hdurl".into(), json!(thumb));
            obj.insert("media_type".into(), json!("image"));
        }
        other => return Err(format!("unsupported APOD media_type {other:?}")),
    }
    Ok(out)
}

/// Pick a daily-stable NASA Image Library item and shape it like an APOD image.
pub fn from_image_library(search: &Value, today: chrono::NaiveDate) -> Option<Value> {
    let items: Vec<&Value> = search["collection"]["items"]
        .as_array()?
        .iter()
        .filter(|i| {
            i["data"][0]["media_type"] == "image"
                && i["data"][0]["title"].as_str().is_some()
                && i["links"].as_array().is_some_and(|l| !l.is_empty())
        })
        .collect();
    // Prefer items offering a wall-sized rendition; fall back to any image.
    let sized = |i: &&Value| {
        i["links"].as_array().is_some_and(|l| {
            l.iter().any(|l| {
                l["href"]
                    .as_str()
                    .is_some_and(|h| h.contains("~large") || h.contains("~medium"))
            })
        })
    };
    let preferred: Vec<&Value> = items.iter().copied().filter(sized).collect();
    let items = if preferred.is_empty() {
        items
    } else {
        preferred
    };
    if items.is_empty() {
        return None;
    }
    use chrono::Datelike;
    let item = items[today.num_days_from_ce() as usize % items.len()];
    let d = &item["data"][0];
    let links = item["links"].as_array()?;
    let image = |suffix: &str| {
        links
            .iter()
            .filter_map(|l| https(&l["href"]))
            .find(|h| h.contains(suffix))
    };
    let url = image("~large")
        .or_else(|| image("~medium"))
        .or_else(|| links.iter().find_map(|l| https(&l["href"])))?;
    let credit = d["secondary_creator"]
        .as_str()
        .or(d["photographer"].as_str())
        .or(d["center"].as_str())
        .map(|c| format!("NASA Image Library / {c}"))
        .unwrap_or_else(|| "NASA Image Library".into());
    Some(json!({
        "date": today.to_string(),
        "title": crate::headlines::sanitize(d["title"].as_str()?, 200),
        "explanation": crate::headlines::sanitize(d["description"].as_str().unwrap_or(""), 1200),
        "url": url,
        "hdurl": image("~orig").unwrap_or(url),
        "media_type": "image",
        "copyright": credit,
        "nasa_id": d["nasa_id"],
        "source": "nasa-images",
        "fallback": true,
    }))
}

async fn get_json(app: &App, url: &str) -> Result<Value, (String, u64)> {
    let r = app
        .client
        .get(url)
        .send()
        .await
        .map_err(|_| ("network error".to_owned(), 0))?;
    let retry = r
        .headers()
        .get("retry-after")
        .and_then(|s| s.to_str().ok())
        .map(retry_after)
        .unwrap_or(0);
    if !r.status().is_success() {
        return Err((format!("HTTP {}", r.status().as_u16()), retry));
    }
    let b = bounded(r, 4 * 1024 * 1024).await.map_err(|e| (e, 0))?;
    serde_json::from_slice(&b).map_err(|_| ("invalid JSON".into(), 0))
}

fn usable(c: &Cached) -> bool {
    c.fetched_at.is_some() && c.data["url"].as_str().is_some()
}

pub async fn poll(app: App) {
    let key = secret("NASA_API_KEY").ok().flatten();
    let key = key.unwrap_or_else(|| "DEMO_KEY".into());
    let apod_url = format!("https://api.nasa.gov/planetary/apod?api_key={key}&thumbs=true");
    let dir = app.config.data_dir.clone();
    let (path, good_path) = (dir.join("apod.json"), dir.join("apod_last_good.json"));
    let read = |p: std::path::PathBuf| async move {
        tokio::fs::read(p)
            .await
            .ok()
            .and_then(|b| serde_json::from_slice::<Cached>(&b).ok())
    };
    let mut current = read(path.clone()).await;
    let mut last_good = read(good_path.clone())
        .await
        .filter(usable)
        .filter(|c| normalize(&c.data).is_ok());
    // A saved real APOD is also a last-good candidate (files from before this module).
    if last_good.is_none()
        && let Some(c) = current
            .as_ref()
            .filter(|c| usable(c) && c.data["source"] != "nasa-images")
        && let Ok(data) = normalize(&c.data)
    {
        last_good = Some(Cached { data, ..c.clone() });
    }
    // Honor the saved APOD retry deadline (e.g. a DEMO_KEY Retry-After) across restarts.
    let mut next_apod = current
        .as_ref()
        .map(|c| c.next_attempt)
        .unwrap_or_else(Utc::now);
    let mut apod_error = current.as_ref().and_then(|c| c.error.clone());
    if let Some(c) = &current {
        app.cache.write().await.insert("apod".into(), c.clone());
    }
    let mut failures = 0u32;
    loop {
        let now = Utc::now();
        let previous = current.clone();
        if now >= next_apod {
            match get_json(&app, &apod_url)
                .await
                .and_then(|v| normalize(&v).map_err(|e| (e, 0)))
            {
                Ok(data) => {
                    failures = 0;
                    apod_error = None;
                    next_apod = now + chrono::Duration::seconds(TTL as i64);
                    let c = Cached {
                        data,
                        fetched_at: Some(now),
                        next_attempt: next_apod,
                        error: None,
                        ttl_seconds: TTL,
                    };
                    if atomic(&good_path, &serde_json::to_vec(&c).unwrap())
                        .await
                        .is_err()
                    {
                        eprintln!("cache persistence failed: apod_last_good");
                    }
                    last_good = Some(c.clone());
                    current = Some(c);
                }
                Err((e, retry)) => {
                    failures = (failures + 1).min(8);
                    let delay = (FIRST_RETRY * 2u64.pow(failures - 1)).min(TTL).max(retry)
                        + rand::random_range(0..60);
                    next_apod = now + chrono::Duration::seconds(delay as i64);
                    apod_error = Some(format!("APOD {e}"));
                }
            }
        } else if apod_error.is_none() && !current.as_ref().is_some_and(usable) {
            apod_error = Some("APOD retry deferred".into());
        }
        if let Some(err) = &apod_error {
            current =
                Some(fallback(&app, err, next_apod, last_good.as_ref(), current.as_ref()).await);
        }
        let c = current.clone().expect("apod state set");
        if atomic(&path, &serde_json::to_vec(&c).unwrap())
            .await
            .is_err()
        {
            eprintln!("cache persistence failed: apod");
        }
        app.cache.write().await.insert("apod".into(), c.clone());
        if previous
            .as_ref()
            .is_none_or(|o| o.data != c.data || o.error != c.error)
        {
            let _ = app.tx.send(json!({"topic":"apod","data":c.view()}));
        }
        // Without any image yet, re-try the fallback sooner than the APOD schedule.
        let mut wake = next_apod;
        if !usable(&c) {
            wake = wake.min(Utc::now() + chrono::Duration::seconds(900));
        }
        let wait = (wake - Utc::now()).num_seconds().clamp(5, 604800) as u64;
        tokio::time::sleep(Duration::from_secs(wait)).await;
    }
}

/// Last-good APOD if one exists, otherwise today's NASA Image Library pick (reused while still
/// today's), otherwise whatever was last served. The APOD error is always reported.
async fn fallback(
    app: &App,
    err: &str,
    next_apod: DateTime<Utc>,
    last_good: Option<&Cached>,
    current: Option<&Cached>,
) -> Cached {
    let base = |data: Value, fetched_at: Option<DateTime<Utc>>, error: String| Cached {
        data,
        fetched_at,
        next_attempt: next_apod,
        error: Some(error),
        ttl_seconds: TTL,
    };
    if let Some(g) = last_good.filter(|g| {
        g.fetched_at
            .is_some_and(|t| Utc::now() - t < chrono::Duration::days(7))
    }) {
        return base(
            g.data.clone(),
            g.fetched_at,
            format!("{err}; serving last good APOD"),
        );
    }
    let today = Utc::now().date_naive();
    let note = format!("{err}; NASA Image Library fallback");
    if let Some(c) = current.filter(|c| {
        usable(c) && c.data["source"] == "nasa-images" && c.data["date"] == today.to_string()
    }) {
        return base(c.data.clone(), c.fetched_at, note);
    }
    match get_json(app, IMAGE_LIBRARY).await {
        Ok(v) => match from_image_library(&v, today) {
            Some(data) => base(data, Some(Utc::now()), note),
            None => keep(
                current,
                base,
                format!("{err}; NASA Image Library had no usable item"),
            ),
        },
        Err((e, _)) => keep(current, base, format!("{err}; NASA Image Library {e}")),
    }
}

fn keep(
    current: Option<&Cached>,
    base: impl Fn(Value, Option<DateTime<Utc>>, String) -> Cached,
    error: String,
) -> Cached {
    match current.filter(|c| usable(c)) {
        Some(c) => base(c.data.clone(), c.fetched_at, error),
        None => base(Value::Null, None, error),
    }
}
