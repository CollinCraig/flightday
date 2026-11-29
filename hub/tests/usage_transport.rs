use axum::{
    body::Body,
    http::{Request, StatusCode},
};
use chrono::Utc;
use omarchy_wall::{
    collector,
    hub::{App, Config, router},
    t3::{PullRequest, Summary},
    usage::MAX_REPORT_BYTES,
};
use serde_json::{Value, json};
use tower::ServiceExt;
#[tokio::test]
async fn large_t3_payload_round_trips_and_errors_are_distinct() {
    let d = tempfile::tempdir().unwrap();
    let token = "synthetic-token-at-least-32-characters";
    let keys = d.path().join("keys.json");
    std::fs::write(&keys, json!({"demo-laptop":token}).to_string()).unwrap();
    let app = App::new(Config {
        data_dir: d.path().join("data"),
        collector_tokens_file: Some(keys),
        ..Default::default()
    })
    .await
    .unwrap();
    let mut report = collector::collect(d.path(), "demo-laptop".into(), Utc::now()).0;
    report.t3 = Some(Summary {
        activity_available: true,
        prs: (0..256)
            .map(|n| PullRequest {
                thread_id: format!("t{n}"),
                url: format!("https://example.test/{}", "x".repeat(1500)),
                state: None,
            })
            .collect(),
        ..Default::default()
    });
    assert!(report.validate());
    let bytes = serde_json::to_vec(&report).unwrap();
    assert!(bytes.len() > 256 * 1024);
    assert!(bytes.len() < MAX_REPORT_BYTES);
    let send = |body: Vec<u8>, auth: &str| {
        router(app.clone()).unwrap().oneshot(
            Request::builder()
                .method("POST")
                .uri("/v1/usage")
                .header("content-type", "application/json")
                .header("authorization", format!("Bearer {auth}"))
                .body(Body::from(body))
                .unwrap(),
        )
    };
    assert_eq!(
        send(bytes, token).await.unwrap().status(),
        StatusCode::NO_CONTENT
    );
    let mut invalid = serde_json::to_value(report).unwrap();
    invalid["private_sentinel"] = json!("SECRET_DO_NOT_LOG");
    let r = send(serde_json::to_vec(&invalid).unwrap(), token)
        .await
        .unwrap();
    assert_eq!(r.status(), StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(r.headers()["x-wallhub-error"], "schema_mismatch");
    let r = send(b"not json SECRET_DO_NOT_LOG".to_vec(), "wrong")
        .await
        .unwrap();
    assert_eq!(r.status(), StatusCode::UNAUTHORIZED);
    assert_eq!(r.headers()["x-wallhub-error"], "invalid_token");
    let r = send(vec![b' '; MAX_REPORT_BYTES + 1], token).await.unwrap();
    assert_eq!(r.status(), StatusCode::PAYLOAD_TOO_LARGE);
    invalid.as_object_mut().unwrap().remove("private_sentinel");
    invalid["host"] = json!("other");
    assert_eq!(
        send(serde_json::to_vec(&invalid).unwrap(), token)
            .await
            .unwrap()
            .status(),
        StatusCode::UNAUTHORIZED
    );
}
#[test]
fn configured_collector_scans_logs_with_t3_and_retains_limits() {
    let d = tempfile::tempdir().unwrap();
    let logs = d.path().join(".codex/sessions");
    let cache = d.path().join(".t3/userdata");
    std::fs::create_dir_all(&logs).unwrap();
    std::fs::create_dir_all(&cache).unwrap();
    let now = Utc::now();
    std::fs::write(logs.join("test.jsonl"),json!({"type":"event_msg","timestamp":now,"payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"output_tokens":2}},"rate_limits":{"primary":{"window_minutes":300,"used_percent":42}}}}).to_string()).unwrap();
    let row = json!([
        now.timestamp_millis(),
        0,
        0,
        100,
        0,
        0,
        20,
        0,
        "dedupe",
        null,
        0
    ]);
    std::fs::write(
        cache.join("usage-scan-cache-v15.json"),
        json!({"files":{"x":{"r":[row],"t":[],"p":"codex"}},"version":15,"models":["synthetic"]})
            .to_string(),
    )
    .unwrap();
    let config = d.path().join("config.toml");
    std::fs::write(&config, "[t3]\ninclude_titles = false\n").unwrap();
    let out = std::process::Command::new(env!("CARGO_BIN_EXE_flightday-usage"))
        .args(["--dry-run", "--host", "test", "--home"])
        .arg(d.path())
        .arg("--config")
        .arg(config)
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(String::from_utf8_lossy(&out.stderr).contains("Scanned 1 files"));
    let v: Value = serde_json::from_slice(&out.stdout).unwrap();
    let codex = v["providers"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["id"] == "codex")
        .unwrap();
    assert_eq!(codex["models"][0]["tokens_today"]["total"], 120);
    assert_eq!(codex["limits"]["five_hour"]["used_pct"], 42.0);
}
#[test]
fn streaming_cache_skips_large_ignored_arrays_and_old_records() {
    use std::io::Write;
    let d = tempfile::tempdir().unwrap();
    let cache = d.path().join(".t3/userdata");
    std::fs::create_dir_all(&cache).unwrap();
    let mut f = std::fs::File::create(cache.join("usage-scan-cache-v15.json")).unwrap();
    write!(
        f,
        "{{\"version\":15,\"models\":[\"synthetic\"],\"files\":{{\"x\":{{\"p\":\"codex\",\"r\":["
    )
    .unwrap();
    for n in 0..100_000 {
        if n > 0 {
            write!(f, ",").unwrap();
        }
        write!(f, "[1000,0,0,1,2,3,4,0,null,null,0]").unwrap();
    }
    let row = json!([
        Utc::now().timestamp_millis(),
        0,
        0,
        1,
        2,
        3,
        4,
        0,
        "new",
        null,
        0
    ]);
    write!(f, ",{row}],\"t\":[]}}}}}}").unwrap();
    drop(f);
    let mut r = collector::collect(d.path(), "test".into(), Utc::now()).0;
    omarchy_wall::t3::collect(d.path(), &mut r, &Default::default());
    let c = r.providers.iter().find(|p| p.id == "codex").unwrap();
    assert_eq!(c.models[0].tokens_week.total, 10);
    assert_eq!(c.models[0].requests_week, 1);
}
