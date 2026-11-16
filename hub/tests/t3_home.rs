use axum::{
    Router,
    body::{Body, to_bytes},
    http::{Request, StatusCode},
    routing::get,
};
use chrono::{Duration, Utc};
use omarchy_wall::{
    collector,
    home::Home,
    hub::{App, Config, router},
    t3,
};
use rusqlite::Connection;
use serde_json::{Value, json};
use tower::ServiceExt;

fn fixture(home: &std::path::Path) -> Connection {
    let dir = home.join(".t3/userdata");
    std::fs::create_dir_all(&dir).unwrap();
    let db = Connection::open(dir.join("statev2.sqlite")).unwrap();
    db.execute_batch("PRAGMA journal_mode=WAL; CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT,project_id TEXT,title TEXT,deleted_at TEXT);CREATE TABLE orchestration_v2_projection_runs(run_id TEXT,thread_id TEXT,provider TEXT,status TEXT,requested_at TEXT,completed_at TEXT,payload_json TEXT);CREATE TABLE projection_projects(project_id TEXT,title TEXT);CREATE TABLE projection_thread_pull_requests(thread_id TEXT,url TEXT,snapshot_json TEXT);CREATE TABLE projection_thread_messages(content TEXT);INSERT INTO projection_thread_messages VALUES('PRIVATE_SENTINEL');INSERT INTO orchestration_v2_projection_threads VALUES('t','p','Synthetic title',NULL);INSERT INTO projection_projects VALUES('p','Synthetic project');INSERT INTO projection_thread_pull_requests VALUES('t','https://github.com/example/project/pull/1','{\"state\":\"OPEN\",\"body\":\"PRIVATE_SENTINEL\"}');").unwrap();
    db.execute("INSERT INTO orchestration_v2_projection_runs VALUES('r','t','codex','running',?,NULL,'{\"modelSelection\":{\"model\":\"synthetic-model\"},\"unused\":\"PRIVATE_SENTINEL\"}')",[Utc::now().to_rfc3339()]).unwrap();
    db
}
fn collect(dir: &std::path::Path, titles: bool) -> omarchy_wall::usage::Report {
    let mut r = collector::collect(dir, "test".into(), Utc::now()).0;
    t3::collect(
        dir,
        &mut r,
        &t3::Options {
            include_titles: titles,
            include_details: true,
        },
    );
    assert!(r.validate());
    r
}
#[test]
fn wal_metadata_privacy_and_schema_drift() {
    let dir = tempfile::tempdir().unwrap();
    let db = fixture(dir.path());
    let path = dir.path().join(".t3/userdata/statev2.sqlite");
    let before = std::fs::read(&path).unwrap();
    let wal = std::fs::read(path.with_file_name("statev2.sqlite-wal")).unwrap();
    let r = collect(dir.path(), true);
    let t = r.t3.unwrap();
    assert!(t.activity_available);
    assert_eq!(t.running, 1);
    assert_eq!(t.agents[0].title.as_deref(), Some("Synthetic title"));
    assert_eq!(t.agents[0].model.as_deref(), Some("synthetic-model"));
    assert_eq!(t.prs.len(), 1);
    let r = collect(dir.path(), false);
    let s = serde_json::to_string(&r).unwrap();
    assert!(!s.contains("Synthetic title"));
    assert!(!s.contains("Synthetic project"));
    assert!(!s.contains("PRIVATE_SENTINEL"));
    assert_eq!(before, std::fs::read(&path).unwrap());
    assert_eq!(
        wal,
        std::fs::read(path.with_file_name("statev2.sqlite-wal")).unwrap()
    );
    db.execute_batch(
        "ALTER TABLE orchestration_v2_projection_runs RENAME COLUMN status TO unknown_status",
    )
    .unwrap();
    assert!(!collect(dir.path(), true).t3.unwrap().activity_available);
}
#[test]
fn cache_precedence_dedupe_tail_and_unknown_version() {
    let dir = tempfile::tempdir().unwrap();
    let _db = fixture(dir.path());
    let now = Utc::now();
    let row = json!([
        now.timestamp_millis(),
        0,
        0,
        10,
        20,
        30,
        40,
        99,
        null,
        null,
        0
    ]);
    let cache = json!({"version":15,"models":["synthetic-model"],"sessions":["s"],"files":{"a":{"p":"codex","r":[row],"t":[]},"copy":{"p":"codex","r":[],"t":[row]}}});
    let p = dir.path().join(".t3/userdata/usage-scan-cache-v15.json");
    std::fs::write(&p, cache.to_string()).unwrap();
    let cursor = json!({"version":1,"strings":["gemini-hydrogen","session"],"accounts":{"private-hash":{"records":[[now.timestamp_millis(),0,1,1,2,3,4,0.1,"dedupe"]]}}});
    std::fs::write(
        p.with_file_name("usage-cursor-account-cache-v1.json"),
        cursor.to_string(),
    )
    .unwrap();
    let r = collect(dir.path(), false);
    let p1 = r.providers.iter().find(|p| p.id == "codex").unwrap();
    assert_eq!(p1.sources, ["t3"]);
    assert_eq!(p1.models[0].tokens_today.total, 100);
    assert_eq!(p1.models[0].requests_today, 1);
    assert_eq!(
        r.providers
            .iter()
            .find(|p| p.id == "cursor")
            .unwrap()
            .models[0]
            .tokens_week
            .total,
        10
    );
    let mut cache = cache;
    cache["version"] = json!(999);
    std::fs::write(&p, cache.to_string()).unwrap();
    let r = collect(dir.path(), true);
    assert_eq!(
        r.providers
            .iter()
            .find(|p| p.id == "codex")
            .unwrap()
            .sources,
        ["codex-cli"]
    );
}
#[tokio::test]
async fn t3_upload_endpoint_events_and_restart() {
    let dir = tempfile::tempdir().unwrap();
    let db = fixture(dir.path());
    let token = "synthetic-only-token-0000000000000000";
    let keys = dir.path().join("keys");
    std::fs::write(&keys, json!({"test":token}).to_string()).unwrap();
    let c = Config {
        data_dir: dir.path().join("data"),
        collector_tokens_file: Some(keys),
        ..Default::default()
    };
    let app = App::new(c.clone()).await.unwrap();
    let mut rx = app.tx.subscribe();
    let routes = router(app).unwrap();
    let post = |r: omarchy_wall::usage::Report| {
        Request::builder()
            .uri("/v1/usage")
            .method("POST")
            .header("content-type", "application/json")
            .header("authorization", format!("Bearer {token}"))
            .body(Body::from(serde_json::to_vec(&r).unwrap()))
            .unwrap()
    };
    let initial = collect(dir.path(), false);
    assert_eq!(
        routes
            .clone()
            .oneshot(post(initial.clone()))
            .await
            .unwrap()
            .status(),
        StatusCode::NO_CONTENT
    );
    while let Ok(e) = rx.try_recv() {
        assert!(!e["topic"].as_str().unwrap().starts_with("agent_"));
    }
    db.execute(
        "UPDATE orchestration_v2_projection_runs SET status='completed',completed_at=?",
        [Utc::now().to_rfc3339()],
    )
    .unwrap();
    let finished = collect(dir.path(), false);
    assert_eq!(
        routes
            .clone()
            .oneshot(post(finished.clone()))
            .await
            .unwrap()
            .status(),
        StatusCode::NO_CONTENT
    );
    assert_eq!(rx.recv().await.unwrap()["topic"], "agent_finished");
    while rx.try_recv().is_ok() {}
    assert_eq!(
        routes
            .clone()
            .oneshot(post(finished))
            .await
            .unwrap()
            .status(),
        StatusCode::NO_CONTENT
    );
    while let Ok(e) = rx.try_recv() {
        assert_ne!(e["topic"], "agent_finished");
    }
    assert_eq!(
        routes
            .clone()
            .oneshot(post(initial))
            .await
            .unwrap()
            .status(),
        StatusCode::CONFLICT
    );
    let restored = App::new(c).await.unwrap();
    let r = router(restored)
        .unwrap()
        .oneshot(
            Request::builder()
                .uri("/v1/t3")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    let v: Value = serde_json::from_slice(&to_bytes(r.into_body(), 100000).await.unwrap()).unwrap();
    assert_eq!(v["hosts"][0]["summary"]["finished_today"], 1);
}
#[test]
fn solar_and_iss_geometry_and_unset() {
    assert!(Home::from_ha(&json!({"latitude":0,"longitude":0})).is_none());
    let h = Home {
        lat: 0.0,
        lon: 10.0,
        elevation: 0.0,
        time_zone: None,
    };
    let noon = "2026-03-20T11:20:00Z".parse().unwrap();
    assert_eq!(h.daypart(noon), "day");
    assert_eq!(h.daypart(noon + Duration::hours(12)), "night");
    let (rise, set) = h.sun_times(noon);
    assert!(rise.is_some() && set.is_some());
    let iss = |lat, lon, t| json!({"latitude":lat,"longitude":lon,"altitude":420,"timestamp":t});
    let v = h.iss(&iss(0, 10, noon.timestamp()), noon).unwrap();
    assert_eq!(v["overhead"], true);
    assert!(v["elevation_deg"].as_f64().unwrap() > 89.9);
    assert_eq!(
        h.iss(&iss(0, -170, noon.timestamp()), noon).unwrap()["overhead"],
        false
    );
    assert!(h.iss(&iss(0, 10, noon.timestamp() - 90), noon).is_none());
    let polar = Home {
        lat: 89.0,
        lon: 10.0,
        ..h
    };
    assert_eq!(
        polar.sun_times("2026-06-21T12:00:00Z".parse().unwrap()),
        (None, None)
    );
    let parsed: Config = toml::from_str("[home]\nlat=40\nlon=-75").unwrap();
    assert!(parsed.home.unwrap().valid());
    assert!(toml::from_str::<Config>("unknown=1").is_err());
}
#[tokio::test]
async fn ha_config_fetch_auth_override_and_unset() {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        axum::serve(listener,Router::new().route("/api/config",get(|headers:axum::http::HeaderMap|async move{assert_eq!(headers["authorization"],"Bearer synthetic");axum::Json(json!({"latitude":45,"longitude":10,"elevation":20,"time_zone":"Europe/Rome"}))})).route("/unset",get(||async{axum::Json(json!({"latitude":0,"longitude":0}))}))).await.unwrap()
    });
    let dir = tempfile::tempdir().unwrap();
    let app = App::new(Config {
        data_dir: dir.path().join("a"),
        ..Default::default()
    })
    .await
    .unwrap();
    app.refresh_home(&format!("http://{addr}/api/config"), "synthetic")
        .await;
    assert_eq!(
        app.home.read().await.as_ref().unwrap().time_zone.as_deref(),
        Some("Europe/Rome")
    );
    app.refresh_home(&format!("http://{addr}/unset"), "synthetic")
        .await;
    assert!(app.home.read().await.is_none());
    let app = App::new(Config {
        data_dir: dir.path().join("b"),
        home: Some(Home {
            lat: 10.0,
            lon: 20.0,
            elevation: 0.0,
            time_zone: None,
        }),
        ..Default::default()
    })
    .await
    .unwrap();
    app.refresh_home(&format!("http://{addr}/api/config"), "synthetic")
        .await;
    assert_eq!(app.home.read().await.as_ref().unwrap().lat, 10.0);
    server.abort();
}

