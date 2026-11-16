use crate::usage::{Merged, Report};
use axum::{
    Json, Router,
    extract::{DefaultBodyLimit, Path, Query, State, WebSocketUpgrade, ws::Message},
    http::{HeaderMap, StatusCode},
    response::IntoResponse,
    routing::get,
};
use chrono::{DateTime, Utc};
use futures_util::StreamExt;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, path::PathBuf, sync::Arc, time::Duration};
use subtle::ConstantTimeEq;
use tokio::sync::{Mutex, RwLock, broadcast};
use utoipa::{OpenApi, ToSchema};
#[derive(Clone, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    pub agent: Option<crate::agent::Config>,
    pub home: Option<crate::home::Home>,
    pub viewing: crate::viewing::Config,
    pub orion_horizons_id: Option<String>,
    pub orion_active_until: Option<DateTime<Utc>>,
    pub bind: String,
    pub data_dir: PathBuf,
    pub ll_base: String,
    pub weatherkit: crate::weatherkit::Config,
    pub comfort_timezone: Option<String>,
    pub timezone: String,
    pub rotation_seconds: u64,
    pub launch_hours: i64,
    pub media_cap_mb: u64,
    pub theme: String,
    pub ha_url: Option<String>,
    pub calendars: Vec<String>,
    pub collector_tokens_file: Option<PathBuf>,
    pub allowed_origins: Vec<String>,
    pub headlines: crate::headlines::HeadlinesConfig,
    pub ai_news: crate::ai_news::AiNewsConfig,
    pub streams: crate::streams::StreamsConfig,
}
impl Default for Config {
    fn default() -> Self {
        Self {
            agent: None,
            home: None,
            viewing: Default::default(),
            orion_horizons_id: None,
            orion_active_until: None,
            bind: "127.0.0.1:8787".into(),
            data_dir: "data".into(),
            ll_base: "https://ll.thespacedevs.com/2.3.0".into(),
            weatherkit: Default::default(),
            comfort_timezone: None,
            timezone: "UTC".into(),
            rotation_seconds: 300,
            launch_hours: 6,
            media_cap_mb: 256,
            theme: "tokyo-night".into(),
            ha_url: None,
            calendars: vec![],
            collector_tokens_file: None,
            allowed_origins: vec![],
            headlines: Default::default(),
            ai_news: Default::default(),
            streams: Default::default(),
        }
    }
}
impl Config {
    pub fn load(path: Option<PathBuf>) -> anyhow::Result<Self> {
        let mut c: Self = if let Some(p) = path {
            toml::from_str(&std::fs::read_to_string(p)?)?
        } else {
            Self::default()
        };
        if let Ok(s) = std::env::var("WALLHUB_BIND") {
            c.bind = s
        }
        if let Ok(s) = std::env::var("WALLHUB_DATA_DIR") {
            c.data_dir = s.into()
        }
        if let Ok(s) = std::env::var("WALLHUB_LL_BASE") {
            c.ll_base = s
        }
        if let Ok(s) = std::env::var("WALLHUB_TIMEZONE") {
            c.timezone = s
        }
        if let Ok(s) = std::env::var("WALLHUB_HA_URL") {
            c.ha_url = Some(s)
        }
        if let Ok(s) = std::env::var("WALLHUB_COLLECTOR_TOKENS_FILE") {
            c.collector_tokens_file = Some(s.into())
        }
        if let Ok(s) = std::env::var("WALLHUB_COMFORT_TIMEZONE") {
            c.comfort_timezone = Some(s);
        }
        if let Some(tz) = &c.comfort_timezone {
            tz.parse::<chrono_tz::Tz>()?;
        }
        if let Some(p) = std::env::var_os("WEATHERKIT_KEY_FILE") {
            c.weatherkit.key_file = Some(p.into());
        }
        c.timezone.parse::<chrono_tz::Tz>()?;
        anyhow::ensure!(
            c.rotation_seconds >= 10
                && c.media_cap_mb <= 4096
                && c.launch_hours > 0
                && c.calendars.len() <= 16,
            "invalid configuration bounds"
        );
        c.viewing.validate()?;
        c.headlines.validate()?;
        c.ai_news.validate()?;
        c.streams.validate()?;
        Ok(c)
    }
}
pub fn secret(name: &str) -> anyhow::Result<Option<String>> {
    if let Ok(p) = std::env::var(format!("{name}_FILE")) {
        return Ok(Some(std::fs::read_to_string(p)?.trim().into()));
    }
    Ok(std::env::var(name).ok())
}
#[derive(Clone, Serialize, Deserialize, ToSchema)]
pub struct Cached {
    pub data: Value,
    pub fetched_at: Option<DateTime<Utc>>,
    pub next_attempt: DateTime<Utc>,
    pub error: Option<String>,
    pub ttl_seconds: u64,
}
impl Cached {
    pub fn view(&self) -> Value {
        let mut v = serde_json::to_value(self).unwrap();
        v["stale"] = json!(
            self.error.is_some()
                || self
                    .fetched_at
                    .is_none_or(|t| (Utc::now() - t).num_seconds() > self.ttl_seconds as i64)
        );
        v
    }
}
#[derive(Clone)]
pub struct App {
    pub agent: Option<crate::agent::service::Shared>,
    pub viewing_plans: Arc<Mutex<Vec<crate::viewing::Stored>>>,
    pub prefs: Arc<Mutex<crate::prefs::Prefs>>,
    pub seen: Arc<Mutex<crate::screens_seen::Store>>,
    pub featured: Arc<RwLock<Value>>,
    pub(crate) prefs_token: Option<String>,
    pub config: Config,
    pub home: Arc<RwLock<Option<crate::home::Home>>>,
    pub iss_overhead: Arc<RwLock<Value>>,
    pub cache: Arc<RwLock<BTreeMap<String, Cached>>>,
    pub reports: Arc<Mutex<BTreeMap<String, Report>>>,
    pub scene: Arc<RwLock<Value>>,
    pub tx: broadcast::Sender<Value>,
    pub client: reqwest::Client,
    pub ai_brief: Arc<RwLock<Option<crate::ai_news::Brief>>>,
    /// Opt-in sleep summaries; never exposed without the preferences token.
    pub sleep: Arc<Mutex<crate::sleep::Store>>,
    pub nowcast: Arc<RwLock<crate::weatherkit::State>>,
    tokens: Arc<BTreeMap<String, String>>,
    media_lock: Arc<Mutex<()>>,
    ll_budget: Arc<Mutex<()>>,
}
impl App {
    pub async fn new(config: Config) -> anyhow::Result<Self> {
        tokio::fs::create_dir_all(config.data_dir.join("media")).await?;
        let tokens: BTreeMap<String, String> = if let Some(p) = &config.collector_tokens_file {
            serde_json::from_slice(&tokio::fs::read(p).await?)?
        } else {
            BTreeMap::new()
        };
        anyhow::ensure!(
            tokens.values().all(|s| s.len() >= 32),
            "collector tokens must have at least 32 characters"
        );
        let reports = match tokio::fs::read(config.data_dir.join("usage.json")).await {
            Ok(b) => serde_json::from_slice(&b)?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => BTreeMap::new(),
            Err(e) => return Err(e.into()),
        };
        let prefs = match tokio::fs::read(config.data_dir.join("prefs.json")).await {
            Ok(b) => serde_json::from_slice(&b)?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => crate::prefs::Prefs::default(),
            Err(e) => return Err(e.into()),
        };
        let prefs_token = secret("WALLHUB_PREFS_TOKEN")?.or_else(|| {
            std::fs::read_to_string(config.data_dir.join("prefs-token"))
                .ok()
                .map(|s| s.trim().into())
        });
        anyhow::ensure!(
            prefs_token.as_ref().is_none_or(|t| t.len() >= 32),
            "prefs token must be at least 32 characters"
        );
        let ai_brief = crate::ai_news::load_brief(&config.data_dir)?;
        let mut sleep = crate::sleep::load(&config.data_dir).await;
        crate::sleep::prune(&mut sleep, Utc::now());
        let (tx, _) = broadcast::channel(64);
        let nowcast = crate::weatherkit::load(&config.data_dir).await;
        Ok(Self {
            agent: None,
            viewing_plans: Arc::new(Mutex::new(crate::viewing::load(&config.data_dir)?)),
            seen: Arc::new(Mutex::new(
                crate::screens_seen::load(&config.data_dir).await?,
            )),
            prefs: Arc::new(Mutex::new(prefs)),
            featured: Arc::new(RwLock::new(json!({"selected":null}))),
            prefs_token,
            home: Arc::new(RwLock::new(config.home.clone().filter(|h| h.valid()))),
            iss_overhead: Arc::new(RwLock::new(json!({"available":false}))),
            config,
            cache: Arc::new(RwLock::new(BTreeMap::new())),
            reports: Arc::new(Mutex::new(reports)),
            scene: Arc::new(RwLock::new(json!({"item":null,"reason":"starting"}))),
            tx,
            client: reqwest::Client::builder()
                .timeout(Duration::from_secs(25))
                .redirect(reqwest::redirect::Policy::none())
                .user_agent("omarchy-wall/0.1 (+cached dashboard)")
                .build()?,
            ai_brief: Arc::new(RwLock::new(ai_brief)),
            sleep: Arc::new(Mutex::new(sleep)),
            nowcast: Arc::new(RwLock::new(nowcast)),
            tokens: Arc::new(tokens),
            media_lock: Arc::new(Mutex::new(())),
            ll_budget: Arc::new(Mutex::new(())),
        })
    }
    /// Constant-time check of a presented preferences token; always false when no token is configured.
    pub(crate) fn prefs_token_matches(&self, actual: &str) -> bool {
        self.prefs_token.as_ref().is_some_and(|expected| {
            bool::from(
                Sha256::digest(actual.as_bytes()).ct_eq(&Sha256::digest(expected.as_bytes())),
            )
        })
    }
    /// True when the request carries `Authorization: Bearer <preferences token>`.
    pub(crate) fn prefs_authorized(&self, headers: &HeaderMap) -> bool {
        headers
            .get("authorization")
            .and_then(|s| s.to_str().ok())
            .and_then(|s| s.strip_prefix("Bearer "))
            .is_some_and(|t| self.prefs_token_matches(t))
    }
    /// Collector host whose bearer token matches (constant-time), if any.
    pub(crate) fn collector_host(&self, headers: &HeaderMap) -> Option<String> {
        let actual = headers
            .get("authorization")
            .and_then(|s| s.to_str().ok())
            .and_then(|s| s.strip_prefix("Bearer "))
            .unwrap_or("");
        let actual_hash = Sha256::digest(actual.as_bytes());
        self.tokens
            .iter()
            .filter(|(_, expected)| {
                bool::from(actual_hash.ct_eq(&Sha256::digest(expected.as_bytes())))
            })
            .map(|(host, _)| host.clone())
            .next()
    }
    pub fn start(&self) -> anyhow::Result<()> {
        if self.config.home.as_ref().is_some_and(|h| !h.valid()) {
            eprintln!("Home override unset or invalid; location features disabled");
        }
        tokio::spawn(crate::orbits::ingest(self.clone()));
        tokio::spawn(crate::deep_space::poll(self.clone()));
        let ll = self.config.ll_base.trim_end_matches('/');
        tokio::spawn(crate::apod::poll(self.clone()));
        tokio::spawn(crate::headlines::poll(self.clone()));
        tokio::spawn(crate::weatherkit::poll(self.clone()));
        tokio::spawn(crate::ai_news::poll(self.clone()));
        tokio::spawn(crate::sleep::expire_loop(self.clone()));
        if self.config.streams.enabled {
            tokio::spawn(crate::streams::poll(self.clone()));
        }
        let feeds = vec![
            (
                "launches",
                format!("{ll}/launches/upcoming/?limit=10&mode=detailed"),
                1800,
            ),
            (
                "previous",
                format!("{ll}/launches/previous/?limit=5&mode=detailed"),
                3600,
            ),
            ("events", format!("{ll}/events/upcoming/?limit=12"), 1800),
            (
                "astronauts",
                format!("{ll}/astronauts/?in_space=true&limit=100"),
                21600,
            ),
            ("programs", format!("{ll}/programs/?limit=100"), 86400),
            (
                "news",
                "https://api.spaceflightnewsapi.net/v4/articles/?limit=14".into(),
                900,
            ),
            (
                "iss",
                "https://api.wheretheiss.at/v1/satellites/25544".into(),
                10,
            ),
            (
                "images",
                "https://images-api.nasa.gov/search?q=earth%20orbit&media_type=image&page_size=20"
                    .into(),
                86400,
            ),
        ];
        for (key, url, ttl) in feeds {
            let a = self.clone();
            tokio::spawn(async move { a.poll(key.into(), url, ttl, None).await });
        }
        if let Some(url) = &self.config.ha_url {
            let token = secret("HA_TOKEN")?
                .ok_or_else(|| anyhow::anyhow!("HA_TOKEN or HA_TOKEN_FILE required"))?;
            let a = self.clone();
            let url = url.trim_end_matches('/').to_owned();
            let location_app = self.clone();
            let location_url = format!("{url}/api/config");
            let location_token = token.clone();
            tokio::spawn(async move {
                loop {
                    location_app
                        .refresh_home(&location_url, &location_token)
                        .await;
                    tokio::time::sleep(Duration::from_secs(21600)).await;
                }
            });
            let states = format!("{url}/api/states");
            let t = token.clone();
            tokio::spawn(async move { a.poll("ha".into(), states, 60, Some(t)).await });
            for (i, id) in self.config.calendars.iter().enumerate() {
                anyhow::ensure!(
                    id.starts_with("calendar.")
                        && id
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b"_.".contains(&b)),
                    "invalid calendar entity"
                );
                let a = self.clone();
                let url = format!("{url}/api/calendars/{id}");
                let t = token.clone();
                tokio::spawn(
                    async move { a.poll(format!("calendar_{i}"), url, 300, Some(t)).await },
                );
            }
        }
        let a = self.clone();
        tokio::spawn(async move {
            let mut recent = Vec::new();
            let mut last = chrono::DateTime::<Utc>::MIN_UTC;
            let mut last_focus = Value::Null;
            let mut last_featured = Value::Null;
            loop {
                let now = Utc::now();
                let cache = a.cache.read().await;
                let mut prefs = a.prefs.lock().await;
                let mut expired = prefs.clone();
                if crate::prefs::expire(&mut expired, &cache, now)
                    && atomic(
                        &a.config.data_dir.join("prefs.json"),
                        &serde_json::to_vec(&expired).unwrap(),
                    )
                    .await
                    .is_ok()
                {
                    *prefs = expired;
                    let _ = a.tx.send(json!({"topic":"prefs","data":*prefs}));
                }
                let home = a.home.read().await.clone();
                let featured = crate::prefs::featured_with_home(
                    &prefs,
                    &cache,
                    now,
                    a.config.launch_hours,
                    home.as_ref(),
                );
                if featured != last_featured {
                    *a.featured.write().await = featured.clone();
                    let _ = a.tx.send(json!({"topic":"featured","data":featured}));
                    last_featured = featured.clone();
                }
                drop(prefs);
                let mut director_cache = cache.clone();
                for (key, kind) in [("launches", "launch"), ("events", "event")] {
                    if let Some(c) = director_cache.get_mut(key) {
                        c.data["results"] = if featured["selected"]["kind"] == kind {
                            json!([featured["selected"]["data"].clone()])
                        } else {
                            json!([])
                        };
                    }
                }
                let mut candidate = crate::director::scene_with_home(
                    &director_cache,
                    now,
                    a.config.timezone.parse().unwrap(),
                    a.config.launch_hours,
                    &recent,
                    &a.config.theme,
                    home.as_ref(),
                );
                candidate["stream"] = if a.config.streams.enabled {
                    crate::streams::pick(&cache, now, &a.config.streams)
                } else {
                    Value::Null
                };
                drop(cache);
                if let Some(src) = featured["selected"]["data"]["image"]["image_url"].as_str() {
                    let data = &featured["selected"]["data"];
                    let kind = featured["selected"]["kind"].as_str().unwrap_or("launch");
                    let net = data[if kind == "launch" { "net" } else { "date" }].clone();
                    let near = net
                        .as_str()
                        .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                        .is_some_and(|t| {
                            t.with_timezone(&Utc) - now
                                <= chrono::Duration::hours(a.config.launch_hours)
                        });
                    if featured["reason"] == "pinned" || featured["reason"] == "live" || near {
                        candidate["item"] = json!({"id":featured["selected"]["id"],"source":kind,"src":src,"title":data["name"],"credit":data["image"]["credit"],"net":net,"live":data["webcast_live"],"webcasts":data["vid_urls"],"status":data["status"]});
                        candidate["reason"] = featured["reason"].clone();
                        candidate["pinned"] = json!(true);
                    }
                }
                let focus = if candidate["pinned"] == true {
                    json!({"item":candidate["item"],"reason":candidate["reason"]})
                } else {
                    Value::Null
                };
                if (now - last).num_seconds() >= a.config.rotation_seconds as i64
                    || focus != last_focus
                {
                    let mut scene = candidate;
                    let src = scene["item"]["src"].as_str().map(str::to_owned);
                    if let Some(src) = src
                        && src.starts_with("https://")
                        && let Ok(path) = a.cache_media(&src).await
                    {
                        scene["item"]["cached_src"] = json!(path)
                    }
                    if let Some(id) = scene["item"]["id"].as_str() {
                        recent.push(id.into());
                        if recent.len() > 5 {
                            recent.remove(0);
                        }
                    }
                    scene["next_rotation_at"] =
                        json!(now + chrono::Duration::seconds(a.config.rotation_seconds as i64));
                    *a.scene.write().await = scene.clone();
                    let _ = a.tx.send(json!({"topic":"background","data":scene}));
                    last = now;
                    last_focus = focus;
                } else if a.scene.read().await["stream"] != candidate["stream"] {
                    // Stream changes are broadcast without rotating the background image.
                    let mut scene = a.scene.write().await;
                    scene["stream"] = candidate["stream"].clone();
                    let _ = a.tx.send(json!({"topic":"background","data":*scene}));
                }
                tokio::time::sleep(Duration::from_secs(5)).await;
            }
        });
        Ok(())
    }
    pub async fn refresh_home(&self, url: &str, token: &str) {
        let result = async {
            let response = self.client.get(url).bearer_auth(token).send().await.ok()?;
            if !response.status().is_success() {
                return None;
            }
            let bytes = bounded(response, 65536).await.ok()?;
            serde_json::from_slice::<Value>(&bytes).ok()
        }
        .await;
        let discovered = result.as_ref().and_then(crate::home::Home::from_ha);
        if discovered.is_none() {
            eprintln!("Home Assistant location unavailable or unset; no coordinates logged");
        }
        *self.home.write().await = match &self.config.home {
            Some(h) => h.valid().then_some(h.clone()),
            None => discovered,
        };
    }
    /// Durable rolling-hour budget shared by every Launch Library feed. Fail closed.
    async fn reserve_ll(&self) -> bool {
        let _guard = self.ll_budget.lock().await;
        let path = self.config.data_dir.join("ll-budget.json");
        let mut attempts: Vec<DateTime<Utc>> = match tokio::fs::read(&path).await {
            Ok(b) => match serde_json::from_slice(&b) {
                Ok(v) => v,
                Err(_) => return false,
            },
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => vec![],
            Err(_) => return false,
        };
        let now = Utc::now();
        attempts.retain(|t| *t > now - chrono::Duration::hours(1));
        if attempts.len() >= 15 {
            return false;
        }
        attempts.push(now);
        atomic(&path, &serde_json::to_vec(&attempts).unwrap())
            .await
            .is_ok()
    }
    pub async fn comfort_tz(&self) -> chrono_tz::Tz {
        self.config
            .comfort_timezone
            .as_deref()
            .and_then(|s| s.parse().ok())
            .or_else(|| {
                self.home.try_read().ok().and_then(|h| {
                    h.as_ref()
                        .and_then(|h| h.time_zone.as_deref().and_then(|s| s.parse().ok()))
                })
            })
            .unwrap_or_else(crate::trigger::system_tz)
    }
    async fn poll(&self, key: String, url: String, ttl: u64, token: Option<String>) {
        let path = self.config.data_dir.join(format!("{key}.json"));
        let mut old = tokio::fs::read(&path)
            .await
            .ok()
            .and_then(|b| serde_json::from_slice::<Cached>(&b).ok());
        if let Some(c) = &old {
            self.cache.write().await.insert(key.clone(), c.clone());
            let wait = (c.next_attempt - Utc::now()).num_seconds().max(0) as u64;
            tokio::time::sleep(Duration::from_secs(wait)).await;
        }
        let mut failures = 0u32;
        loop {
            if matches!(
                key.as_str(),
                "launches" | "previous" | "events" | "astronauts" | "programs"
            ) {
                loop {
                    if self.reserve_ll().await {
                        break;
                    }
                    tokio::time::sleep(Duration::from_secs(30)).await;
                }
            }
            let mut req = self.client.get(&url);
            if let Some(t) = &token {
                req = req.bearer_auth(t)
            }
            if key.starts_with("calendar_") {
                req = req.query(&[
                    ("start", Utc::now().to_rfc3339()),
                    ("end", (Utc::now() + chrono::Duration::days(1)).to_rfc3339()),
                ]);
            }
            let response = req.send().await;
            let mut retry = 0;
            let result = match response {
                Ok(r) => {
                    retry = r
                        .headers()
                        .get("retry-after")
                        .and_then(|s| s.to_str().ok())
                        .map(retry_after)
                        .unwrap_or(0);
                    if r.status().is_success() {
                        bounded(r, 4 * 1024 * 1024).await.and_then(|b| {
                            serde_json::from_slice::<Value>(&b)
                                .map_err(|_| "invalid JSON".to_owned())
                        })
                    } else {
                        Err(format!("HTTP {}", r.status().as_u16()))
                    }
                }
                Err(_) => Err("network error".into()),
            };
            let now = Utc::now();
            let c = match result {
                Ok(data) => {
                    failures = 0;
                    Cached {
                        data,
                        fetched_at: Some(now),
                        next_attempt: now + chrono::Duration::seconds(ttl as i64),
                        error: None,
                        ttl_seconds: ttl,
                    }
                }
                Err(error) => {
                    failures = (failures + 1).min(10);
                    let delay = (ttl.max(30) * 2u64.pow(failures)).min(86400).max(retry)
                        + rand::random_range(0..30);
                    Cached {
                        data: old.as_ref().map(|c| c.data.clone()).unwrap_or(Value::Null),
                        fetched_at: old.as_ref().and_then(|c| c.fetched_at),
                        next_attempt: now
                            + chrono::Duration::seconds(delay.min(i64::MAX as u64) as i64),
                        error: Some(error),
                        ttl_seconds: ttl,
                    }
                }
            };
            let changed = old
                .as_ref()
                .is_none_or(|o| o.data != c.data || o.error != c.error);
            if atomic(&path, &serde_json::to_vec(&c).unwrap())
                .await
                .is_err()
            {
                eprintln!("cache persistence failed: {key}")
            }
            self.cache.write().await.insert(key.clone(), c.clone());
            if key == "iss" {
                let next = self
                    .home
                    .read()
                    .await
                    .as_ref()
                    .and_then(|h| {
                        if c.error.is_none() {
                            h.iss(&c.data, now)
                        } else {
                            None
                        }
                    })
                    .unwrap_or(json!({"available":false}));
                let mut old_overhead = self.iss_overhead.write().await;
                if next["overhead"] == true && old_overhead["overhead"] != true {
                    let _ = self.tx.send(json!({"topic":"iss_overhead","data":next}));
                }
                *old_overhead = next;
            }
            if changed && !key.starts_with("calendar_") && key != "ha" {
                let _ = self.tx.send(json!({"topic":key,"data":crate::launch_rank::source_view(&key,&c,self.home.read().await.as_ref())}));
            }
            let delay = (c.next_attempt - Utc::now()).num_seconds().max(1) as u64;
            old = Some(c);
            tokio::time::sleep(Duration::from_secs(delay)).await;
        }
    }
    async fn cache_media(&self, url: &str) -> anyhow::Result<String> {
        let _guard = self.media_lock.lock().await;
        let parsed = reqwest::Url::parse(url)?;
        let host = parsed.host_str().unwrap_or("");
        anyhow::ensure!(
            parsed.scheme() == "https"
                && (host.ends_with(".nasa.gov")
                    || host == "nasa.gov"
                    || host == "thespacedevs.com"
                    || host.ends_with(".thespacedevs.com")
                    || host == "thespacedevs-dev.nyc3.digitaloceanspaces.com"
                    || host == "thespacedevs-prod.nyc3.digitaloceanspaces.com"),
            "media host not allowed"
        );
        let ext = if parsed.path().to_lowercase().ends_with(".png") {
            "png"
        } else if parsed.path().to_lowercase().ends_with(".webp") {
            "webp"
        } else {
            "jpg"
        };
        let id = format!("{:x}.{ext}", Sha256::digest(url.as_bytes()));
        let dir = self.config.data_dir.join("media");
        let path = dir.join(&id);
        if path.exists() {
            return Ok(format!("/media/{id}"));
        }
        let response = self.client.get(url).send().await?;
        anyhow::ensure!(response.status().is_success(), "media unavailable");
        let mime = response
            .headers()
            .get("content-type")
            .and_then(|v| v.to_str().ok())
            .unwrap_or("");
        anyhow::ensure!(
            ["image/jpeg", "image/png", "image/webp"]
                .iter()
                .any(|m| mime.starts_with(m)),
            "unsupported image"
        );
        let bytes = bounded(response, 16 * 1024 * 1024)
            .await
            .map_err(anyhow::Error::msg)?;
        let cap = self.config.media_cap_mb * 1024 * 1024;
        anyhow::ensure!(bytes.len() as u64 <= cap, "media cap");
        let mut entries = tokio::fs::read_dir(&dir).await?;
        let mut files = Vec::new();
        let mut size = 0;
        while let Some(e) = entries.next_entry().await? {
            let m = e.metadata().await?;
            if m.is_file() {
                size += m.len();
                files.push((m.modified()?, e.path(), m.len()));
            }
        }
        files.sort();
        for (_, p, n) in files {
            if size + bytes.len() as u64 <= cap {
                break;
            }
            tokio::fs::remove_file(p).await?;
            size -= n;
        }
        atomic(&path, &bytes).await?;
        Ok(format!("/media/{id}"))
    }
}
pub fn retry_after(s: &str) -> u64 {
    s.parse()
        .unwrap_or_else(|_| {
            httpdate::parse_http_date(s)
                .ok()
                .and_then(|d| d.duration_since(std::time::SystemTime::now()).ok())
                .map(|d| d.as_secs())
                .unwrap_or(0)
        })
        .min(604800)
}
pub(crate) async fn bounded(r: reqwest::Response, limit: usize) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    let mut stream = r.bytes_stream();
    while let Some(chunk) = stream.next().await {
        let chunk = chunk.map_err(|_| "body read failed")?;
        if out.len() + chunk.len() > limit {
            return Err("body too large".into());
        }
        out.extend_from_slice(&chunk)
    }
    Ok(out)
}
pub(crate) async fn atomic(path: &std::path::Path, bytes: &[u8]) -> std::io::Result<()> {
    let temp = path.with_extension("tmp");
    use tokio::io::AsyncWriteExt;
    let mut file = tokio::fs::File::create(&temp).await?;
    file.write_all(bytes).await?;
    file.sync_all().await?;
    drop(file);
    tokio::fs::rename(temp, path).await
}
#[utoipa::path(get,path="/v1/{topic}",params(("topic"=String,Path,description="launches, previous, events, astronauts, programs, missions, iss, news, headlines, apod, images")),responses((status=200,body=Cached),(status=503,description="Cache warming")))]
async fn topic(State(a): State<App>, Path(topic): Path<String>) -> (StatusCode, Json<Value>) {
    let cache = a.cache.read().await;
    if topic == "missions" {
        return (
            StatusCode::OK,
            Json(
                json!({"events":cache.get("events").map(Cached::view),"astronauts":cache.get("astronauts").map(Cached::view),"programs":cache.get("programs").map(Cached::view)}),
            ),
        );
    }
    if ![
        "launches",
        "previous",
        "events",
        "astronauts",
        "programs",
        "iss",
        "news",
        "headlines",
        "apod",
        "images",
    ]
    .contains(&topic.as_str())
    {
        return (
            StatusCode::NOT_FOUND,
            Json(json!({"error":"unknown topic"})),
        );
    }
    match cache.get(&topic) {
        Some(c) => (
            if c.fetched_at.is_some() {
                StatusCode::OK
            } else {
                StatusCode::SERVICE_UNAVAILABLE
            },
            Json(crate::launch_rank::source_view(
                &topic,
                c,
                a.home.read().await.as_ref(),
            )),
        ),
        None => (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({"error":"warming cache","stale":true})),
        ),
    }
}
#[utoipa::path(get,path="/v1/background/now",responses((status=200,body=Value)))]
async fn background(State(a): State<App>) -> Json<Value> {
    Json(a.scene.read().await.clone())
}
#[utoipa::path(get,path="/v1/usage",responses((status=200,body=Merged)))]
async fn usage(State(a): State<App>) -> Json<Merged> {
    Json(Merged {
        schema: "omarchy-wall.usage/1".into(),
        generated_at: Utc::now(),
        hosts: a.reports.lock().await.values().cloned().collect(),
    })
}
#[utoipa::path(get,path="/v1/iss/overhead",responses((status=200,body=Value)))]
async fn iss_overhead(State(a): State<App>) -> Json<Value> {
    let cache = a.cache.read().await;
    Json(
        a.home
            .read()
            .await
            .as_ref()
            .and_then(|h| {
                cache
                    .get("iss")
                    .filter(|c| c.error.is_none())
                    .and_then(|c| h.iss(&c.data, Utc::now()))
            })
            .unwrap_or(json!({"available":false})),
    )
}
#[utoipa::path(get,path="/v1/limits",responses((status=200,body=Value)))]
async fn limits(State(a): State<App>) -> Json<Value> {
    Json(crate::limits::view(&*a.reports.lock().await, Utc::now()))
}
fn t3_view(reports: &BTreeMap<String, Report>) -> Value {
    json!({"generated_at":Utc::now(),"hosts":reports.values().filter_map(|r|r.t3.as_ref().map(|t|json!({"host":r.host,"generated_at":r.generated_at,"stale":Utc::now()-r.generated_at>chrono::Duration::minutes(10),"summary":t}))).collect::<Vec<_>>()})
}
#[utoipa::path(get,path="/v1/t3",responses((status=200,body=Value)))]
async fn t3(State(a): State<App>) -> Json<Value> {
    Json(t3_view(&*a.reports.lock().await))
}
fn usage_error(status: StatusCode, code: &'static str) -> axum::response::Response {
    eprintln!(
        "Usage upload rejected: HTTP {}, code={code}",
        status.as_u16()
    );
    (status,[("x-wallhub-error",code)],Json(json!({"error":code,"schema":"omarchy-wall.usage/1","max_bytes":crate::usage::MAX_REPORT_BYTES}))).into_response()
}
#[utoipa::path(post,path="/v1/usage",request_body=Report,responses((status=204,description="Stored"),(status=401,description="Invalid token"),(status=422,description="Invalid report; safe error code in body/header"),(status=413,description="Exceeds 2 MiB"),(status=409,description="Older report"),(status=507,description="Storage failure")),security(("host_token"=[])))]
async fn upload(State(a): State<App>, request: axum::extract::Request) -> axum::response::Response {
    let actual = request
        .headers()
        .get("authorization")
        .and_then(|s| s.to_str().ok())
        .and_then(|s| s.strip_prefix("Bearer "))
        .unwrap_or("");
    // Authenticate before parsing any body, including malformed or oversized uploads.
    let actual_hash = Sha256::digest(actual.as_bytes());
    let hosts = a
        .tokens
        .iter()
        .filter(|(_, expected)| bool::from(actual_hash.ct_eq(&Sha256::digest(expected.as_bytes()))))
        .map(|(host, _)| host.clone())
        .collect::<Vec<_>>();
    if hosts.is_empty() {
        return usage_error(StatusCode::UNAUTHORIZED, "invalid_token");
    }
    let bytes =
        match axum::body::to_bytes(request.into_body(), crate::usage::MAX_REPORT_BYTES).await {
            Ok(b) => b,
            Err(_) => return usage_error(StatusCode::PAYLOAD_TOO_LARGE, "payload_too_large"),
        };
    let report: Report = match serde_json::from_slice(&bytes) {
        Ok(r) => r,
        Err(e) => {
            return usage_error(
                StatusCode::UNPROCESSABLE_ENTITY,
                if e.is_data() {
                    "schema_mismatch"
                } else {
                    "invalid_json"
                },
            );
        }
    };
    if !hosts.contains(&report.host) {
        return usage_error(StatusCode::UNAUTHORIZED, "host_token_mismatch");
    }
    if let Some(code) = report.validation_error() {
        return usage_error(StatusCode::UNPROCESSABLE_ENTITY, code);
    }
    if report.generated_at > Utc::now() + chrono::Duration::minutes(5) {
        return usage_error(StatusCode::UNPROCESSABLE_ENTITY, "future_timestamp");
    }
    let mut reports = a.reports.lock().await;
    if reports
        .get(&report.host)
        .is_some_and(|old| old.generated_at > report.generated_at)
    {
        return usage_error(StatusCode::CONFLICT, "older_report");
    }
    let events = crate::t3::events(
        reports.get(&report.host).and_then(|r| r.t3.as_ref()),
        report.t3.as_ref(),
        &report.host,
    );
    let mut next = reports.clone();
    next.insert(report.host.clone(), report);
    if atomic(
        &a.config.data_dir.join("usage.json"),
        &serde_json::to_vec(&next).unwrap(),
    )
    .await
    .is_err()
    {
        return usage_error(StatusCode::INSUFFICIENT_STORAGE, "storage_failure");
    }
    *reports = next;
    for event in events {
        let _ = a.tx.send(event);
    }
    let _ =
        a.tx.send(json!({"topic":"limits","data":crate::limits::view(&reports,Utc::now())}));
    let _ = a.tx.send(json!({"topic":"t3","data":t3_view(&reports)}));
    let _=a.tx.send(json!({"topic":"usage","data":{"schema":"omarchy-wall.usage/1","generated_at":Utc::now(),"hosts":reports.values().collect::<Vec<_>>()}}));
    StatusCode::NO_CONTENT.into_response()
}
#[derive(Deserialize)]
struct StreamQuery {
    token: Option<String>,
}
#[utoipa::path(get,path="/v1/stream",params(("token"=Option<String>,Query,description="Optional preferences token (or send it as a bearer Authorization header). Only authorized clients receive `sleep` in the snapshot and as a topic; a wrong token is 401.")),responses((status=101,description="JSON topic/data messages; initial snapshot; lag triggers resync"),(status=401,description="A token was presented and is wrong")))]
async fn stream(
    State(a): State<App>,
    Query(q): Query<StreamQuery>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> axum::response::Response {
    let presented = q.token.is_some() || headers.contains_key("authorization");
    let authorized = q.token.as_deref().is_some_and(|t| a.prefs_token_matches(t))
        || a.prefs_authorized(&headers);
    if presented && !authorized {
        return prefs_error(
            StatusCode::UNAUTHORIZED,
            "unauthorized",
            "the presented preferences token is not valid",
        )
        .into_response();
    }
    ws.on_upgrade(move |mut socket| async move {
        let mut rx=a.tx.subscribe();
        let home=a.home.read().await.clone();
        let nowcast=crate::weatherkit::view(&a).await;
        let mut initial=json!({"topic":"snapshot","data":{"background":a.scene.read().await.clone(),"usage":usage(State(a.clone())).await.0,"t3":t3(State(a.clone())).await.0,"limits":limits(State(a.clone())).await.0,"iss_overhead":a.iss_overhead.read().await.clone(),"prefs":a.prefs.lock().await.clone(),"featured":a.featured.read().await.clone(),"ai_brief":a.ai_brief.read().await.as_ref().map(|b|crate::ai_news::brief_view(b,Utc::now())),"sources":a.cache.read().await.iter().filter(|(k,_)|!k.starts_with("calendar_")&&*k!="ha").map(|(k,v)|(k.clone(),crate::launch_rank::source_view(k,v,home.as_ref()))).collect::<BTreeMap<_,_>>()}});
        initial["data"]["weather_nowcast"]=nowcast;
        if authorized {
            let mut sleep=a.sleep.lock().await;
            crate::sleep::prune(&mut sleep,Utc::now());
            initial["data"]["sleep"]=crate::sleep::view(&sleep);
        }
        if socket.send(Message::Text(initial.to_string().into())).await.is_err(){return;}
        let mut subscribed=false;
        let mut tick=tokio::time::interval(Duration::from_secs(1));
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            let outgoing=tokio::select! {
                _=tick.tick(), if subscribed => Some(json!({"topic":"objects","data":crate::orbits::objects_value(&a).await})),
                msg=rx.recv()=>match msg {Ok(v) if !authorized && (v["topic"]=="sleep" || v["topic"]=="agent")=>None,Ok(v)=>Some(v),Err(broadcast::error::RecvError::Lagged(_))=>Some(json!({"topic":"resync"})),Err(_)=>break},
                msg=socket.recv()=>{match msg {
                    Some(Ok(Message::Close(_)))|None|Some(Err(_))=>break,
                    Some(Ok(Message::Text(t)))=>{if let Ok(v)=serde_json::from_str::<Value>(&t) {if v["subscribe"]=="objects"{subscribed=true;}else if v["unsubscribe"]=="objects"{subscribed=false;}}},
                    _=>{}
                }None}
            };
            if let Some(value)=outgoing && !matches!(tokio::time::timeout(Duration::from_secs(10),socket.send(Message::Text(value.to_string().into()))).await,Ok(Ok(()))) {break;}
        }
    }).into_response()
}
#[derive(OpenApi)]
#[openapi(
    paths(
        topic,
        background,
        usage,
        limits,
        t3,
        iss_overhead,
        upload,
        stream,
        get_prefs,
        put_prefs,
        patch_prefs,
        get_featured,
        crate::orbits::objects,
        crate::orbits::track,
        crate::orbits::passes,
        crate::deep_space::endpoint,
        crate::trajectory::endpoint,
        crate::viewing::endpoint,
        crate::viewing::receive,
        crate::ai_news::get_news,
        crate::weatherkit::endpoint,
        crate::ai_news::get_brief,
        crate::ai_news::post_brief,
        crate::sleep::get_sleep,
        crate::sleep::put_sleep,
        crate::sleep::delete_sleep
    ),
    components(schemas(
        Cached,
        Report,
        Merged,
        crate::usage::Provider,
        crate::usage::Model,
        crate::usage::Tokens,
        crate::usage::Limits,
        crate::usage::Window,
        crate::ai_news::Brief,
        crate::ai_news::BriefUpload,
        crate::ai_news::Bullet,
        crate::sleep::SleepSummary,
        crate::sleep::SleepNight,
        crate::sleep::SleepSource,
        crate::sleep::SleepPeople
    ))
)]
struct Api;
pub fn router(a: App) -> anyhow::Result<Router> {
    let origins = a
        .config
        .allowed_origins
        .iter()
        .map(|s| s.parse())
        .collect::<Result<Vec<axum::http::HeaderValue>, _>>()?;
    let cors = tower_http::cors::CorsLayer::new()
        .allow_origin(origins)
        .allow_methods([
            axum::http::Method::GET,
            axum::http::Method::POST,
            axum::http::Method::PUT,
            axum::http::Method::PATCH,
            axum::http::Method::DELETE,
        ])
        .allow_headers([
            axum::http::header::AUTHORIZATION,
            axum::http::header::CONTENT_TYPE,
        ]);
    let media = a.config.data_dir.join("media");
    Ok(Router::new()
        .route("/healthz", get(|| async { Json(json!({"status":"ok"})) }))
        .route(
            "/openapi.json",
            get(|| async {
                let mut v = serde_json::to_value(Api::openapi()).unwrap();
                v["components"]["securitySchemes"] =
                    json!({"host_token":{"type":"http","scheme":"bearer"},"prefs_token":{"type":"http","scheme":"bearer"}});
                let template=v["paths"]["/v1/{topic}"]["get"].clone();
                for topic in ["launches","previous","events","astronauts","programs","iss","news","headlines","apod","images","missions"] {let mut operation=template.clone();operation.as_object_mut().unwrap().remove("parameters");operation["operationId"]=json!(format!("get_{topic}")); if topic=="missions" {operation["responses"]["200"]["content"]["application/json"]["schema"]=json!({"type":"object","properties":{"events":{"$ref":"#/components/schemas/Cached"},"astronauts":{"$ref":"#/components/schemas/Cached"},"programs":{"$ref":"#/components/schemas/Cached"}}});} v["paths"][format!("/v1/{topic}")]=json!({"get":operation});}
                v["paths"].as_object_mut().unwrap().remove("/v1/{topic}");
                v["paths"]["/usage.json"]=v["paths"]["/v1/usage"].clone();
                v["paths"]["/v1/house/check"]=json!({"post":{"summary":"Queue a house check (2/day)","security":[{"prefs_token":[]}],"responses":{"202":{"description":"Queued"},"401":{"description":"Unauthorized"},"409":{"description":"Request pending"},"429":{"description":"Daily limit; next_allowed timestamp"},"503":{"description":"Unavailable"}}}});
                crate::agent::service::openapi(&mut v);
                Json(v)
            }),
        )
        .route(
            "/usage.schema.json",
            get(|| async {
                Json(
                    serde_json::from_str::<Value>(include_str!("../assets/usage.schema.json"))
                        .unwrap(),
                )
            }),
        )
        .route(
            "/v1/prefs",
            get(get_prefs)
                .put(put_prefs)
                .patch(patch_prefs)
                .layer(DefaultBodyLimit::max(crate::prefs::MAX_PREFS_BYTES)),
        )
        .route("/v1/screens/seen", get(crate::screens_seen::get_seen))
        .route("/v1/screens/{legacy_id}/seen", axum::routing::post(crate::screens_seen::post_seen).layer(DefaultBodyLimit::max(1024)))
        .route("/v1/launches/featured",get(get_featured))
        .route("/v1/objects",get(crate::orbits::objects))
        .route("/v1/objects/{id}/track",get(crate::orbits::track))
        .route("/v1/objects/{id}/passes",get(crate::orbits::passes))
        .route("/v1/deep-space",get(crate::deep_space::endpoint))
        .route("/v1/launches/{id}/trajectory",get(crate::trajectory::endpoint))
        .route("/v1/launches/{id}/viewing",get(crate::viewing::endpoint))
        .route("/v1/launches/viewing-plan",axum::routing::post(crate::viewing::receive).layer(DefaultBodyLimit::max(64 * 1024)))
        .route("/v1/house/check", axum::routing::post(crate::comfort::house_check))
        .route("/v1/comfort/replan", axum::routing::post(crate::comfort::replan))
        .route("/v1/ai/news", get(crate::ai_news::get_news))
        .route(
            "/v1/ai/brief",
            get(crate::ai_news::get_brief)
                .post(crate::ai_news::post_brief)
                .layer(DefaultBodyLimit::max(crate::ai_news::MAX_BRIEF_BYTES)),
        )
        .route(
            "/v1/sleep",
            get(crate::sleep::get_sleep),
        )
        .route(
            "/v1/sleep/{person}",
            axum::routing::put(crate::sleep::put_sleep)
                .delete(crate::sleep::delete_sleep)
                .layer(DefaultBodyLimit::max(crate::sleep::MAX_SLEEP_BYTES)),
        )
        .route("/v1/{topic}", get(topic))
        .route("/v1/background/now", get(background))
        .route("/v1/weather/nowcast", get(crate::weatherkit::endpoint))
        .route("/v1/iss/overhead",get(iss_overhead))
        .route("/v1/t3",get(t3))
        .route("/v1/limits",get(limits))
        .route("/v1/usage", get(usage).post(upload))
        .route("/usage.json", get(usage).post(upload))
        .route("/v1/agent/{*path}",axum::routing::any(crate::agent::service::endpoint))
        .route("/v1/stream", get(stream))
        .nest_service("/media", tower_http::services::ServeDir::new(media))
        .layer(DefaultBodyLimit::max(crate::usage::MAX_REPORT_BYTES))
        .layer(cors)
        .with_state(a))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn cached_data_survives_rate_limit_and_restart() {
        let dir = tempfile::tempdir().unwrap();
        let app = App::new(Config {
            data_dir: dir.path().to_owned(),
            ..Default::default()
        })
        .await
        .unwrap();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            axum::serve(
                listener,
                Router::new().route(
                    "/",
                    get(|| async {
                        (
                            StatusCode::TOO_MANY_REQUESTS,
                            [("retry-after", "120")],
                            "limited",
                        )
                    }),
                ),
            )
            .await
            .unwrap()
        });
        let cached = Cached {
            data: json!({"last":"known"}),
            fetched_at: Some(Utc::now() - chrono::Duration::minutes(5)),
            next_attempt: Utc::now() - chrono::Duration::seconds(1),
            error: None,
            ttl_seconds: 10,
        };
        atomic(
            &dir.path().join("test.json"),
            &serde_json::to_vec(&cached).unwrap(),
        )
        .await
        .unwrap();
        let a = app.clone();
        let poll = tokio::spawn(async move {
            a.poll("test".into(), format!("http://{address}/"), 10, None)
                .await
        });
        for _ in 0..100 {
            if app
                .cache
                .read()
                .await
                .get("test")
                .is_some_and(|c| c.error.is_some())
            {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        let result = app.cache.read().await.get("test").unwrap().clone();
        assert_eq!(result.data, cached.data);
        assert_eq!(result.error.as_deref(), Some("HTTP 429"));
        assert!((result.next_attempt - Utc::now()).num_seconds() >= 118);
        assert_eq!(result.view()["stale"], true);
        poll.abort();
        server.abort();
        let saved: Cached =
            serde_json::from_slice(&tokio::fs::read(dir.path().join("test.json")).await.unwrap())
                .unwrap();
        assert_eq!(saved.data, cached.data);
    }
}

