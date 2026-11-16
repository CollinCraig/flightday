use chrono::{Duration, Utc};
use omarchy_wall::{collector, limits};
use serde_json::json;

#[test]
fn windows_relative_absolute_invalid_and_freshest() {
    let now = Utc::now();
    let a = limits::parse(
        "codex",
        "test",
        &json!({"primary":{"used_percent":23,"window_minutes":300,"resets_in":120},"secondary":{"used_percent":45,"window_minutes":10080,"resets_at":(now+Duration::days(2)).timestamp()}}),
        now,
        "codex_log",
    );
    assert_eq!(a.len(), 2);
    assert_eq!(a[0].resets_at, Some(now + Duration::seconds(120)));
    let b = limits::parse(
        "codex",
        "test",
        &json!({"rate_limit":{"primary_window":{"used_percent":10,"limit_window_seconds":18000,"reset_after_seconds":3600}}}),
        now + Duration::seconds(30),
        "provider_usage",
    );
    let merged = limits::merge(a.iter().chain(b.iter()), now + Duration::seconds(31));
    assert_eq!(merged.len(), 2);
    assert_eq!(merged[0].used_percent, 10.);
    assert!(
        limits::merge(a.iter(), now + Duration::minutes(11))
            .iter()
            .all(|l| l.stale)
    );
    assert!(
        limits::parse(
            "claude",
            "test",
            &json!({"five_hour":{"utilization":101}}),
            now,
            "provider_usage"
        )
        .is_empty()
    );
    let c = limits::parse(
        "claude",
        "test",
        &json!({"five_hour":{"utilization":1},"seven_day":{"utilization":2},"seven_day_opus":{"utilization":3,"resets_at":now.to_rfc3339()}}),
        now,
        "provider_usage",
    );
    assert_eq!(c.len(), 3);
    let mut different = b[0].clone();
    different.account = "other".into();
    assert_eq!(
        limits::merge(
            a.iter().chain(std::iter::once(&different)),
            now + Duration::minutes(1)
        )
        .len(),
        3
    );
}

#[test]
fn null_token_info_and_file_order_do_not_lose_limits_or_read_content() {
    let home = tempfile::tempdir().unwrap();
    let dir = home.path().join(".codex/sessions");
    std::fs::create_dir_all(&dir).unwrap();
    let now = Utc::now();
    for (name, age, pct) in [("a", 1, 12), ("z", 20, 90)] {
        let row = json!({"type":"event_msg","timestamp":(now-Duration::minutes(age)).to_rfc3339(),
            "message":{"content":"PRIVATE_SENTINEL"},"payload":{"type":"token_count","info":null,
            "rate_limits":{"primary":{"used_percent":pct,"window_minutes":300,"resets_in":3600}}}});
        std::fs::write(dir.join(format!("{name}.jsonl")), row.to_string()).unwrap();
    }
    let report = collector::collect(home.path(), "fixture".into(), now).0;
    assert_eq!(report.account_limits.len(), 1);
    assert_eq!(report.account_limits[0].used_percent, 12.);
    assert!(
        !serde_json::to_string(&report)
            .unwrap()
            .contains("PRIVATE_SENTINEL")
    );
}

#[tokio::test]
async fn disabled_fetch_never_reads_credentials_or_creates_cache() {
    let home = tempfile::tempdir().unwrap();
    let mut report = collector::collect(home.path(), "fixture".into(), Utc::now()).0;
    limits::fetch(
        home.path(),
        "fixture",
        &limits::Options::default(),
        &mut report,
    )
    .await;
    assert!(!home.path().join(".cache").exists());
}

#[tokio::test]
async fn retry_deadline_survives_failed_credentials() {
    let home = tempfile::tempdir().unwrap();
    let opts: limits::Options = toml::from_str("codex=true").unwrap();
    let mut report = collector::collect(home.path(), "fixture".into(), Utc::now()).0;
    limits::fetch(home.path(), "fixture", &opts, &mut report).await;
    let file = std::fs::read_dir(home.path().join(".cache/omarchy-wall/limits"))
        .unwrap()
        .next()
        .unwrap()
        .unwrap()
        .path();
    let before = std::fs::read(&file).unwrap();
    limits::fetch(home.path(), "fixture", &opts, &mut report).await;
    assert_eq!(before, std::fs::read(file).unwrap());
}

