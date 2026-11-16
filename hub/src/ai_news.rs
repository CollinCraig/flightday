//! AI-news briefing: curated AI feeds plus keyword-filtered Hacker News (`/v1/ai/news`), and a
//! stored daily brief whose every bullet must cite an item in that cache (`/v1/ai/brief`).
use crate::headlines::{Feed, HeadlinesConfig, Item, sanitize};
use crate::hub::{App, atomic};
use axum::{
    Json,
    body::Bytes,
    extract::State,
    http::{HeaderMap, StatusCode},
};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use utoipa::ToSchema;

pub const MAX_BRIEF_BYTES: usize = 64 * 1024;
pub const MAX_BULLETS: usize = 10;
const TEXT_CHARS: usize = 400;
const SOURCE_CHARS: usize = 200;
/// A daily brief older than this is reported `stale`.
const BRIEF_STALE_HOURS: i64 = 26;

/// Whole-word / phrase title matches used to pick AI stories off the Hacker News front page.
pub const DEFAULT_HN_KEYWORDS: &[&str] = &[
    "AI",
    "A.I.",
    "AGI",
    "LLM",
    "LLMs",
    "GPT",
    "ChatGPT",
    "OpenAI",
    "Anthropic",
    "Claude",
    "Gemini",
    "DeepMind",
    "Mistral",
    "Llama",
    "Qwen",
    "DeepSeek",
    "Hugging Face",
    "HuggingFace",
    "Copilot",
    "Codex",
    "machine learning",
    "deep learning",
    "neural network",
    "neural networks",
    "transformer",
    "transformers",
    "diffusion",
    "chatbot",
    "chatbots",
    "AI agent",
    "AI agents",
    "agentic",
    "inference",
    "fine-tuning",
    "RAG",
    "MCP",
    "embeddings",
    "language model",
    "language models",
    "Stable Diffusion",
    "Midjourney",
    "Grok",
    "xAI",
    "Perplexity",
    "vibe coding",
];

#[derive(Clone, Debug, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct AiNewsConfig {
    pub feeds: Vec<Feed>,
    pub max_items: usize,
    pub ttl_seconds: u64,
}

impl Default for AiNewsConfig {
    fn default() -> Self {
        let feed = |name: &str, url: &str| Feed {
            name: name.into(),
            url: url.into(),
            keywords: vec![],
        };
        Self {
            feeds: vec![
                // anthropic.com publishes no RSS/Atom feed (every candidate path is 404); this is
                // a community feed generated hourly from anthropic.com/news.
                feed(
                    "Anthropic News",
                    "https://raw.githubusercontent.com/Olshansk/rss-feeds/main/feeds/feed_anthropic_news.xml",
                ),
                feed("OpenAI News", "https://openai.com/news/rss.xml"),
                feed("Google DeepMind", "https://deepmind.google/blog/rss.xml"),
                feed("Hugging Face", "https://huggingface.co/blog/feed.xml"),
                feed("Simon Willison", "https://simonwillison.net/atom/entries/"),
                feed("Import AI", "https://importai.substack.com/feed"),
                Feed {
                    name: "Hacker News".into(),
                    url: "https://hnrss.org/frontpage".into(),
                    keywords: DEFAULT_HN_KEYWORDS.iter().map(|s| (*s).into()).collect(),
                },
            ],
            max_items: 20,
            ttl_seconds: 1800,
        }
    }
}

impl AiNewsConfig {
    pub fn as_feeds(&self) -> HeadlinesConfig {
        HeadlinesConfig {
            feeds: self.feeds.clone(),
            max_items: self.max_items,
            ttl_seconds: self.ttl_seconds,
        }
    }
    pub fn validate(&self) -> anyhow::Result<()> {
        self.as_feeds()
            .validate()
            .map_err(|e| anyhow::anyhow!("[ai_news] {e}"))
    }
}