#[utoipa::path(get,path="/v1/prefs",responses((status=200,body=crate::prefs::Prefs)))]
async fn get_prefs(State(a): State<App>) -> Json<crate::prefs::Prefs> {
    Json(a.prefs.lock().await.clone())
}
#[utoipa::path(get,path="/v1/launches/featured",responses((status=200,body=Value)))]
async fn get_featured(State(a): State<App>) -> Json<Value> {
    let cache = a.cache.read().await;
    let p = a.prefs.lock().await;
    let home = a.home.read().await.clone();
    Json(crate::prefs::featured_with_home(
        &p,
        &cache,
        Utc::now(),
        a.config.launch_hours,
        home.as_ref(),
    ))
}
type PrefsError = (StatusCode, Json<Value>);
fn prefs_error(status: StatusCode, error: &str, detail: impl Into<String>) -> PrefsError {
    (status, Json(json!({"error":error,"detail":detail.into()})))
}
fn prefs_auth(a: &App, headers: &HeaderMap) -> Result<(), PrefsError> {
    let unauthorized = || {
        prefs_error(
            StatusCode::UNAUTHORIZED,
            "unauthorized",
            "a valid preferences bearer token is required",
        )
    };
    if a.prefs_authorized(headers) {
        Ok(())
    } else {
        Err(unauthorized())
    }
}
fn prefs_body(body: &[u8]) -> Result<serde_json::Map<String, Value>, PrefsError> {
    match serde_json::from_slice::<Value>(body) {
        Ok(Value::Object(o)) => Ok(o),
        Ok(_) => Err(prefs_error(
            StatusCode::UNPROCESSABLE_ENTITY,
            "invalid_prefs",
            "body must be a JSON object",
        )),
        Err(e) => Err(prefs_error(
            StatusCode::BAD_REQUEST,
            "invalid_json",
            e.to_string(),
        )),
    }
}
/// Decodes with the offending path in the error (e.g. `screens.tv.nightLook: unknown variant`).
fn prefs_decode(v: Value) -> Result<crate::prefs::Prefs, PrefsError> {
    serde_path_to_error::deserialize(v).map_err(|e| {
        let path = e.path().to_string();
        let detail = if path == "." {
            e.inner().to_string()
        } else {
            format!("{path}: {}", e.inner())
        };
        prefs_error(StatusCode::UNPROCESSABLE_ENTITY, "invalid_prefs", detail)
    })
}
async fn commit_prefs(
    a: &App,
    cache: &BTreeMap<String, Cached>,
    old: &mut crate::prefs::Prefs,
    mut prefs: crate::prefs::Prefs,
) -> Result<Json<crate::prefs::Prefs>, PrefsError> {
    let now = Utc::now();
    prefs
        .check()
        .map_err(|e| prefs_error(StatusCode::UNPROCESSABLE_ENTITY, "invalid_prefs", e))?;
    if prefs
        .pin_expires_at
        .is_some_and(|t| t > now + chrono::Duration::days(30))
    {
        return Err(prefs_error(
            StatusCode::UNPROCESSABLE_ENTITY,
            "invalid_prefs",
            "pin_expires_at: at most 30 days ahead",
        ));
    }
    crate::prefs::prepare(&mut prefs, cache, now);
    if prefs == *old {
        return Ok(Json(prefs));
    }
    atomic(
        &a.config.data_dir.join("prefs.json"),
        &serde_json::to_vec(&prefs).unwrap(),
    )
    .await
    .map_err(|_| {
        prefs_error(
            StatusCode::INSUFFICIENT_STORAGE,
            "storage",
            "preferences could not be saved",
        )
    })?;
    *old = prefs.clone();
    let home = a.home.read().await.clone();
    let featured =
        crate::prefs::featured_with_home(&prefs, cache, now, a.config.launch_hours, home.as_ref());
    *a.featured.write().await = featured.clone();
    let _ = a.tx.send(json!({"topic":"prefs","data":prefs}));
    let _ = a.tx.send(json!({"topic":"featured","data":featured}));
    Ok(Json(prefs))
}
/// Replaces the document. For older clients, an omitted `screens` or `global` keeps the stored value
/// (send `{}` to clear). Unknown keys are rejected.
#[utoipa::path(put,path="/v1/prefs",request_body=crate::prefs::Prefs,responses((status=200,body=crate::prefs::Prefs),(status=400,description="Malformed JSON"),(status=401,description="Invalid preferences token"),(status=413,description="Body over 64 KiB"),(status=422,description="Invalid preferences: {error, detail} naming the field"),(status=507,description="Storage failure")),security(("prefs_token"=[])))]
async fn put_prefs(
    State(a): State<App>,
    headers: HeaderMap,
    body: axum::body::Bytes,
) -> Result<Json<crate::prefs::Prefs>, PrefsError> {
    prefs_auth(&a, &headers)?;
    let mut doc = prefs_body(&body)?;
    let cache = a.cache.read().await;
    let mut old = a.prefs.lock().await;
    if !doc.contains_key("screens") {
        doc.insert(
            "screens".into(),
            serde_json::to_value(&old.screens).unwrap(),
        );
    }
    if !doc.contains_key("global") {
        doc.insert("global".into(), serde_json::to_value(&old.global).unwrap());
    }
    let prefs = prefs_decode(Value::Object(doc))?;
    commit_prefs(&a, &cache, &mut old, prefs).await
}
/// RFC 7396 merge patch against the stored document: objects merge, `null` removes a key (a screen, or a field back
/// to its default), other values replace. The merged result is validated like PUT.
#[utoipa::path(patch,path="/v1/prefs",request_body(content=Value,content_type="application/merge-patch+json",description="JSON merge patch, e.g. {\"screens\":{\"bedroom-tv\":{\"nightLook\":\"clock\"}}}"),responses((status=200,body=crate::prefs::Prefs),(status=400,description="Malformed JSON"),(status=401,description="Invalid preferences token"),(status=413,description="Body over 64 KiB"),(status=422,description="Invalid preferences: {error, detail} naming the field"),(status=507,description="Storage failure")),security(("prefs_token"=[])))]
async fn patch_prefs(
    State(a): State<App>,
    headers: HeaderMap,
    body: axum::body::Bytes,
) -> Result<Json<crate::prefs::Prefs>, PrefsError> {
    prefs_auth(&a, &headers)?;
    let patch = Value::Object(prefs_body(&body)?);
    let cache = a.cache.read().await;
    let mut old = a.prefs.lock().await;
    let mut doc = serde_json::to_value(&*old).unwrap();
    crate::prefs::merge_patch(&mut doc, &patch);
    let prefs = prefs_decode(doc)?;
    commit_prefs(&a, &cache, &mut old, prefs).await
}

