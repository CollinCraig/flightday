use axum::{
    body::{Body, to_bytes},
    http::{Request, StatusCode},
};
use chrono::{Duration, Utc};
use futures_util::{SinkExt, StreamExt};
use omarchy_wall::{
    deep_space::parse_vector,
    hub::{App, Cached, Config, router},
    orbits::{Orbit, parse_elements, passes_for},
    trajectory::estimate,
};
use serde_json::{Value, json};
use tower::ServiceExt;
fn fixture() -> sgp4::Elements {
    // Vallado SGP4 verification case 00005, copied from sgp4's MIT-licensed test corpus.
    sgp4::Elements::from_tle(
        Some("SYNTHETIC TEST".into()),
        b"1 00005U 58002B   00179.78495062  .00000023  00000-0  28098-4 0  4753",
        b"2 00005  34.2682 348.7242 1859667 331.7664  19.3264 10.82419157413667",
    )
    .unwrap()
}
#[test]
fn known_teme_vectors_and_omm_round_trip() {
    let e = fixture();
    let o = Orbit::new(e.clone()).unwrap();
    for (minutes, position, velocity) in [
        (
            0,
            [7022.46529266, -1400.08296755, 0.03995155],
            [1.893841015, 6.405893759, 4.534807250],
        ),
        (
            360,
            [-7154.03120202, -3783.17682504, -3536.19412294],
            [4.741887409, -4.151817765, -2.093935425],
        ),
    ] {
        let p = o
            .predict(e.datetime.and_utc() + Duration::minutes(minutes))
            .unwrap();
        for i in 0..3 {
            assert!((p.position[i] - position[i]).abs() < 1e-5);
            assert!((p.velocity[i] - velocity[i]).abs() < 1e-8);
        }
    }
    assert_eq!(parse_elements(&json!([e.clone()])).unwrap()[0], e);
    assert!(parse_elements(&json!([])).is_err());
    assert!(parse_elements(&json!([{"EPOCH":"bad"}])).is_err());
}
#[test]
fn positions_and_passes_have_consistent_geometry() {
    let e = fixture();
    let t = e.datetime.and_utc();
    let o = Orbit::new(e).unwrap();
    let p = o.position(t).unwrap();
    assert!((-90.0..90.0).contains(&p.latitude));
    assert!((-180.0..180.0).contains(&p.longitude));
    assert!((600.0..900.0).contains(&p.altitude_km));
    let h = omarchy_wall::home::Home {
        lat: 28.0,
        lon: -80.0,
        elevation: 0.0,
        time_zone: None,
    };
    let passes = passes_for(&o, &h, t).unwrap();
    let rows = passes["passes"].as_array().unwrap();
    assert!(!rows.is_empty());
    for p in rows {
        assert!(p["rise"].as_str() < p["culmination"].as_str());
        assert!(p["culmination"].as_str() < p["set"].as_str());
        assert!(p["max_elevation_deg"].as_f64().unwrap() > 0.0);
    }
}
#[test]
fn horizons_rejects_errors_and_parses_vector_units() {
    assert_eq!(parse_vector(&json!({"signature":{"version":"1.3"},"result":"header\n$$SOE\n2460000.5, A.D. date, 1.0E+06, -2.0E+05, 3.0E+04,\n$$EOE"})).unwrap(),[1e6,-2e5,3e4]);
    for v in [
        json!({"error":"No ephemeris"}),
        json!({"signature":{"version":"9"},"result":"$$SOE\n1,date,1,2,3\n$$EOE"}),
        json!({"signature":{"version":"1.3"},"result":"ambiguous target"}),
    ] {
        assert!(parse_vector(&v).is_err());
    }
}
fn launch() -> Value {
    json!({"id":"test","net":(Utc::now()-Duration::seconds(100)).to_rfc3339(),"status":{"name":"In Flight"},"pad":{"latitude":"28.5","longitude":"-80.6"},"rocket":{"configuration":{"name":"Falcon 9"},"launcher_stage":[{"landing":{"attempt":true,"type":{"abbrev":"RTLS"}}}]},"mission":{"orbit":{"inclination":51.6}}})
}
#[test]
fn ascent_is_bounded_and_requires_evidence() {
    let v = launch();
    let e = estimate(&v, Utc::now()).unwrap();
    assert_eq!(e["estimated"], true);
    assert_eq!(e["booster_returns"][0]["mode"], "RTLS");
    assert_eq!(e["points"][0]["altitude_km"], 0.0);
    let mut v = v;
    v["status"]["name"] = json!("Go");
    assert!(estimate(&v, Utc::now()).is_err());
    v["status"]["name"] = json!("In Flight");
    v["mission"]["orbit"] = json!({});
    assert!(estimate(&v, Utc::now()).is_err());
    v["mission"]["orbit"] = json!({"inclination":10});
    assert!(estimate(&v, Utc::now()).is_err());
}
async fn app() -> (App, tempfile::TempDir) {
    let dir = tempfile::tempdir().unwrap();
    let a = App::new(Config {
        data_dir: dir.path().into(),
        ..Default::default()
    })
    .await
    .unwrap();
    let mut e = fixture();
    e.norad_id = 25544;
    e.datetime = Utc::now().naive_utc();
    a.cache.write().await.insert(
        "elements".into(),
        Cached {
            data: json!([e]),
            fetched_at: Some(Utc::now()),
            next_attempt: Utc::now() + Duration::hours(2),
            error: None,
            ttl_seconds: 7200,
        },
    );
    (a, dir)
}
async fn request(a: &App, path: &str) -> (StatusCode, Value) {
    let r = router(a.clone())
        .unwrap()
        .oneshot(Request::builder().uri(path).body(Body::empty()).unwrap())
        .await
        .unwrap();
    let status = r.status();
    (
        status,
        serde_json::from_slice(&to_bytes(r.into_body(), 1024 * 1024).await.unwrap()).unwrap(),
    )
}
#[tokio::test]
async fn endpoints_handle_bounds_home_and_stale_elements() {
    let (a, _d) = app().await;
    assert_eq!(
        request(&a, "/v1/objects").await.1["data"][0]["available"],
        true
    );
    let (status, v) = request(&a, "/v1/objects/25544/track?minutes=-90").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(v["points"].as_array().unwrap().len(), 181);
    assert_eq!(
        request(&a, "/v1/objects/25544/track?minutes=91").await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        request(&a, "/v1/objects/1/track").await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        request(&a, "/v1/objects/25544/passes").await.1["available"],
        false
    );
    a.cache.write().await.get_mut("elements").unwrap().data[0]["EPOCH"] =
        json!("2000-06-27T18:50:19.733568");
    assert_eq!(
        request(&a, "/v1/objects/25544/track").await.0,
        StatusCode::SERVICE_UNAVAILABLE
    );
    assert_eq!(
        request(&a, "/v1/objects").await.1["data"][0]["available"],
        false
    );
    let schema = request(&a, "/openapi.json").await.1;
    assert!(schema["paths"].get("/v1/objects/{id}/track").is_some());
}
#[tokio::test]
async fn websocket_subscription_and_unsubscription() {
    let (a, _d) = app().await;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server =
        tokio::spawn(async move { axum::serve(listener, router(a).unwrap()).await.unwrap() });
    let (mut ws, _) = tokio_tungstenite::connect_async(format!("ws://{addr}/v1/stream"))
        .await
        .unwrap();
    assert!(
        ws.next()
            .await
            .unwrap()
            .unwrap()
            .into_text()
            .unwrap()
            .contains("snapshot")
    );
    ws.send(tokio_tungstenite::tungstenite::Message::Text(
        r#"{"subscribe":"objects"}"#.into(),
    ))
    .await
    .unwrap();
    let msg = tokio::time::timeout(std::time::Duration::from_secs(2), ws.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert_eq!(
        serde_json::from_str::<Value>(&msg.into_text().unwrap()).unwrap()["topic"],
        "objects"
    );
    ws.send(tokio_tungstenite::tungstenite::Message::Text(
        r#"{"unsubscribe":"objects"}"#.into(),
    ))
    .await
    .unwrap();
    assert!(
        tokio::time::timeout(std::time::Duration::from_millis(1200), ws.next())
            .await
            .is_err()
    );
    server.abort();
}
#[tokio::test]
async fn celestrak_halt_survives_restart_without_network() {
    let (a, _d) = app().await;
    let mut c = a.cache.read().await["elements"].clone();
    c.error = Some("HALTED: HTTP 403".into());
    omarchy_wall::orbits::save_cache(&a, "elements", &c)
        .await
        .unwrap();
    a.cache.write().await.clear();
    tokio::time::timeout(
        std::time::Duration::from_secs(1),
        omarchy_wall::orbits::ingest(a.clone()),
    )
    .await
    .unwrap();
    assert!(
        a.cache.read().await["elements"]
            .error
            .as_ref()
            .unwrap()
            .contains("HALTED")
    );
}