pub async fn poll(app: App) {
    let cfg = app.config.ai_news.as_feeds();
    crate::headlines::poll_feeds(app, "ai_news", cfg).await
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Bullet {
    pub text: String,
    pub source_title: String,
    pub url: String,
}

/// Body of `POST /v1/ai/brief`.
#[derive(Clone, Debug, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct BriefUpload {
    pub generated_at: DateTime<Utc>,
    /// Model that wrote the brief, e.g. `gpt-5.5`.
    pub model: String,
    /// Tool that ran the model, e.g. `codex-cli 0.169.0`.
    pub tool: String,
    pub bullets: Vec<Bullet>,
    /// `/v1/ai/news` item ids the brief was built from.
    pub item_ids: Vec<String>,
}

/// Stored brief, as returned by `GET /v1/ai/brief` (plus `stale`).
#[derive(Clone, Debug, Deserialize, Serialize, ToSchema)]
pub struct Brief {
    pub generated_at: DateTime<Utc>,
    pub received_at: DateTime<Utc>,
    pub model: String,
    pub tool: String,
    /// Collector host whose token posted it.
    pub posted_by: String,
    pub bullets: Vec<Bullet>,
    pub item_ids: Vec<String>,
}

fn bounded_text(field: &str, s: &str, max: usize) -> Result<String, String> {
    check(
        s.chars().count() <= max * 2,
        format!("{field}: longer than {max} characters"),
    )?;
    let clean = sanitize(s, max);
    check(!clean.is_empty(), format!("{field}: empty"))?;
    Ok(clean)
}

fn check(ok: bool, msg: String) -> Result<(), String> {
    if ok { Ok(()) } else { Err(msg) }
}

/// Check an upload against the AI-news items currently served; returns the sanitized brief.
pub fn validate(
    up: &BriefUpload,
    items: &[Item],
    posted_by: &str,
    now: DateTime<Utc>,
) -> Result<Brief, String> {
    check(
        !items.is_empty(),
        "ai news cache is empty; no URL can be cited".into(),
    )?;
    check(
        (1..=MAX_BULLETS).contains(&up.bullets.len()),
        format!("bullets: need 1-{MAX_BULLETS}"),
    )?;
    check(
        (1..=50).contains(&up.item_ids.len()),
        "item_ids: need 1-50".into(),
    )?;
    check(
        up.generated_at <= now + chrono::Duration::minutes(5)
            && up.generated_at >= now - chrono::Duration::hours(48),
        "generated_at: must be within the last 48 hours and not in the future".into(),
    )?;
    let by_url: HashMap<&str, &Item> = items.iter().map(|i| (i.url.as_str(), i)).collect();
    let ids: HashSet<&str> = items.iter().map(|i| i.id.as_str()).collect();
    let mut seen = HashSet::new();
    for (n, id) in up.item_ids.iter().enumerate() {
        check(
            ids.contains(id.as_str()),
            format!("item_ids[{n}]: {id:?} is not in the current /v1/ai/news cache"),
        )?;
        check(
            seen.insert(id.as_str()),
            format!("item_ids[{n}]: duplicate"),
        )?;
    }
    let mut bullets = Vec::with_capacity(up.bullets.len());
    for (n, b) in up.bullets.iter().enumerate() {
        let Some(item) = by_url.get(b.url.as_str()) else {
            return Err(format!(
                "bullets[{n}].url: not present in the current /v1/ai/news cache"
            ));
        };
        check(
            seen.contains(item.id.as_str()),
            format!(
                "bullets[{n}].url: its item id {} is not listed in item_ids",
                item.id
            ),
        )?;
        bullets.push(Bullet {
            text: bounded_text(&format!("bullets[{n}].text"), &b.text, TEXT_CHARS)?,
            source_title: bounded_text(
                &format!("bullets[{n}].source_title"),
                &b.source_title,
                SOURCE_CHARS,
            )?,
            url: item.url.clone(),
        });
    }
    Ok(Brief {
        generated_at: up.generated_at,
        received_at: now,
        model: bounded_text("model", &up.model, 64)?,
        tool: bounded_text("tool", &up.tool, 64)?,
        posted_by: posted_by.to_owned(),
        bullets,
        item_ids: up.item_ids.clone(),
    })
}

pub fn brief_view(b: &Brief, now: DateTime<Utc>) -> Value {
    let mut v = serde_json::to_value(b).unwrap();
    v["stale"] = json!(now - b.generated_at > chrono::Duration::hours(BRIEF_STALE_HOURS));
    v
}

