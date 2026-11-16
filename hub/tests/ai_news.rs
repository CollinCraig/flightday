use axum::{
    body::{Body, to_bytes},
    http::{Request, StatusCode},
};
use chrono::Utc;
use omarchy_wall::{
    ai_news::{self, AiNewsConfig},
    headlines::{item_id, matches_keywords, parse_feed},
    hub::{App, Cached, Config, router},
};
use serde_json::{Value, json};
use tower::ServiceExt;

const TOKEN: &str = "0123456789abcdef0123456789abcdef-fixture";

const RSS: &str = r#"<?xml version="1.0"?><rss version="2.0"><channel><title>AI</title>
<item><title>New model card for <b>Claude</b></title><link>https://example.org/claude?utm_source=rss</link>
<pubDate>Fri, 13 Nov 2026 17:00:00 GMT</pubDate><description>Model details.</description></item>
<item><title>Open weights release</title><link>https://example.org/weights</link>
<pubDate>Fri, 13 Nov 2026 12:00:00 GMT</pubDate></item>
</channel></rss>"#;

fn kw(list: &[&str]) -> Vec<String> {
    list.iter().map(|s| (*s).into()).collect()
}

#[test]
fn keyword_filter_matches_whole_words_and_phrases() {
    let k = kw(ai_news::DEFAULT_HN_KEYWORDS);
    assert!(matches_keywords("Show HN: An AI-powered terminal", &k));
    assert!(matches_keywords("OpenAI's new reasoning model", &k));
    assert!(matches_keywords("Running LLMs on a Raspberry Pi", &k));
    assert!(matches_keywords("What's new at hugging face", &k));
    assert!(!matches_keywords("Said the Thai chef in Spain", &k));
    assert!(!matches_keywords("Rust 1.95 released", &k));
    assert!(!matches_keywords(
        "Face hugging robots",
        &kw(&["Hugging Face"])
    ));
}

#[test]
fn ai_news_config_defaults_and_overrides() {
    let d = AiNewsConfig::default();
    assert!(d.validate().is_ok());
    assert_eq!((d.max_items, d.ttl_seconds), (20, 1800));
    assert!(
        d.feeds
            .iter()
            .any(|f| f.name == "Hacker News" && !f.keywords.is_empty())
    );
    assert!(d.feeds.iter().all(|f| f.url.starts_with("https://")));
    let c: Config = toml::from_str(
        r#"[ai_news]
max_items = 12
feeds = [{ name = "HN", url = "https://hnrss.org/frontpage", keywords = ["LLM"] }]"#,
    )
    .unwrap();
    assert_eq!(c.ai_news.max_items, 12);
    assert_eq!(c.ai_news.ttl_seconds, 1800);
    assert_eq!(c.ai_news.feeds[0].keywords, vec!["LLM".to_string()]);
    assert!(toml::from_str::<Config>("[ai_news]\nbogus = 1").is_err());
    let bad: Config = toml::from_str(
        "[ai_news]\nfeeds = [{ name = \"x\", url = \"https://x.org\", keywords = [\"--\"] }]",
    )
    .unwrap();
    assert!(
        bad.ai_news.validate().is_err(),
        "keyword without letters rejected"
    );
}

#[test]
fn item_ids_are_stable_across_tracking_params() {
    let items = parse_feed(RSS.as_bytes(), "S").unwrap();
    assert_eq!(items[0].id, item_id("https://www.example.org/claude/"));
    assert_eq!(items[0].id.len(), 16);
    assert_ne!(items[0].id, items[1].id);
}

async fn call(app: App, req: Request<Body>) -> (StatusCode, Value) {
    let r = router(app).unwrap().oneshot(req).await.unwrap();
    let status = r.status();
    let body = to_bytes(r.into_body(), 1 << 20).await.unwrap();
    (status, serde_json::from_slice(&body).unwrap_or(Value::Null))
}

fn post(body: &Value, token: Option<&str>) -> Request<Body> {
    let mut b = Request::post("/v1/ai/brief").header("content-type", "application/json");
    if let Some(t) = token {
        b = b.header("authorization", format!("Bearer {t}"));
    }
    b.body(Body::from(body.to_string())).unwrap()
}

async fn app(dir: &std::path::Path) -> App {
    let tokens = dir.join("tokens.json");
    std::fs::write(&tokens, json!({"fixture":TOKEN}).to_string()).unwrap();
    App::new(Config {
        data_dir: dir.into(),
        collector_tokens_file: Some(tokens),
        ..Default::default()
    })
    .await
    .unwrap()
}