#[tokio::test]
async fn limits_rest_and_snapshot_contract() {
    use axum::{
        body::{Body, to_bytes},
        http::Request,
    };
    use tower::ServiceExt;
    let home = tempfile::tempdir().unwrap();
    let app = omarchy_wall::hub::App::new(omarchy_wall::hub::Config {
        data_dir: home.path().into(),
        ..Default::default()
    })
    .await
    .unwrap();
    let router = omarchy_wall::hub::router(app).unwrap();
    let response = router
        .clone()
        .oneshot(
            Request::builder()
                .uri("/v1/limits")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), 200);
    let v: serde_json::Value =
        serde_json::from_slice(&to_bytes(response.into_body(), 100000).await.unwrap()).unwrap();
    assert_eq!(v["unavailable"].as_array().unwrap().len(), 4);
    let response = router
        .oneshot(
            Request::builder()
                .uri("/openapi.json")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    let v: serde_json::Value =
        serde_json::from_slice(&to_bytes(response.into_body(), 1000000).await.unwrap()).unwrap();
    assert!(v["paths"]["/v1/limits"].is_object());
}

#[tokio::test]
async fn complete_fresh_local_windows_skip_enabled_network_adapter() {
    let home = tempfile::tempdir().unwrap();
    let now = Utc::now();
    let mut report = collector::collect(home.path(), "fixture".into(), now).0;
    report.account_limits = limits::parse(
        "codex",
        "host:fixture",
        &json!({
            "primary":{"used_percent":1,"window_minutes":300,"resets_in":60},
            "secondary":{"used_percent":2,"window_minutes":10080,"resets_in":600}
        }),
        now,
        "codex_log",
    );
    let opts: limits::Options = toml::from_str("codex=true").unwrap();
    limits::fetch(home.path(), "fixture", &opts, &mut report).await;
    assert!(!home.path().join(".cache").exists());
}

#[test]
fn codex_explicit_coverage_survives_wire_and_distinguishes_missing() {
    let now = Utc::now();
    let weekly = json!({"rate_limit":{"allowed":true,"limit_reached":false,
        "primary_window":{"used_percent":65,"limit_window_seconds":604800,"reset_after_seconds":3600},
        "secondary_window":null}});
    let parsed = limits::parse("codex", "host:fixture", &weekly, now, "provider_usage");
    assert_eq!(parsed.len(), 1);
    assert_eq!(
        parsed[0].applicable_windows.as_deref(),
        Some(["seven_day".to_string()].as_slice())
    );
    assert_eq!(parsed[0].allowed, Some(true));
    let wire = serde_json::to_value(&parsed).unwrap();
    let roundtrip: Vec<limits::Limit> = serde_json::from_value(wire.clone()).unwrap();
    assert_eq!(
        roundtrip[0].applicable_windows,
        parsed[0].applicable_windows
    );
    for key in ["secondary_window", "allowed", "limit_reached"] {
        let mut incomplete = weekly.clone();
        incomplete["rate_limit"]
            .as_object_mut()
            .unwrap()
            .remove(key);
        let limits = limits::parse("codex", "host:fixture", &incomplete, now, "provider_usage");
        assert!(limits.iter().all(|l| l.applicable_windows.is_none()));
    }
    for bad in [
        json!({}),
        json!({"used_percent":101,"limit_window_seconds":18000,"reset_after_seconds":3600}),
        json!({"used_percent":1,"limit_window_seconds":18000}),
    ] {
        let mut incomplete = weekly.clone();
        incomplete["rate_limit"]["secondary_window"] = bad;
        assert!(
            limits::parse("codex", "host:fixture", &incomplete, now, "provider_usage")
                .iter()
                .all(|l| l.applicable_windows.is_none())
        );
    }
    let mut denied = weekly.clone();
    denied["rate_limit"]["limit_reached"] = json!(true);
    assert_eq!(
        limits::parse("codex", "host:fixture", &denied, now, "provider_usage")[0].allowed,
        Some(false)
    );
    assert!(
        limits::parse("codex", "host:fixture", &weekly, now, "cli")[0]
            .applicable_windows
            .is_none()
    );
    let mut legacy = wire;
    for row in legacy.as_array_mut().unwrap() {
        row.as_object_mut().unwrap().remove("applicable_windows");
        row.as_object_mut().unwrap().remove("allowed");
    }
    assert!(
        serde_json::from_value::<Vec<limits::Limit>>(legacy).unwrap()[0]
            .applicable_windows
            .is_none()
    );
}