pub fn load_brief(data_dir: &std::path::Path) -> anyhow::Result<Option<Brief>> {
    match std::fs::read(data_dir.join("ai_brief.json")) {
        Ok(b) => Ok(Some(serde_json::from_slice(&b)?)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.into()),
    }
}

fn err(status: StatusCode, error: &str, detail: impl Into<String>) -> (StatusCode, Json<Value>) {
    (status, Json(json!({"error":error,"detail":detail.into()})))
}

#[utoipa::path(get,path="/v1/ai/news",responses((status=200,body=crate::hub::Cached,description="Same envelope and item shape as /v1/headlines"),(status=503,description="Cache warming")))]
pub async fn get_news(State(a): State<App>) -> (StatusCode, Json<Value>) {
    match a.cache.read().await.get("ai_news") {
        Some(c) => (
            if c.fetched_at.is_some() {
                StatusCode::OK
            } else {
                StatusCode::SERVICE_UNAVAILABLE
            },
            Json(c.view()),
        ),
        None => (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({"error":"warming cache","stale":true})),
        ),
    }
}

#[utoipa::path(get,path="/v1/ai/brief",responses((status=200,body=Brief,description="Latest brief plus `stale` (older than 26 h)"),(status=404,description="No brief stored yet")))]
pub async fn get_brief(State(a): State<App>) -> (StatusCode, Json<Value>) {
    match a.ai_brief.read().await.as_ref() {
        Some(b) => (StatusCode::OK, Json(brief_view(b, Utc::now()))),
        None => err(StatusCode::NOT_FOUND, "no_brief", "no AI brief stored yet"),
    }
}

#[utoipa::path(post,path="/v1/ai/brief",request_body=BriefUpload,responses((status=200,body=Brief),(status=400,description="Malformed JSON"),(status=401,description="Invalid collector token"),(status=413,description="Body over 64 KiB"),(status=422,description="Invalid brief, e.g. a bullet cites a URL not in the current /v1/ai/news cache: {error, detail}"),(status=507,description="Storage failure")),security(("host_token"=[])))]
pub async fn post_brief(
    State(a): State<App>,
    headers: HeaderMap,
    body: Bytes,
) -> (StatusCode, Json<Value>) {
    // Authenticate before parsing.
    let Some(host) = a.collector_host(&headers) else {
        return err(
            StatusCode::UNAUTHORIZED,
            "unauthorized",
            "a valid collector bearer token is required",
        );
    };
    let up: BriefUpload = match serde_json::from_slice::<Value>(&body) {
        Err(e) => return err(StatusCode::BAD_REQUEST, "invalid_json", e.to_string()),
        Ok(v) => match serde_path_to_error::deserialize(v) {
            Ok(u) => u,
            Err(e) => {
                return err(
                    StatusCode::UNPROCESSABLE_ENTITY,
                    "invalid_brief",
                    format!("{}: {}", e.path(), e.inner()),
                );
            }
        },
    };
    let items: Vec<Item> = a
        .cache
        .read()
        .await
        .get("ai_news")
        .and_then(|c| serde_json::from_value(c.data["items"].clone()).ok())
        .unwrap_or_default();
    let brief = match validate(&up, &items, &host, Utc::now()) {
        Ok(b) => b,
        Err(detail) => {
            eprintln!("AI brief rejected (host {host}): {detail}");
            return err(StatusCode::UNPROCESSABLE_ENTITY, "invalid_brief", detail);
        }
    };
    let mut slot = a.ai_brief.write().await;
    if atomic(
        &a.config.data_dir.join("ai_brief.json"),
        &serde_json::to_vec(&brief).unwrap(),
    )
    .await
    .is_err()
    {
        return err(
            StatusCode::INSUFFICIENT_STORAGE,
            "storage_failure",
            "could not persist brief",
        );
    }
    let view = brief_view(&brief, Utc::now());
    *slot = Some(brief);
    drop(slot);
    let _ = a.tx.send(json!({"topic":"ai_brief","data":view}));
    (StatusCode::OK, Json(view))
}
