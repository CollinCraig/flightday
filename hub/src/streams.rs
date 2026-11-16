//! Shared Ambient "live" stream pick.
//!
//! Configured YouTube 24/7 streams are checked without an API key: a channel's `/live` page
//! (canonical watch id + `isLiveNow`), a channel's `/streams` page (live-badged lockup whose
//! title contains `match`), or a fixed `watch?v=` page. Results are cached per entry
//! (`ttl_seconds`, exponential backoff on errors) in the `streams` cache key and `streams.json`.
//! [`pick`] is pure and runs in the hub's scene loop so every screen gets the same stream.
use crate::hub::{App, Cached, atomic, bounded};
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, HashMap};

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Iss,
    PadCam,
    NasaLive,
}
impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Iss => "iss",
            Kind::PadCam => "pad_cam",
            Kind::NasaLive => "nasa_live",
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Entry {
    /// Stable slug for this entry.
    pub id: String,
    pub kind: Kind,
    /// Display title; defaults to the live video's title.
    #[serde(default)]
    pub title: Option<String>,
    pub provider: String,
    /// YouTube handle (`@NASA`) or `channel/UC…`.
    #[serde(default)]
    pub channel: Option<String>,
    /// Case-insensitive title substring, searched among the channel's live streams.
    #[serde(default, rename = "match")]
    pub needle: Option<String>,
    /// Fixed video id; checked first, then `channel`(+`match`) if it is no longer live.
    #[serde(default)]
    pub video_id: Option<String>,
    /// Pad / location substrings (pad cams only) matched against LL2 `pad.name` + `pad.location.name`.
    #[serde(default)]
    pub pads: Vec<String>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
pub struct StreamsConfig {
    pub enabled: bool,
    pub ttl_seconds: u64,
    pub rotate_seconds: u64,
    pub pad_window_hours: i64,
    pub entries: Vec<Entry>,
    /// Test hook; not configurable from TOML.
    #[serde(skip)]
    pub youtube_base: String,
}

fn entry(
    id: &str,
    kind: Kind,
    provider: &str,
    channel: &str,
    needle: &str,
    pads: &[&str],
) -> Entry {
    Entry {
        id: id.into(),
        kind,
        title: None,
        provider: provider.into(),
        channel: Some(channel.into()),
        needle: (!needle.is_empty()).then(|| needle.into()),
        video_id: None,
        pads: pads.iter().map(|s| (*s).into()).collect(),
    }
}

impl Default for StreamsConfig {
    fn default() -> Self {
        let cape = ["Cape Canaveral", "Kennedy"];
        let starbase = ["Starbase", "Boca Chica"];
        Self {
            enabled: true,
            ttl_seconds: 720,
            rotate_seconds: 1800,
            pad_window_hours: 24,
            entries: vec![
                entry(
                    "nasa-iss",
                    Kind::Iss,
                    "NASA",
                    "@NASA",
                    "International Space Station",
                    &[],
                ),
                entry("sen-iss-4k", Kind::Iss, "Sen", "@sen", "24/7", &[]),
                entry(
                    "nasa-live",
                    Kind::NasaLive,
                    "NASA",
                    "@NASA",
                    "NASA Live",
                    &[],
                ),
                entry(
                    "nsf-starbase",
                    Kind::PadCam,
                    "NASASpaceflight",
                    "@NASASpaceflight",
                    "Starbase Live",
                    &starbase,
                ),
                entry(
                    "nsf-space-coast",
                    Kind::PadCam,
                    "NASASpaceflight",
                    "@NASASpaceflight",
                    "Space Coast Live",
                    &cape,
                ),
                entry(
                    "labpadre-starbase",
                    Kind::PadCam,
                    "LabPadre",
                    "@LabPadre",
                    "Starbase Live 24/7",
                    &starbase,
                ),
                entry(
                    "labpadre-cape",
                    Kind::PadCam,
                    "LabPadre",
                    "@LabPadre",
                    "Cape Cam",
                    &cape,
                ),
            ],
            youtube_base: "https://www.youtube.com".into(),
        }
    }
}

fn slug(s: &str) -> bool {
    (1..=48).contains(&s.len())
        && s.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
}
pub fn valid_video_id(s: &str) -> bool {
    s.len() == 11
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}
fn valid_channel(s: &str) -> bool {
    let ok = |t: &str| {
        (1..=64).contains(&t.len())
            && t.bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
    };
    s.strip_prefix('@')
        .or_else(|| s.strip_prefix("channel/UC"))
        .is_some_and(ok)
}

impl StreamsConfig {
    pub fn validate(&self) -> anyhow::Result<()> {
        anyhow::ensure!(
            (300..=3600).contains(&self.ttl_seconds),
            "streams.ttl_seconds must be 300–3600"
        );
        anyhow::ensure!(
            (300..=7200).contains(&self.rotate_seconds),
            "streams.rotate_seconds must be 300–7200"
        );
        anyhow::ensure!(
            (1..=72).contains(&self.pad_window_hours),
            "streams.pad_window_hours must be 1–72"
        );
        anyhow::ensure!(self.entries.len() <= 32, "at most 32 streams");
        let mut seen = std::collections::BTreeSet::new();
        for e in &self.entries {
            let id = &e.id;
            anyhow::ensure!(
                slug(id) && seen.insert(id.clone()),
                "streams: invalid or duplicate id {id:?}"
            );
            anyhow::ensure!(
                (1..=64).contains(&e.provider.len()),
                "streams.{id}: provider required"
            );
            anyhow::ensure!(
                e.channel.is_some() || e.video_id.is_some(),
                "streams.{id}: channel or video_id required"
            );
            anyhow::ensure!(
                e.channel.as_deref().is_none_or(valid_channel),
                "streams.{id}: channel must be @handle or channel/UC…"
            );
            anyhow::ensure!(
                e.video_id.as_deref().is_none_or(valid_video_id),
                "streams.{id}: invalid video_id"
            );
            anyhow::ensure!(
                e.needle
                    .as_ref()
                    .is_none_or(|m| (1..=120).contains(&m.len())),
                "streams.{id}: match must be 1–120 chars"
            );
            anyhow::ensure!(
                e.title
                    .as_ref()
                    .is_none_or(|t| (1..=200).contains(&t.len())),
                "streams.{id}: title must be 1–200 chars"
            );
            anyhow::ensure!(
                e.pads.len() <= 8 && e.pads.iter().all(|p| (1..=64).contains(&p.len())),
                "streams.{id}: at most 8 pads of 1–64 chars"
            );
            anyhow::ensure!(
                e.pads.is_empty() || e.kind == Kind::PadCam,
                "streams.{id}: pads only apply to pad_cam"
            );
        }
        Ok(())
    }
}

/// Per-entry resolution state (persisted).
#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
pub struct Status {
    pub id: String,
    pub live: bool,
    pub video_id: Option<String>,
    pub video_title: Option<String>,
    pub checked_at: Option<DateTime<Utc>>,
    pub last_live_at: Option<DateTime<Utc>>,
    pub next_check: Option<DateTime<Utc>>,
    pub failures: u32,
    pub error: Option<String>,
}

#[derive(Debug, PartialEq)]
pub enum Check {
    Live { video_id: String, title: String },
    Offline,
    Error(String),
}

fn decode_html(s: &str) -> String {
    s.replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&#x27;", "'")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&amp;", "&")
}
fn between<'a>(s: &'a str, start: &str, end: &str) -> Option<&'a str> {
    let i = s.find(start)? + start.len();
    let j = s[i..].find(end)?;
    Some(&s[i..i + j])
}