#[tokio::test]
async fn websocket_snapshot_and_agent_start() {
    use futures_util::StreamExt;
    let dir = tempfile::tempdir().unwrap();
    let _db = fixture(dir.path());
    let token = "synthetic-only-token-0000000000000000";
    let keys = dir.path().join("keys");
    std::fs::write(&keys, json!({"test":token}).to_string()).unwrap();
    let app = App::new(Config {
        data_dir: dir.path().join("data"),
        collector_tokens_file: Some(keys),
        ..Default::default()
    })
    .await
    .unwrap();
    let mut baseline = collect(dir.path(), false);
    baseline.account_limits = omarchy_wall::limits::parse(
        "codex",
        "shared-fixture",
        &json!({"primary":{"window_minutes":300,"used_percent":42,"resets_in":3600}}),
        baseline.generated_at,
        "codex_log",
    );
    baseline.t3.as_mut().unwrap().agents.clear();
    baseline.t3.as_mut().unwrap().running = 0;
    app.reports.lock().await.insert("test".into(), baseline);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server =
        tokio::spawn(async move { axum::serve(listener, router(app).unwrap()).await.unwrap() });
    let (mut ws, _) = tokio_tungstenite::connect_async(format!("ws://{addr}/v1/stream"))
        .await
        .unwrap();
    let initial = ws.next().await.unwrap().unwrap();
    let v: Value = serde_json::from_str(initial.to_text().unwrap()).unwrap();
    assert_eq!(v["topic"], "snapshot");
    assert!(v["data"]["t3"].is_object());
    assert_eq!(v["data"]["limits"]["limits"][0]["used_percent"], 42.0);
    assert_eq!(v["data"]["iss_overhead"]["available"], false);
    let response = reqwest::Client::new()
        .post(format!("http://{addr}/v1/usage"))
        .bearer_auth(token)
        .json(&collect(dir.path(), false))
        .send()
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::NO_CONTENT);
    let event = tokio::time::timeout(std::time::Duration::from_secs(2), ws.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let v: Value = serde_json::from_str(event.to_text().unwrap()).unwrap();
    assert_eq!(v["topic"], "agent_started");
    ws.close(None).await.unwrap();
    server.abort();
}