#[cfg(test)]
mod preference_tests {
    use super::*;
    use axum::{body::Body, http::Request};
    use tower::ServiceExt;
    #[tokio::test]
    async fn prefs_require_separate_token_persist_and_broadcast() {
        let dir = tempfile::tempdir().unwrap();
        let config = Config {
            data_dir: dir.path().into(),
            ..Default::default()
        };
        let mut app = App::new(config.clone()).await.unwrap();
        let token = "synthetic-preferences-token-0000000000";
        app.prefs_token = Some(token.into());
        let mut rx = app.tx.subscribe();
        let routes = router(app).unwrap();
        let mut prefs = crate::prefs::Prefs::default();
        prefs.priorities.swap(0, 3);
        let request = |key: &str| {
            Request::builder()
                .method("PUT")
                .uri("/v1/prefs")
                .header("content-type", "application/json")
                .header("authorization", format!("Bearer {key}"))
                .body(Body::from(serde_json::to_vec(&prefs).unwrap()))
                .unwrap()
        };
        assert_eq!(
            routes
                .clone()
                .oneshot(request("wrong"))
                .await
                .unwrap()
                .status(),
            StatusCode::UNAUTHORIZED
        );
        assert_eq!(
            routes.oneshot(request(token)).await.unwrap().status(),
            StatusCode::OK
        );
        assert_eq!(rx.recv().await.unwrap()["topic"], "prefs");
        assert_eq!(rx.recv().await.unwrap()["topic"], "featured");
        let restarted = App::new(config).await.unwrap();
        assert_eq!(*restarted.prefs.lock().await, prefs);
    }