/// A watch page (directly, or via a channel's `/live`): live when the canonical URL is a watch
/// URL and the player reports `isLiveNow:true`.
pub fn parse_watch(html: &str) -> Option<(String, String)> {
    let canonical = between(html, "<link rel=\"canonical\" href=\"", "\"")?;
    let id = canonical
        .strip_prefix("https://www.youtube.com/watch?v=")
        .filter(|id| valid_video_id(id))?;
    if !html.contains("\"isLiveNow\":true") {
        return None;
    }
    let title = between(html, "<meta name=\"title\" content=\"", "\"")
        .map(decode_html)
        .unwrap_or_default();
    Some((id.to_owned(), title))
}

fn find_str(v: &Value, needle: &str) -> bool {
    match v {
        Value::String(s) => s == needle,
        Value::Array(a) => a.iter().any(|x| find_str(x, needle)),
        Value::Object(o) => o.values().any(|x| find_str(x, needle)),
        _ => false,
    }
}
fn lockups<'a>(v: &'a Value, out: &mut Vec<&'a Value>) {
    match v {
        Value::Array(a) => a.iter().for_each(|x| lockups(x, out)),
        Value::Object(o) => {
            if let Some(l) = o.get("lockupViewModel") {
                out.push(l)
            }
            o.values().for_each(|x| lockups(x, out))
        }
        _ => {}
    }
}
/// All live-badged videos on a channel's `/streams` page, in page order.
pub fn parse_streams(html: &str) -> Vec<(String, String)> {
    let Some(i) = html.find("var ytInitialData = ") else {
        return vec![];
    };
    let rest = &html[i + "var ytInitialData = ".len()..];
    let Some(Ok(data)) = serde_json::Deserializer::from_str(rest)
        .into_iter::<Value>()
        .next()
    else {
        return vec![];
    };
    let mut found = Vec::new();
    lockups(&data, &mut found);
    found
        .into_iter()
        .filter(|l| find_str(l, "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE"))
        .filter_map(|l| {
            let id = l["contentId"].as_str().filter(|id| valid_video_id(id))?;
            let title = l["metadata"]["lockupMetadataViewModel"]["title"]["content"]
                .as_str()
                .unwrap_or("");
            Some((id.to_owned(), title.to_owned()))
        })
        .collect()
}