#[test]
fn v2_pr_metadata_and_long_ids_are_bounded() {
    let dir = tempfile::tempdir().unwrap();
    let db = fixture(dir.path());
    db.execute_batch(
        "ALTER TABLE orchestration_v2_projection_threads ADD COLUMN payload_json TEXT",
    )
    .unwrap();
    db.execute("UPDATE orchestration_v2_projection_threads SET payload_json=?",[json!({"pullRequests":[{"url":"https://github.com/example/project/pull/2","snapshot":{"state":"OPEN","body":"PRIVATE_SENTINEL"}},{"url":"https://github.com/example/project/pull/3","snapshot":{"state":"MERGED"}}],"branchPullRequest":{"url":"https://github.com/example/project/pull/3"}}).to_string()]).unwrap();
    db.execute(
        "UPDATE orchestration_v2_projection_runs SET run_id=?",
        ["x".repeat(200)],
    )
    .unwrap();
    let r = collect(dir.path(), false);
    let t = r.t3.unwrap();
    assert_eq!(t.prs.len(), 2);
    assert!(t.agents[0].id.starts_with("sha256:"));
    assert!(
        !serde_json::to_string(&t)
            .unwrap()
            .contains("PRIVATE_SENTINEL")
    );
}

#[test]
fn default_counts_days_models_peers_and_pr_open_dates() {
    let home = tempfile::tempdir().unwrap();
    let db = fixture(home.path());
    let now = Utc::now();
    db.execute_batch("ALTER TABLE projection_thread_pull_requests ADD COLUMN linked_at TEXT; CREATE TABLE peer_environment_links(environment_id TEXT, fenced INTEGER,last_reached_at TEXT,expires_at TEXT);").unwrap();
    for (id, fenced, age) in [("a", 0, 1), ("b", 0, 60), ("c", 1, 1)] {
        db.execute(
            "INSERT INTO peer_environment_links VALUES(?,?,?,NULL)",
            rusqlite::params![
                id,
                fenced,
                (now - chrono::Duration::minutes(age)).to_rfc3339()
            ],
        )
        .unwrap();
    }
    // Multiple links to one PR count once; linked_at is unrelated to opening.
    for tid in ["t", "t2"] {
        db.execute(
            "INSERT INTO projection_thread_pull_requests VALUES(?,'https://example.test/pr/2',?,?)",
            rusqlite::params![
                tid,
                json!({"createdAt":now.to_rfc3339()}).to_string(),
                (now - chrono::Duration::days(20)).to_rfc3339()
            ],
        )
        .unwrap();
    }
    db.execute(
        "UPDATE projection_thread_pull_requests SET snapshot_json=? WHERE url LIKE '%pull/1'",
        [json!({"createdAt":(now-chrono::Duration::days(2)).to_rfc3339()}).to_string()],
    )
    .unwrap();
    for (id, days) in [("today", 0), ("week", 2), ("old", 9)] {
        db.execute("INSERT INTO orchestration_v2_projection_runs VALUES(?,'t','codex','completed',?,?,'{}')",rusqlite::params![id,(now-chrono::Duration::days(days)).to_rfc3339(),(now-chrono::Duration::days(days)).to_rfc3339()]).unwrap();
    }
    let mut report = collector::collect(home.path(), "test".into(), now).0;
    t3::collect(home.path(), &mut report, &Default::default());
    let s = report.t3.unwrap();
    assert!(s.activity_available);
    assert_eq!(
        (s.running, s.idle, s.finished_today, s.finished_7d),
        (1, 0, 1, 2)
    );
    assert_eq!(s.active_machines, Some(2));
    assert_eq!((s.prs_opened_today, s.prs_opened_7d), (Some(1), Some(2)));
    assert!(s.agents.is_empty() && s.prs.is_empty());
    assert!(
        s.threads_today
            .iter()
            .any(|x| x.model == "synthetic-model" && x.count == 1)
    );
    db.execute(
        "UPDATE projection_thread_pull_requests SET snapshot_json='{}'",
        [],
    )
    .unwrap();
    let mut report = collector::collect(home.path(), "test".into(), now).0;
    t3::collect(home.path(), &mut report, &Default::default());
    assert!(report.t3.unwrap().prs_opened_today.is_none());
}