    const TOKEN: &str = "synthetic-preferences-token-0000000000";
    async fn prefs_app(dir: &std::path::Path) -> (App, Router) {
        let mut app = App::new(Config {
            data_dir: dir.into(),
            ..Default::default()
        })
        .await
        .unwrap();
        app.prefs_token = Some(TOKEN.into());
        let routes = router(app.clone()).unwrap();
        (app, routes)
    }
    async fn send(
        routes: &Router,
        method: &str,
        token: &str,
        body: Vec<u8>,
    ) -> (StatusCode, Value) {
        let mut request = Request::builder()
            .method(method)
            .uri("/v1/prefs")
            .header("content-type", "application/json");
        if !token.is_empty() {
            request = request.header("authorization", format!("Bearer {token}"));
        }
        let response = routes
            .clone()
            .oneshot(request.body(Body::from(body)).unwrap())
            .await
            .unwrap();
        let status = response.status();
        let bytes = axum::body::to_bytes(response.into_body(), 1 << 20)
            .await
            .unwrap();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }
    async fn json_call(routes: &Router, method: &str, body: Value) -> (StatusCode, Value) {
        send(routes, method, TOKEN, serde_json::to_vec(&body).unwrap()).await
    }

    #[tokio::test]
    async fn legacy_prefs_file_loads_and_gets_empty_screens() {
        let dir = tempfile::tempdir().unwrap();
        let legacy = json!({"pinned_mission_id":null,"pin_expires_at":null,"priorities":["usa","others"],"hidden_providers":["roscosmos"]});
        tokio::fs::write(dir.path().join("prefs.json"), legacy.to_string())
            .await
            .unwrap();
        let (_, routes) = prefs_app(dir.path()).await;
        let (status, v) = send(&routes, "GET", "", vec![]).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(v["priorities"], json!(["usa", "others"]));
        assert_eq!(v["hidden_providers"], json!(["roscosmos"]));
        // Apple clients detect screen support by `screens` being an object.
        assert_eq!(v["screens"], json!({}));
        assert_eq!(
            v["global"],
            json!({"launchPriorityTweaks":{"boost":[],"demote":[]}})
        );
        // A legacy full-document PUT (web client shape) still works.
        let (status, _) = json_call(&routes, "PUT", legacy).await;
        assert_eq!(status, StatusCode::OK);
    }