struct Pages<'a> {
    client: &'a reqwest::Client,
    memo: HashMap<String, Result<String, String>>,
}
impl Pages<'_> {
    async fn get(&mut self, url: &str) -> Result<String, String> {
        if let Some(r) = self.memo.get(url) {
            return r.clone();
        }
        let r = async {
            let resp = self
                .client
                .get(url)
                .header("accept-language", "en-US,en;q=0.8")
                .send()
                .await
                .map_err(|_| "request failed".to_owned())?;
            if !resp.status().is_success() {
                return Err(format!("HTTP {}", resp.status().as_u16()));
            }
            let bytes = bounded(resp, 6 << 20).await?;
            Ok(String::from_utf8_lossy(&bytes).into_owned())
        }
        .await;
        self.memo.insert(url.to_owned(), r.clone());
        r
    }
}

async fn resolve(e: &Entry, base: &str, pages: &mut Pages<'_>) -> Check {
    let mut last_err = None;
    if let Some(id) = &e.video_id {
        match pages.get(&format!("{base}/watch?v={id}")).await {
            Ok(html) => {
                if let Some((vid, title)) = parse_watch(&html).filter(|(v, _)| v == id) {
                    return Check::Live {
                        video_id: vid,
                        title,
                    };
                }
            }
            Err(err) => last_err = Some(err),
        }
    }
    if let Some(channel) = &e.channel {
        let needle = e.needle.as_ref().map(|m| m.to_lowercase());
        let page = if needle.is_some() { "streams" } else { "live" };
        match pages.get(&format!("{base}/{channel}/{page}")).await {
            Ok(html) => {
                let hit = match &needle {
                    Some(n) => parse_streams(&html)
                        .into_iter()
                        .find(|(_, t)| t.to_lowercase().contains(n)),
                    None => parse_watch(&html),
                };
                return match hit {
                    Some((video_id, title)) => Check::Live { video_id, title },
                    None => Check::Offline,
                };
            }
            Err(err) => last_err = Some(err),
        }
    }
    match last_err {
        Some(err) => Check::Error(err),
        None => Check::Offline,
    }
}

/// Fold one check into an entry's status. Errors back off `ttl·2ⁿ` (≤6 h); a stream stays live
/// across errors only while its last confirmation is younger than two TTLs.
pub fn apply(s: &mut Status, check: Check, now: DateTime<Utc>, ttl: u64) {
    s.checked_at = Some(now);
    match check {
        Check::Live { video_id, title } => {
            s.live = true;
            s.video_id = Some(video_id);
            s.video_title = Some(title);
            s.last_live_at = Some(now);
            s.failures = 0;
            s.error = None;
            s.next_check = Some(now + Duration::seconds(ttl as i64));
        }
        Check::Offline => {
            s.live = false;
            s.failures = 0;
            s.error = None;
            s.next_check = Some(now + Duration::seconds(ttl as i64));
        }
        Check::Error(e) => {
            s.failures = s.failures.saturating_add(1);
            s.error = Some(e);
            let wait = (ttl.saturating_mul(1 << s.failures.min(6))).min(21600);
            s.next_check = Some(now + Duration::seconds(wait as i64));
            s.live &= s
                .last_live_at
                .is_some_and(|t| now - t < Duration::seconds(2 * ttl as i64));
        }
    }
}

pub async fn poll(app: App) {
    let cfg = app.config.streams.clone();
    poll_with(app, cfg).await
}

