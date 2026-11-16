use axum::{
    body::{Body, to_bytes},
    http::{Request, StatusCode},
};
use chrono::Utc;
use omarchy_wall::{
    collector,
    hub::{App, Config, retry_after, router},
};
use serde_json::json;
use std::collections::BTreeMap;
use tower::ServiceExt;

#[test]
fn cumulative_counts_deduplicate_and_never_leak_content() {
    let dir = tempfile::tempdir().unwrap();
    let sessions = dir.path().join(".codex/sessions");
    std::fs::create_dir_all(&sessions).unwrap();
    let now = Utc::now();
    let rows = [
        json!({"type":"session_meta","payload":{"id":"synthetic"}}),
        json!({"type":"turn_context","payload":{"model":"test-model"}}),
        json!({"type":"response_item","payload":{"content":"PRIVATE_SENTINEL"}}),
        json!({"timestamp":now,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":10}}}}),
        json!({"timestamp":now,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":10}}}}),
        json!({"timestamp":now,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":150,"cached_input_tokens":30,"output_tokens":20}}}}),
    ];
    let text = rows
        .iter()
        .map(|r| r.to_string())
        .collect::<Vec<_>>()
        .join("\n");
    std::fs::write(sessions.join("a.jsonl"), &text).unwrap();
    std::fs::write(sessions.join("copy.jsonl"), &text).unwrap();
    let (r, _) = collector::collect(dir.path(), "test".into(), now);
    let model = &r.providers[1].models[0];
    assert_eq!(model.tokens_today.total, 170);
    assert_eq!(model.tokens_today.input, 120);
    assert_eq!(model.requests_today, 2);
    assert!(
        !serde_json::to_string(&r)
            .unwrap()
            .contains("PRIVATE_SENTINEL")
    );
}
#[test]
fn claude_duplicate_and_malformed() {
    let dir = tempfile::tempdir().unwrap();
    let p = dir.path().join(".claude/projects/a");
    std::fs::create_dir_all(&p).unwrap();
    let now = Utc::now();
    let row=json!({"timestamp":now,"message":{"id":"m1","model":"test","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":20}},"requestId":"r1"}).to_string();
    std::fs::write(p.join("x.jsonl"), format!("{row}\n{row}\nnot-json\n")).unwrap();
    let (r, s) = collector::collect(dir.path(), "test".into(), now);
    assert_eq!(s.malformed, 1);
    assert_eq!(r.providers[0].models[0].tokens_today.total, 35);
}
#[tokio::test]
async fn authenticated_host_upload_is_durable_and_strict() {
    let dir = tempfile::tempdir().unwrap();
    let token = "synthetic-test-only-000000000000000000";
    let keys = dir.path().join("keys");
    std::fs::write(&keys, json!({"test":token}).to_string()).unwrap();
    let c = Config {
        data_dir: dir.path().join("data"),
        collector_tokens_file: Some(keys),
        ..Default::default()
    };
    let app = App::new(c.clone()).await.unwrap();
    let r = collector::collect(dir.path(), "test".into(), Utc::now()).0;
    let request = |bearer: &str, value: serde_json::Value| {
        Request::builder()
            .method("POST")
            .uri("/v1/usage")
            .header("content-type", "application/json")
            .header("authorization", format!("Bearer {bearer}"))
            .body(Body::from(value.to_string()))
            .unwrap()
    };
    let routes = router(app).unwrap();
    assert_eq!(
        routes
            .clone()
            .oneshot(request("wrong", json!(r)))
            .await
            .unwrap()
            .status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        routes
            .clone()
            .oneshot(request(token, json!(r)))
            .await
            .unwrap()
            .status(),
        StatusCode::NO_CONTENT
    );
    let mut invalid = json!(r);
    invalid["prompt"] = json!("private");
    assert_eq!(
        routes
            .clone()
            .oneshot(request(token, invalid))
            .await
            .unwrap()
            .status(),
        StatusCode::UNPROCESSABLE_ENTITY
    );
    let app = App::new(c).await.unwrap();
    assert_eq!(app.reports.lock().await.len(), 1);
    let response = routes
        .oneshot(
            Request::builder()
                .uri("/usage.json")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    let v: serde_json::Value =
        serde_json::from_slice(&to_bytes(response.into_body(), 100000).await.unwrap()).unwrap();
    assert_eq!(v["hosts"][0]["host"], "test");
}
#[test]
fn launch_pins_and_retry_after() {
    assert_eq!(retry_after("120"), 120);
    let now = Utc::now();
    let mut cache = BTreeMap::new();
    cache.insert("launches".into(),omarchy_wall::hub::Cached{data:json!({"results":[{"id":"x","name":"test","net":now+chrono::Duration::minutes(10),"status":{"id":1},"image":{"image_url":"https://images-assets.nasa.gov/image/test.jpg"}}]}),fetched_at:Some(now),next_attempt:now,error:None,ttl_seconds:1800});
    let a = omarchy_wall::director::scene(&cache, now, chrono_tz::UTC, 6, &[], "tokyo-night");
    assert_eq!(a["item"]["source"], "launch");
    assert_eq!(a["reason"], "launch day");
}

#[test]
fn featured_priority_pin_hide_and_expiry() {
    use omarchy_wall::prefs::{Prefs, expire, featured, prepare};
    let now = Utc::now();
    let launch = |id: &str, name: &str, provider: &str, live: bool| json!({"id":id,"name":name,"net":now+chrono::Duration::minutes(20),"status":{"id":1},"webcast_live":live,"launch_service_provider":{"name":provider}});
    let mut cache = BTreeMap::new();
    cache.insert("launches".into(),omarchy_wall::hub::Cached{data:json!({"results":[launch("rl","Electron","Rocket Lab",false),launch("sx","Falcon 9","SpaceX",false),launch("ss","Starship","SpaceX",false)]}),fetched_at:Some(now),next_attempt:now,error:None,ttl_seconds:1800});
    let mut p = Prefs::default();
    assert_eq!(featured(&p, &cache, now, 6)["selected"]["id"], "launch:ss");
    p.pinned_mission_id = Some("launch:rl".into());
    prepare(&mut p, &cache, now);
    assert!(p.pin_expires_at.is_some());
    assert_eq!(featured(&p, &cache, now, 6)["selected"]["id"], "launch:rl");
    p.hidden_providers.push("Rocket Lab".into());
    assert_eq!(featured(&p, &cache, now, 6)["selected"]["id"], "launch:ss");
    p.hidden_providers.clear();
    p.pin_expires_at = Some(now - chrono::Duration::seconds(1));
    assert!(expire(&mut p, &cache, now));
    assert!(p.pinned_mission_id.is_none());
    cache.get_mut("launches").unwrap().data["results"][0]["webcast_live"] = json!(true);
    assert_eq!(featured(&p, &cache, now, 6)["selected"]["id"], "launch:rl");
    p.pinned_mission_id = Some("launch:ss".into());
    p.pin_expires_at = Some(now + chrono::Duration::days(1));
    cache.get_mut("launches").unwrap().data["results"][2]["status"]["id"] = json!(3);
    assert!(expire(&mut p, &cache, now));
}

#[test]
fn configured_prices_and_optional_fields() {
    use omarchy_wall::usage::*;
    let mut r = Report {
        account_limits: vec![],
        t3: None,
        schema: "omarchy-wall.usage/1".into(),
        generated_at: Utc::now(),
        host: "test".into(),
        providers: vec![Provider {
            id: "test".into(),
            label: None,
            sources: vec![],
            limits: Some(Limits {
                five_hour: None,
                weekly: None,
                limit_hit: false,
                estimated: false,
                limit_hit_until: None,
            }),
            models: vec![Model {
                model: "synthetic".into(),
                label: None,
                tokens_today: Tokens {
                    input: 1_000_000,
                    total: 1_000_000,
                    ..Default::default()
                },
                tokens_week: Tokens::default(),
                requests_today: 1,
                requests_week: 1,
                cost_today_usd: None,
                cost_week_usd: None,
            }],
        }],
        threads: vec![],
        machine: None,
        mock: None,
    };
    let prices = serde_json::from_value(
        json!({"synthetic":{"input":2,"output":3,"cache_read":1,"cache_write":1}}),
    )
    .unwrap();
    collector::price_report(&mut r, &prices).unwrap();
    assert_eq!(r.providers[0].models[0].cost_today_usd, Some(2.0));
    let json = serde_json::to_value(r).unwrap();
    assert!(json["providers"][0]["limits"].get("five_hour").is_none());
}