    #[tokio::test]
    async fn apple_screen_shape_round_trips_and_persists() {
        let dir = tempfile::tempdir().unwrap();
        let (app, routes) = prefs_app(dir.path()).await;
        let mut rx = app.tx.subscribe();
        let (_, mut doc) = send(&routes, "GET", "", vec![]).await;
        let screen = json!({"name":"Bedroom TV","areas":["home","space","night"],"homeTiles":["launch","weather","limits"],"nightLook":"black","theme":"tokyo-night"});
        doc["screens"]["5f0c2a6e-1b2c-4d5e-8f90-123456789abc"] = screen.clone();
        doc["screens"]["sony-tv"] = json!({"nightLook":"night_clock","ambient":"animated","brightness":80,"nightBehavior":"dim","nightBrightness":10});
        doc["global"] = json!({"alarmMaxVolume":35,"launchPriorityTweaks":{"boost":["rocket lab"],"demote":[]}});
        let (status, v) = json_call(&routes, "PUT", doc).await;
        assert_eq!(status, StatusCode::OK, "{v}");
        assert_eq!(v["screens"]["5f0c2a6e-1b2c-4d5e-8f90-123456789abc"], screen);
        assert_eq!(v["screens"]["sony-tv"]["nightLook"], "clock");
        assert_eq!(rx.recv().await.unwrap()["topic"], "prefs");
        assert_eq!(rx.recv().await.unwrap()["topic"], "featured");
        // A legacy PUT without screens/global keeps them.
        let (status, v) = json_call(&routes, "PUT", json!({"priorities":["usa","others"]})).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(v["screens"].as_object().unwrap().len(), 2);
        assert_eq!(v["global"]["alarmMaxVolume"], 35);
        let restarted = App::new(app.config.clone()).await.unwrap();
        let stored = restarted.prefs.lock().await.clone();
        assert_eq!(serde_json::to_value(&stored).unwrap(), v);
        assert_eq!(
            stored.screens["sony-tv"].night_look,
            Some(crate::prefs::NightLook::Clock)
        );
    }