pub async fn poll_with(app: App, cfg: StreamsConfig) {
    let path = app.config.data_dir.join("streams.json");
    let saved: Vec<Status> = tokio::fs::read(&path)
        .await
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
        .unwrap_or_default();
    let mut statuses: Vec<Status> = cfg
        .entries
        .iter()
        .map(|e| {
            saved
                .iter()
                .find(|s| s.id == e.id)
                .cloned()
                .unwrap_or(Status {
                    id: e.id.clone(),
                    ..Default::default()
                })
        })
        .collect();
    let base = cfg.youtube_base.trim_end_matches('/').to_owned();
    let mut first = true;
    loop {
        let now = Utc::now();
        let mut pages = Pages {
            client: &app.client,
            memo: HashMap::new(),
        };
        let mut changed = first;
        for (e, s) in cfg.entries.iter().zip(statuses.iter_mut()) {
            if s.next_check.is_some_and(|t| t > now) {
                continue;
            }
            let check = resolve(e, &base, &mut pages).await;
            apply(s, check, now, cfg.ttl_seconds);
            changed = true;
        }
        if changed {
            let failing = !statuses.is_empty() && statuses.iter().all(|s| s.error.is_some());
            let next = statuses
                .iter()
                .filter_map(|s| s.next_check)
                .min()
                .unwrap_or(now + Duration::seconds(cfg.ttl_seconds as i64));
            let cached = Cached {
                data: json!({"entries": statuses}),
                fetched_at: Some(now),
                next_attempt: next,
                error: failing.then(|| "every stream check is failing".into()),
                ttl_seconds: cfg.ttl_seconds,
            };
            app.cache.write().await.insert("streams".into(), cached);
            if let Ok(bytes) = serde_json::to_vec(&statuses) {
                let _ = atomic(&path, &bytes).await;
            }
            first = false;
        }
        tokio::time::sleep(std::time::Duration::from_secs(30)).await;
    }
}

/// YouTube video id from watch / youtu.be / live / embed / shorts URLs.
pub fn youtube_id(url: &str) -> Option<String> {
    let rest = url
        .strip_prefix("https://")
        .or_else(|| url.strip_prefix("http://"))?;
    let rest = rest.strip_prefix("www.").unwrap_or(rest);
    let rest = rest.strip_prefix("m.").unwrap_or(rest);
    let id = if let Some(r) = rest.strip_prefix("youtu.be/") {
        r
    } else if let Some(r) = rest.strip_prefix("youtube.com/") {
        if let Some(q) = r.strip_prefix("watch?") {
            q.split('&').find_map(|kv| kv.strip_prefix("v="))?
        } else {
            ["live/", "embed/", "shorts/"]
                .iter()
                .find_map(|p| r.strip_prefix(p))?
        }
    } else {
        return None;
    };
    let id: String = id.chars().take_while(|c| !"?&#/".contains(*c)).collect();
    valid_video_id(&id).then_some(id)
}
pub fn embed_url(id: &str) -> String {
    format!("https://www.youtube.com/embed/{id}?autoplay=1&mute=1&playsinline=1&rel=0")
}

fn date(v: &Value) -> Option<DateTime<Utc>> {
    DateTime::parse_from_rfc3339(v.as_str()?)
        .ok()
        .map(|d| d.with_timezone(&Utc))
}
fn launch_ref(l: &Value) -> Value {
    json!({"id":l["id"],"name":l["name"],"net":l["net"],"pad":l["pad"]["name"],"location":l["pad"]["location"]["name"]})
}

/// (1) a live LL2 launch webcast within [-12 h, +3 h] of NET.
fn launch_webcast(launches: &[Value], now: DateTime<Utc>) -> Option<Value> {
    let mut sorted: Vec<&Value> = launches.iter().collect();
    sorted.sort_by_key(|l| date(&l["net"]));
    sorted.into_iter().find_map(|l| {
        let net = date(&l["net"])?;
        if net - now > Duration::hours(3) || now - net > Duration::hours(12) {
            return None;
        }
        let webcast_live = l["webcast_live"] == true;
        let vids = l.get("vid_urls").or(l.get("vidURLs"))?.as_array()?;
        let mut live: Vec<&Value> = vids
            .iter()
            .filter(|v| {
                let open = date(&v["start_time"]).is_none_or(|t| t <= now)
                    && date(&v["end_time"]).is_none_or(|t| t > now);
                v["url"].as_str().is_some_and(|u| u.starts_with("https://"))
                    && (v["live"] == true || (webcast_live && open && v.get("live").is_none()))
                    && date(&v["end_time"]).is_none_or(|t| t > now)
            })
            .collect();
        live.sort_by_key(|v| {
            (
                youtube_id(v["url"].as_str().unwrap_or("")).is_none(),
                v["priority"].as_i64().unwrap_or(i64::MAX),
            )
        });
        let v = live.first()?;
        let url = v["url"].as_str()?;
        let yt = youtube_id(url);
        let provider = v["publisher"]["name"]
            .as_str()
            .or(v["source"].as_str())
            .unwrap_or("Launch Library 2");
        Some(json!({
            "kind":"launch_webcast","id":format!("launch:{}",l["id"].as_str().unwrap_or("")),
            "title":v["title"].as_str().filter(|t|!t.is_empty()).or(l["name"].as_str()),
            "provider":provider,"url":url,"embed_url":yt.as_deref().map(embed_url),
            "is_youtube":yt.is_some(),"video_id":yt,"live":true,"source":"ll2",
            "reason":"launch webcast live","launch":launch_ref(l),
        }))
    })
}

