//! General top-story headlines for a morning briefing, merged from configurable RSS/Atom feeds.
use crate::hub::{App, Cached, atomic, bounded, retry_after};
use chrono::{DateTime, Utc};
use quick_xml::{Reader, events::Event};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{collections::HashSet, time::Duration};

pub const MAX_FEED_BYTES: usize = 2 * 1024 * 1024;
const TITLE_CHARS: usize = 300;
const SUMMARY_CHARS: usize = 400;

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Feed {
    pub name: String,
    pub url: String,
    /// When non-empty, keep only items whose title contains one of these words or phrases
    /// (case-insensitive, whole words), e.g. to pick AI stories out of a general front page.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub keywords: Vec<String>,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct HeadlinesConfig {
    pub feeds: Vec<Feed>,
    pub max_items: usize,
    pub ttl_seconds: u64,
}

impl Default for HeadlinesConfig {
    fn default() -> Self {
        let feed = |name: &str, url: &str| Feed {
            name: name.into(),
            url: url.into(),
            keywords: vec![],
        };
        Self {
            feeds: vec![
                feed("NPR News", "https://feeds.npr.org/1001/rss.xml"),
                feed("BBC World", "https://feeds.bbci.co.uk/news/world/rss.xml"),
                feed(
                    "PBS NewsHour",
                    "https://www.pbs.org/newshour/feeds/rss/headlines",
                ),
            ],
            max_items: 10,
            ttl_seconds: 1200,
        }
    }
}