    #[tokio::test]
    async fn patch_merges_deletes_and_skips_unchanged_broadcasts() {
        let dir = tempfile::tempdir().unwrap();
        let (app, routes) = prefs_app(dir.path()).await;
        let mut rx = app.tx.subscribe();
        let (status, v) = json_call(
            &routes,
            "PATCH",
            json!({"screens":{"tv":{"name":"TV","ambient":"live"},"panel":{"name":"Panel"}}}),
        )
        .await;
        assert_eq!(status, StatusCode::OK, "{v}");
        assert_eq!(rx.recv().await.unwrap()["topic"], "prefs");
        assert_eq!(rx.recv().await.unwrap()["topic"], "featured");
        let (_, v) = json_call(
            &routes,
            "PATCH",
            json!({"screens":{"tv":{"ambient":null,"theme":"starship"},"panel":null}}),
        )
        .await;
        assert_eq!(v["screens"], json!({"tv":{"name":"TV","theme":"starship"}}));
        assert_eq!(
            v["priorities"],
            json!(["spacex+nasa", "blue-origin+amazon", "usa", "others"])
        );
        let event = rx.recv().await.unwrap();
        assert_eq!(event["topic"], "prefs");
        assert_eq!(event["data"]["screens"]["tv"]["theme"], "starship");
        let _ = rx.recv().await;
        let (status, _) = json_call(
            &routes,
            "PATCH",
            json!({"screens":{"tv":{"theme":"starship"}}}),
        )
        .await;
        assert_eq!(status, StatusCode::OK);
        assert!(rx.try_recv().is_err(), "unchanged PATCH must not broadcast");
        let restarted = App::new(app.config.clone()).await.unwrap();
        assert_eq!(restarted.prefs.lock().await.screens.len(), 1);
    }