#[tokio::test]
async fn news_route_and_brief_validation() {
    let dir = tempfile::tempdir().unwrap();
    let a = app(dir.path()).await;
    let get = |p: &str| Request::get(p).body(Body::empty()).unwrap();
    assert_eq!(
        call(a.clone(), get("/v1/ai/news")).await.0,
        StatusCode::SERVICE_UNAVAILABLE
    );
    assert_eq!(
        call(a.clone(), get("/v1/ai/brief")).await.0,
        StatusCode::NOT_FOUND
    );

    let items = parse_feed(RSS.as_bytes(), "Synthetic AI").unwrap();
    let good = json!({
        "generated_at": Utc::now(),
        "model": "gpt-test",
        "tool": "codex-cli test",
        "bullets": [{"text":"A <i>new</i> Claude model card was published.","source_title":"Synthetic AI","url":items[0].url}],
        "item_ids": [items[0].id, items[1].id],
    });
    // Empty cache: nothing can be cited.
    assert_eq!(
        call(a.clone(), post(&good, Some(TOKEN))).await.0,
        StatusCode::UNPROCESSABLE_ENTITY
    );

    a.cache.write().await.insert(
        "ai_news".into(),
        Cached {
            data: json!({"items":items,"sources":[{"name":"Synthetic AI","ok":true}]}),
            fetched_at: Some(Utc::now()),
            next_attempt: Utc::now(),
            error: None,
            ttl_seconds: 1800,
        },
    );
    let (s, v) = call(a.clone(), get("/v1/ai/news")).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["stale"], false);
    for k in ["id", "title", "source", "published_at", "url", "summary"] {
        assert!(v["data"]["items"][0].get(k).is_some(), "{k}");
    }

    // Auth precedes parsing.
    assert_eq!(
        call(a.clone(), post(&json!("garbage"), None)).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        call(
            a.clone(),
            post(&good, Some("wrong-token-wrong-token-wrong-token"))
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    let malformed = Request::post("/v1/ai/brief")
        .header("authorization", format!("Bearer {TOKEN}"))
        .body(Body::from("{not json"))
        .unwrap();
    assert_eq!(call(a.clone(), malformed).await.0, StatusCode::BAD_REQUEST);

    let mut bad = good.clone();
    bad["bullets"][0]["url"] = json!("https://elsewhere.example/made-up");
    let (s, v) = call(a.clone(), post(&bad, Some(TOKEN))).await;
    assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY);
    assert!(v["detail"].as_str().unwrap().contains("bullets[0].url"));
    let mut bad = good.clone();
    bad["item_ids"] = json!(["ffffffffffffffff"]);
    assert_eq!(
        call(a.clone(), post(&bad, Some(TOKEN))).await.0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    let mut bad = good.clone();
    bad["item_ids"] = json!([items[1].id]);
    assert_eq!(
        call(a.clone(), post(&bad, Some(TOKEN))).await.0,
        StatusCode::UNPROCESSABLE_ENTITY,
        "cited item must be listed"
    );
    let mut bad = good.clone();
    bad["extra"] = json!(1);
    assert_eq!(
        call(a.clone(), post(&bad, Some(TOKEN))).await.0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    let mut bad = good.clone();
    bad["bullets"] = json!([]);
    assert_eq!(
        call(a.clone(), post(&bad, Some(TOKEN))).await.0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    let mut bad = good.clone();
    bad["generated_at"] = json!(Utc::now() + chrono::Duration::hours(1));
    assert_eq!(
        call(a.clone(), post(&bad, Some(TOKEN))).await.0,
        StatusCode::UNPROCESSABLE_ENTITY
    );

    let mut rx = a.tx.subscribe();
    let (s, v) = call(a.clone(), post(&good, Some(TOKEN))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(
        v["bullets"][0]["text"],
        "A new Claude model card was published."
    );
    assert_eq!(v["posted_by"], "fixture");
    assert_eq!(v["stale"], false);
    assert_eq!(rx.recv().await.unwrap()["topic"], "ai_brief");
    let (s, got) = call(a.clone(), get("/v1/ai/brief")).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(got["bullets"], v["bullets"]);
    assert_eq!(got["item_ids"], good["item_ids"]);

    // Survives restart.
    let b = app(dir.path()).await;
    let (s, again) = call(b, get("/v1/ai/brief")).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(again["received_at"], got["received_at"]);

    let (_, api) = call(a, get("/openapi.json")).await;
    assert!(api["paths"]["/v1/ai/news"]["get"].is_object());
    assert!(api["paths"]["/v1/ai/brief"]["post"].is_object());
    assert!(api["components"]["schemas"]["BriefUpload"].is_object());
}

#[tokio::test]
async fn poll_decodes_gzip_and_applies_keywords() {
    use axum::{Router, routing::get};
    use std::io::Write;
    let feed = r#"<?xml version="1.0"?><rss version="2.0"><channel><title>HN</title>
<item><title>Show HN: A tiny LLM in Rust</title><link>https://a.example/llm</link><pubDate>Fri, 13 Nov 2026 17:00:00 GMT</pubDate></item>
<item><title>Woodworking for beginners</title><link>https://a.example/wood</link><pubDate>Fri, 13 Nov 2026 16:00:00 GMT</pubDate></item>
</channel></rss>"#;
    let mut gz = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    gz.write_all(feed.as_bytes()).unwrap();
    let body = gz.finish().unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        let app = Router::new().route(
            "/rss",
            get(move || {
                let body = body.clone();
                async move {
                    (
                        [
                            ("content-encoding", "gzip"),
                            ("content-type", "application/xml"),
                        ],
                        body,
                    )
                }
            }),
        );
        axum::serve(listener, app).await.unwrap()
    });
    let dir = tempfile::tempdir().unwrap();
    let a = app(dir.path()).await;
    let cfg = omarchy_wall::headlines::HeadlinesConfig {
        feeds: vec![omarchy_wall::headlines::Feed {
            name: "HN".into(),
            url: format!("http://{addr}/rss"),
            keywords: vec!["LLM".into()],
        }],
        max_items: 20,
        ttl_seconds: 1800,
    };
    let poller = tokio::spawn(omarchy_wall::headlines::poll_feeds(
        a.clone(),
        "ai_news",
        cfg,
    ));
    let mut got = None;
    for _ in 0..200 {
        if let Some(c) = a.cache.read().await.get("ai_news") {
            got = Some(c.clone());
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    poller.abort();
    server.abort();
    let c = got.expect("poll produced a cache entry");
    assert_eq!(c.error, None);
    let items = c.data["items"].as_array().unwrap();
    assert_eq!(items.len(), 1, "non-AI story filtered out");
    assert_eq!(items[0]["title"], "Show HN: A tiny LLM in Rust");
    assert!(dir.path().join("ai_news.json").exists());
}