impl HeadlinesConfig {
    pub fn validate(&self) -> anyhow::Result<()> {
        anyhow::ensure!(
            self.feeds.len() <= 8
                && (1..=50).contains(&self.max_items)
                && (300..=86400).contains(&self.ttl_seconds),
            "invalid headlines bounds: at most 8 feeds, max_items 1-50, ttl_seconds 300-86400"
        );
        let mut names = HashSet::new();
        for f in &self.feeds {
            anyhow::ensure!(
                !f.name.trim().is_empty() && f.name.chars().count() <= 64 && names.insert(&f.name),
                "headline feed names must be unique, 1-64 characters"
            );
            let url = reqwest::Url::parse(&f.url)?;
            anyhow::ensure!(url.scheme() == "https", "headline feeds must use https");
            anyhow::ensure!(
                f.keywords.len() <= 100
                    && f.keywords
                        .iter()
                        .all(|k| !words(k).is_empty() && k.chars().count() <= 64),
                "feed keywords: at most 100, each 1-64 characters with a letter or digit"
            );
        }
        Ok(())
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Item {
    /// Stable 16-hex-digit id derived from the normalized URL (same story → same id).
    #[serde(default)]
    pub id: String,
    pub title: String,
    pub source: String,
    pub published_at: Option<DateTime<Utc>>,
    pub url: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
}

/// Remove markup, decode common HTML entities, collapse whitespace and bound length.
pub fn sanitize(input: &str, max_chars: usize) -> String {
    let mut text = String::with_capacity(input.len());
    let mut in_tag = false;
    for c in input.chars() {
        match c {
            '<' => in_tag = true,
            '>' if in_tag => {
                in_tag = false;
                text.push(' ');
            }
            _ if !in_tag => text.push(c),
            _ => {}
        }
    }
    let text = decode_entities(&text);
    let collapsed = text
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .filter(|c| !c.is_control())
        .collect::<String>();
    if collapsed.chars().count() <= max_chars {
        return collapsed;
    }
    let cut: String = collapsed
        .chars()
        .take(max_chars.saturating_sub(1))
        .collect();
    let cut = match cut.rfind(' ') {
        Some(i) if i > max_chars / 2 => cut[..i].to_owned(),
        _ => cut,
    };
    format!("{}…", cut.trim_end_matches([',', ';', ':', ' ']))
}

fn decode_entities(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find('&') {
        out.push_str(&rest[..i]);
        rest = &rest[i..];
        let end = rest[..rest.len().min(12)].find(';');
        let decoded = end.and_then(|e| {
            let name = &rest[1..e];
            let c = match name {
                "amp" => Some('&'),
                "lt" => Some('<'),
                "gt" => Some('>'),
                "quot" => Some('"'),
                "apos" | "#39" => Some('\''),
                "nbsp" => Some(' '),
                "ndash" => Some('–'),
                "mdash" => Some('—'),
                "lsquo" => Some('‘'),
                "rsquo" => Some('’'),
                "ldquo" => Some('“'),
                "rdquo" => Some('”'),
                "hellip" => Some('…'),
                _ => name
                    .strip_prefix("#x")
                    .or_else(|| name.strip_prefix("#X"))
                    .and_then(|h| u32::from_str_radix(h, 16).ok())
                    .or_else(|| name.strip_prefix('#').and_then(|d| d.parse().ok()))
                    .and_then(char::from_u32),
            }?;
            Some((c, e + 1))
        });
        match decoded {
            Some((c, n)) => {
                out.push(c);
                rest = &rest[n..];
            }
            None => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

fn parse_date(s: &str) -> Option<DateTime<Utc>> {
    let s = s.trim();
    DateTime::parse_from_rfc2822(s)
        .or_else(|_| DateTime::parse_from_rfc3339(s))
        .ok()
        .map(|d| d.with_timezone(&Utc))
}

fn clean_url(s: &str) -> Option<String> {
    let url = reqwest::Url::parse(s.trim()).ok()?;
    ["https", "http"]
        .contains(&url.scheme())
        .then(|| url.to_string())
}

#[derive(Default)]
struct Draft {
    title: String,
    link: String,
    guid: String,
    date: String,
    updated: String,
    summary: String,
    content: String,
}

/// Parse an RSS 2.0, RSS 1.0 or Atom document into sanitized items (unsorted, uncapped).
pub fn parse_feed(bytes: &[u8], source: &str) -> Result<Vec<Item>, String> {
    let mut reader = Reader::from_reader(bytes);
    reader.config_mut().trim_text(false);
    let mut buf = Vec::new();
    let mut items = Vec::new();
    let mut draft: Option<Draft> = None;
    let mut field: Option<&'static str> = None;
    let mut root_seen = false;
    loop {
        let event = reader
            .read_event_into(&mut buf)
            .map_err(|_| "invalid XML".to_owned())?;
        match event {
            Event::Start(ref e) | Event::Empty(ref e) => {
                let empty = matches!(event, Event::Empty(_));
                let local = e.local_name();
                let name = std::str::from_utf8(local.as_ref()).unwrap_or("");
                let prefixed = e.name().as_ref().contains(&b':');
                if !root_seen {
                    root_seen = true;
                    if !["rss", "feed", "RDF"].contains(&name) {
                        return Err("not an RSS/Atom feed".into());
                    }
                }
                if name == "item" || name == "entry" {
                    draft = Some(Draft::default());
                    continue;
                }
                let Some(d) = draft.as_mut() else { continue };
                if name == "link" && !prefixed {
                    // Atom: <link href=".." rel="alternate"/>; RSS: <link>text</link>.
                    if let Ok(Some(href)) = e.try_get_attribute("href") {
                        let rel = e
                            .try_get_attribute("rel")
                            .ok()
                            .flatten()
                            .map(|r| r.value.into_owned())
                            .unwrap_or_else(|| b"alternate".to_vec());
                        if rel == b"alternate" && d.link.is_empty() {
                            d.link = href
                                .unescape_value()
                                .map(|v| v.into_owned())
                                .unwrap_or_default();
                        }
                    }
                }
                if empty {
                    continue;
                }
                field = match (name, prefixed) {
                    ("title", false) => Some("title"),
                    ("link", false) => Some("link"),
                    ("guid", false) | ("id", false) => Some("guid"),
                    ("pubDate", false) | ("published", false) | ("date", true) => Some("date"),
                    ("updated", false) => Some("updated"),
                    ("description", false) | ("summary", false) => Some("summary"),
                    ("encoded", true) | ("content", false) => Some("content"),
                    _ => None,
                };
            }
            Event::Text(ref t) => {
                if let (Some(d), Some(f)) = (draft.as_mut(), field) {
                    let text = t.unescape().map_err(|_| "invalid XML text".to_owned())?;
                    push(d, f, &text);
                }
            }
            Event::CData(ref t) => {
                if let (Some(d), Some(f)) = (draft.as_mut(), field) {
                    push(d, f, &String::from_utf8_lossy(t.as_ref()));
                }
            }
            Event::End(ref e) => {
                let local = e.local_name();
                if (local.as_ref() == b"item" || local.as_ref() == b"entry")
                    && let Some(d) = draft.take()
                {
                    let title = sanitize(&d.title, TITLE_CHARS);
                    let link = [d.link.as_str(), d.guid.as_str()]
                        .into_iter()
                        .find_map(clean_url);
                    if let (false, Some(url)) = (title.is_empty(), link) {
                        let body = if d.summary.trim().is_empty() {
                            &d.content
                        } else {
                            &d.summary
                        };
                        let summary = sanitize(body, SUMMARY_CHARS);
                        items.push(Item {
                            id: item_id(&url),
                            title,
                            source: source.to_owned(),
                            // Atom <updated> is only a fallback for a missing <published>.
                            published_at: parse_date(&d.date).or_else(|| parse_date(&d.updated)),
                            url,
                            summary: (!summary.is_empty()).then_some(summary),
                        });
                    }
                }
                field = None;
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    if !root_seen {
        return Err("empty document".into());
    }
    Ok(items)
}

fn push(d: &mut Draft, field: &str, text: &str) {
    let target = match field {
        "title" => &mut d.title,
        "link" => &mut d.link,
        "guid" => &mut d.guid,
        "date" => &mut d.date,
        "updated" => &mut d.updated,
        "summary" => &mut d.summary,
        _ => &mut d.content,
    };
    if target.len() < 64 * 1024 {
        target.push_str(text);
    }
}

fn dedupe_key_url(url: &str) -> String {
    reqwest::Url::parse(url)
        .map(|mut u| {
            u.set_query(None);
            u.set_fragment(None);
            let host = u
                .host_str()
                .unwrap_or("")
                .trim_start_matches("www.")
                .to_owned();
            format!("{host}{}", u.path().trim_end_matches('/'))
        })
        .unwrap_or_else(|_| url.to_owned())
}

/// Stable item id: first 16 hex digits of SHA-256 over the normalized (dedupe) URL.
pub fn item_id(url: &str) -> String {
    use sha2::{Digest, Sha256};
    Sha256::digest(dedupe_key_url(url).as_bytes())
        .iter()
        .take(8)
        .map(|b| format!("{b:02x}"))
        .collect()
}

fn words(s: &str) -> Vec<String> {
    s.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(str::to_owned)
        .collect()
}

/// True when `title` contains any keyword as a whole word or contiguous word phrase.
pub fn matches_keywords(title: &str, keywords: &[String]) -> bool {
    let t = words(title);
    keywords.iter().any(|k| {
        let k = words(k);
        !k.is_empty() && t.windows(k.len()).any(|w| w == k.as_slice())
    })
}

fn dedupe_key_title(title: &str) -> String {
    title
        .to_lowercase()
        .chars()
        .filter(|c| c.is_alphanumeric())
        .collect()
}

/// Newest-first per source, deduplicated by URL and title, picked round-robin across sources so
/// one busy feed cannot crowd the briefing, then returned newest first.
pub fn merge(per_source: &[Vec<Item>], cap: usize) -> Vec<Item> {
    let mut queues: Vec<Vec<Item>> = per_source
        .iter()
        .map(|items| {
            let mut v = items.clone();
            // Oldest first, so `pop` yields the newest; undated items come out last.
            v.sort_by_key(|i| i.published_at);
            v
        })
        .collect();
    let (mut urls, mut titles) = (HashSet::new(), HashSet::new());
    let mut out = Vec::new();
    while out.len() < cap && queues.iter().any(|q| !q.is_empty()) {
        for q in queues.iter_mut() {
            if out.len() >= cap {
                break;
            }
            while let Some(item) = q.pop() {
                if urls.insert(dedupe_key_url(&item.url))
                    & titles.insert(dedupe_key_title(&item.title))
                {
                    out.push(item);
                    break;
                }
            }
        }
    }
    out.sort_by_key(|i| std::cmp::Reverse(i.published_at));
    out
}

#[derive(Clone, Default)]
struct FeedState {
    items: Vec<Item>,
    fetched_at: Option<DateTime<Utc>>,
    error: Option<String>,
    failures: u32,
    next_attempt: DateTime<Utc>,
}

fn backoff(ttl: u64, failures: u32, retry: u64) -> u64 {
    (ttl * 2u64.pow(failures.min(6))).min(21600).max(retry) + rand::random_range(0..30)
}

/// Build the cache envelope; `error` is set only when no feed currently succeeds.
fn envelope(cfg: &HeadlinesConfig, states: &[FeedState], next: DateTime<Utc>) -> Cached {
    let lists: Vec<Vec<Item>> = states.iter().map(|s| s.items.clone()).collect();
    let items = merge(&lists, cfg.max_items);
    let sources: Vec<Value> = cfg
        .feeds
        .iter()
        .zip(states)
        .map(|(f, s)| json!({"name":f.name,"ok":s.error.is_none() && s.fetched_at.is_some(),"fetched_at":s.fetched_at,"error":s.error,"items":s.items.len()}))
        .collect();
    let all_failed = !states.is_empty() && states.iter().all(|s| s.error.is_some());
    let error = if states.is_empty() {
        Some("no feeds configured".to_owned())
    } else if all_failed {
        Some(
            cfg.feeds
                .iter()
                .zip(states)
                .map(|(f, s)| format!("{}: {}", f.name, s.error.as_deref().unwrap_or("?")))
                .collect::<Vec<_>>()
                .join("; "),
        )
    } else {
        None
    };
    let fetched_at = if items.is_empty() && all_failed {
        None
    } else {
        states.iter().filter_map(|s| s.fetched_at).max()
    };
    Cached {
        data: json!({"items":items,"sources":sources}),
        fetched_at,
        next_attempt: next,
        error,
        ttl_seconds: cfg.ttl_seconds,
    }
}

async fn fetch(app: &App, feed: &Feed) -> Result<Vec<Item>, (String, u64)> {
    let (url, source) = (feed.url.as_str(), feed.name.as_str());
    let r = app
        .client
        .get(url)
        .header(
            "accept",
            "application/rss+xml, application/atom+xml, application/xml;q=0.9, text/xml;q=0.8",
        )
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
    let bytes = bounded(r, MAX_FEED_BYTES).await.map_err(|e| (e, 0))?;
    let items = parse_feed(&bytes, source).map_err(|e| (e, 0))?;
    if items.is_empty() {
        return Err(("feed had no items".into(), 0));
    }
    // A keyword filter may legitimately leave nothing (e.g. no AI stories on the front page).
    Ok(if feed.keywords.is_empty() {
        items
    } else {
        items
            .into_iter()
            .filter(|i| matches_keywords(&i.title, &feed.keywords))
            .collect()
    })
}

pub async fn poll(app: App) {
    let cfg = app.config.headlines.clone();
    poll_feeds(app, "headlines", cfg).await
}

/// Poll a feed set forever into cache key `key` (persisted as `<key>.json`, broadcast as topic
/// `key`), keeping each feed's last-good items through failures and restarts.
pub async fn poll_feeds(app: App, key: &'static str, cfg: HeadlinesConfig) {
    let path = app.config.data_dir.join(format!("{key}.json"));
    let saved = tokio::fs::read(&path)
        .await
        .ok()
        .and_then(|b| serde_json::from_slice::<Cached>(&b).ok());
    let now = Utc::now();
    // Restore each feed's last-good items so a restart during an outage keeps serving them.
    let mut states: Vec<FeedState> = cfg
        .feeds
        .iter()
        .map(|f| {
            let mut s = FeedState {
                next_attempt: now,
                ..Default::default()
            };
            if let Some(c) = &saved {
                s.items = serde_json::from_value::<Vec<Item>>(c.data["items"].clone())
                    .unwrap_or_default()
                    .into_iter()
                    .filter(|i| i.source == f.name)
                    .map(|mut i| {
                        // Caches written before item ids existed.
                        if i.id.is_empty() {
                            i.id = item_id(&i.url);
                        }
                        i
                    })
                    .collect();
                let src = c.data["sources"]
                    .as_array()
                    .and_then(|a| a.iter().find(|s| s["name"] == f.name.as_str()));
                s.fetched_at = src
                    .and_then(|s| serde_json::from_value(s["fetched_at"].clone()).ok())
                    .flatten();
                s.error = src.and_then(|s| s["error"].as_str().map(str::to_owned));
                if s.fetched_at.is_some() {
                    s.next_attempt = c.next_attempt;
                }
            }
            s
        })
        .collect();
    if let Some(c) = &saved {
        app.cache
            .write()
            .await
            .insert(key.into(), envelope(&cfg, &states, c.next_attempt));
    }
    let mut last: Option<Cached> = saved;
    loop {
        let now = Utc::now();
        for (f, s) in cfg.feeds.iter().zip(states.iter_mut()) {
            if s.next_attempt > now {
                continue;
            }
            match fetch(&app, f).await {
                Ok(items) => {
                    s.items = items;
                    s.fetched_at = Some(Utc::now());
                    s.error = None;
                    s.failures = 0;
                    s.next_attempt = Utc::now() + chrono::Duration::seconds(cfg.ttl_seconds as i64);
                }
                Err((e, retry)) => {
                    // Keep the feed's last-good items; only status and schedule change.
                    s.failures += 1;
                    s.error = Some(e);
                    s.next_attempt = Utc::now()
                        + chrono::Duration::seconds(
                            backoff(cfg.ttl_seconds, s.failures, retry) as i64
                        );
                }
            }
        }
        let next = states
            .iter()
            .map(|s| s.next_attempt)
            .min()
            .unwrap_or(Utc::now() + chrono::Duration::seconds(cfg.ttl_seconds as i64));
        let c = envelope(&cfg, &states, next);
        if atomic(&path, &serde_json::to_vec(&c).unwrap())
            .await
            .is_err()
        {
            eprintln!("cache persistence failed: {key}");
        }
        app.cache.write().await.insert(key.into(), c.clone());
        if last
            .as_ref()
            .is_none_or(|o| o.data["items"] != c.data["items"] || o.error != c.error)
        {
            let _ = app.tx.send(json!({"topic":key,"data":c.view()}));
        }
        last = Some(c);
        let wait = (next - Utc::now()).num_seconds().clamp(5, 86400) as u64;
        tokio::time::sleep(Duration::from_secs(wait)).await;
    }
}