    #[tokio::test]
    async fn prefs_writes_validate_with_clear_errors() {
        let dir = tempfile::tempdir().unwrap();
        let (app, routes) = prefs_app(dir.path()).await;
        for (body, needle) in [
            (
                json!({"screens":{"tv":{"nightLook":"clock","volume":3}}}),
                "screens.tv.volume: unknown field `volume`",
            ),
            (json!({"wall":{}}), "unknown field `wall`"),
            (
                json!({"global":{"alarmMax":3}}),
                "global.alarmMax: unknown field `alarmMax`",
            ),
            (
                json!({"screens":{"tv":{"ambient":"video"}}}),
                "screens.tv.ambient: unknown variant `video`",
            ),
            (
                json!({"screens":{"tv":{"brightness":101}}}),
                "screens.tv.brightness: must be 0-100",
            ),
            (
                json!({"screens":{"tv":{"brightness":-1}}}),
                "screens.tv.brightness",
            ),
            (
                json!({"screens":{"tv":{"areas":["home","home"]}}}),
                "duplicate",
            ),
            (
                json!({"screens":{"tv":{"homeTiles":["Launch Tile"]}}}),
                "screens.tv.homeTiles",
            ),
            (json!({"screens":{"tv":{"name":" "}}}), "screens.tv.name"),
            (json!({"screens":{"bad id/1":{}}}), "device id"),
            (
                json!({"global":{"alarmMaxVolume":200}}),
                "global.alarmMaxVolume",
            ),
            (json!({"priorities":[]}), "priorities: must not be empty"),
        ] {
            let (status, v) = json_call(&routes, "PATCH", body.clone()).await;
            assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY, "{body}");
            assert_eq!(v["error"], "invalid_prefs");
            let detail = v["detail"].as_str().unwrap();
            assert!(detail.contains(needle), "{body}: {detail}");
            let (status, _) = json_call(&routes, "PUT", body.clone()).await;
            assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY, "PUT {body}");
        }
        let many: serde_json::Map<String, Value> =
            (0..65).map(|i| (format!("s{i}"), json!({}))).collect();
        let (status, v) = json_call(&routes, "PATCH", json!({"screens":many})).await;
        assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
        assert!(v["detail"].as_str().unwrap().contains("at most 64"));
        let big = json!({"screens":{"tv":{"name":"x".repeat(70 * 1024)}}});
        let (status, _) = json_call(&routes, "PATCH", big).await;
        assert_eq!(status, StatusCode::PAYLOAD_TOO_LARGE);
        let (status, _) = send(&routes, "PATCH", "", b"{not json".to_vec()).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "auth before parsing");
        let (status, _) = send(&routes, "PUT", "wrong", b"{}".to_vec()).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED);
        let (status, v) = send(&routes, "PATCH", TOKEN, b"{not json".to_vec()).await;
        assert_eq!(
            (status, v["error"].as_str()),
            (StatusCode::BAD_REQUEST, Some("invalid_json"))
        );
        assert!(
            !dir.path().join("prefs.json").exists(),
            "rejected writes never persist"
        );
        assert_eq!(*app.prefs.lock().await, crate::prefs::Prefs::default());
    }

    #[tokio::test]
    async fn prefs_writes_disabled_without_token_and_openapi_lists_patch() {
        let dir = tempfile::tempdir().unwrap();
        let app = App::new(Config {
            data_dir: dir.path().into(),
            ..Default::default()
        })
        .await
        .unwrap();
        let routes = router(app).unwrap();
        let (status, _) = json_call(&routes, "PATCH", json!({})).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED);
        let response = routes
            .oneshot(
                Request::builder()
                    .uri("/openapi.json")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        let v: Value = serde_json::from_slice(
            &axum::body::to_bytes(response.into_body(), 1 << 22)
                .await
                .unwrap(),
        )
        .unwrap();
        let path = &v["paths"]["/v1/prefs"];
        assert!(path["get"].is_object() && path["put"].is_object() && path["patch"].is_object());
        assert!(
            path["patch"]["requestBody"]["content"]["application/merge-patch+json"].is_object()
        );
        let schemas = &v["components"]["schemas"];
        for name in [
            "Prefs",
            "ScreenPrefs",
            "GlobalPrefs",
            "LaunchTweaks",
            "NightLook",
            "AmbientMode",
            "NightBehavior",
        ] {
            assert!(schemas[name].is_object(), "{name} schema missing");
        }
        assert_eq!(schemas["NightLook"]["enum"], json!(["black", "clock"]));
    }
}