fn view(e: &Entry, s: &Status, reason: &str, rotates_at: Option<DateTime<Utc>>) -> Option<Value> {
    let id = s.video_id.as_ref()?;
    let url = format!("https://www.youtube.com/watch?v={id}");
    let title = e
        .title
        .clone()
        .or(s.video_title.clone())
        .unwrap_or_default();
    Some(json!({
        "kind":e.kind.as_str(),"id":e.id,"title":title,"provider":e.provider,"url":url,
        "embed_url":embed_url(id),"is_youtube":true,"video_id":id,"live":s.live,
        "source":"youtube-live-check","checked_at":s.checked_at,"reason":reason,
        "rotates_at":rotates_at,"launch":null,
    }))
}

/// The shared stream pick, or `null` when no configured stream is confirmed live.
pub fn pick(cache: &BTreeMap<String, Cached>, now: DateTime<Utc>, cfg: &StreamsConfig) -> Value {
    let empty = vec![];
    let launches = cache
        .get("launches")
        .and_then(|c| c.data["results"].as_array())
        .unwrap_or(&empty);
    if let Some(v) = launch_webcast(launches, now) {
        return v;
    }
    let statuses: Vec<Status> = cache
        .get("streams")
        .and_then(|c| serde_json::from_value(c.data["entries"].clone()).ok())
        .unwrap_or_default();
    let live: Vec<(&Entry, &Status)> = cfg
        .entries
        .iter()
        .filter_map(|e| Some((e, statuses.iter().find(|s| s.id == e.id && s.live)?)))
        .filter(|(_, s)| s.video_id.is_some())
        .collect();
    let period = cfg.rotate_seconds.max(1) as i64;
    let slot = now.timestamp().div_euclid(period);
    let rotates_at = DateTime::from_timestamp((slot + 1) * period, 0);
    // (2) pad cams while a launch is within the window at a matching pad.
    let mut upcoming: Vec<&Value> = launches
        .iter()
        .filter(|l| {
            date(&l["net"]).is_some_and(|t| {
                t - now <= Duration::hours(cfg.pad_window_hours) && now - t < Duration::hours(2)
            }) && ![3, 4, 7].contains(&l["status"]["id"].as_i64().unwrap_or(0))
        })
        .collect();
    upcoming.sort_by_key(|l| date(&l["net"]));
    for l in upcoming {
        let pad = format!(
            "{} {}",
            l["pad"]["name"].as_str().unwrap_or(""),
            l["pad"]["location"]["name"].as_str().unwrap_or("")
        )
        .to_lowercase();
        let cams: Vec<_> = live
            .iter()
            .filter(|(e, _)| {
                e.kind == Kind::PadCam && e.pads.iter().any(|p| pad.contains(&p.to_lowercase()))
            })
            .collect();
        if !cams.is_empty() {
            let (e, s) = cams[slot.rem_euclid(cams.len() as i64) as usize];
            if let Some(mut v) = view(e, s, "launch within window at pad", rotates_at) {
                v["launch"] = launch_ref(l);
                return v;
            }
        }
    }
    // (3)/(4)/pad cams rotate; ISS first, then NASA Live, then pad cams.
    let mut pool = live;
    pool.sort_by_key(|(e, _)| match e.kind {
        Kind::Iss => 0,
        Kind::NasaLive => 1,
        Kind::PadCam => 2,
    });
    if pool.is_empty() {
        return Value::Null;
    }
    let (e, s) = pool[slot.rem_euclid(pool.len() as i64) as usize];
    view(e, s, "rotation", rotates_at).unwrap_or(Value::Null)
}