/// Generate once, before serving; explicit credentials always take precedence.
pub fn ensure_prefs_token(dir: &std::path::Path) -> anyhow::Result<()> {
    use std::io::Write;
    if secret("WALLHUB_PREFS_TOKEN")?.is_some() {
        return Ok(());
    }
    std::fs::create_dir_all(dir)?;
    let path = dir.join("prefs-token");
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    match options.open(&path) {
        Ok(mut f) => {
            let token: String = (0..32)
                .map(|_| format!("{:02x}", rand::random::<u8>()))
                .collect();
            f.write_all(token.as_bytes())?;
            f.sync_all()?;
            std::fs::File::open(dir)?.sync_all()?;
        }
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
            anyhow::ensure!(
                std::fs::read_to_string(path)?.trim().len() >= 32,
                "stored prefs token invalid"
            );
        }
        Err(e) => return Err(e.into()),
    }
    Ok(())
}

#[cfg(test)]
mod general_config_tests {
    use super::*;
    #[tokio::test]
    async fn budget_is_shared_durable_and_fails_closed() {
        let d = tempfile::tempdir().unwrap();
        let c = Config {
            data_dir: d.path().into(),
            ..Default::default()
        };
        let a = App::new(c.clone()).await.unwrap();
        for _ in 0..15 {
            assert!(a.reserve_ll().await);
        }
        assert!(!a.reserve_ll().await);
        let b = App::new(c).await.unwrap();
        assert!(!b.reserve_ll().await);
        tokio::fs::write(d.path().join("ll-budget.json"), b"broken")
            .await
            .unwrap();
        assert!(!b.reserve_ll().await);
    }
    #[tokio::test]
    async fn first_run_token_is_private_stable_and_unconfigured_weather_unavailable() {
        let d = tempfile::tempdir().unwrap();
        ensure_prefs_token(d.path()).unwrap();
        let p = d.path().join("prefs-token");
        let token = std::fs::read_to_string(&p).unwrap();
        assert_eq!(token.len(), 64);
        ensure_prefs_token(d.path()).unwrap();
        assert_eq!(std::fs::read_to_string(&p).unwrap(), token);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                std::fs::metadata(p).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }
        let a = App::new(Config {
            data_dir: d.path().into(),
            ..Default::default()
        })
        .await
        .unwrap();
        assert!(a.prefs_token_matches(&token));
        assert_eq!(crate::weatherkit::view(&a).await["unavailable"], true);
    }
}
