use chrono::{DateTime, Duration, Utc};
use omarchy_wall::hub::{App, Cached, Config};
use omarchy_wall::streams::{self, Check, Status, StreamsConfig};
use serde_json::{Value, json};
use std::collections::BTreeMap;

fn t(s: &str) -> DateTime<Utc> {
    s.parse().unwrap()
}
fn cached(data: Value) -> Cached {
    Cached {
        data,
        fetched_at: Some(Utc::now()),
        next_attempt: Utc::now(),
        error: None,
        ttl_seconds: 720,
    }
}
fn live(id: &str, vid: &str) -> Status {
    Status {
        id: id.into(),
        live: true,
        video_id: Some(vid.into()),
        video_title: Some(format!("{id} title")),
        ..Default::default()
    }
}
fn launch(id: &str, net: &str, location: &str, webcast_live: bool, vids: Value) -> Value {
    json!({"id":id,"name":format!("Rocket | {id}"),"net":net,"status":{"id":1},
        "pad":{"name":"Pad 1","location":{"name":location}},"webcast_live":webcast_live,"vid_urls":vids})
}
fn cache(launches: Vec<Value>, statuses: Vec<Status>) -> BTreeMap<String, Cached> {
    let mut c = BTreeMap::new();
    c.insert("launches".into(), cached(json!({"results":launches})));
    c.insert("streams".into(), cached(json!({"entries":statuses})));
    c
}
fn all_live() -> Vec<Status> {
    vec![
        live("nasa-iss", "AAAAAAAAAAA"),
        live("sen-iss-4k", "BBBBBBBBBBB"),
        live("nsf-starbase", "CCCCCCCCCCC"),
        live("nsf-space-coast", "DDDDDDDDDDD"),
        live("labpadre-cape", "EEEEEEEEEEE"),
    ]
}

#[test]
fn live_launch_webcast_wins_and_prefers_youtube() {
    let cfg = StreamsConfig::default();
    let now = t("2026-11-13T23:00:00Z");
    let l = launch(
        "ft15",
        "2026-11-13T22:47:36Z",
        "SpaceX Starbase, TX, USA",
        true,
        json!([
            {"url":"https://x.com/i/broadcasts/abc","live":true,"priority":1,"publisher":{"name":"SpaceX"}},
            {"url":"https://www.youtube.com/watch?v=dl4O6RqbvOs","live":true,"priority":9,"title":"Starship Flight 15","publisher":{"name":"SpaceX"}},
            {"url":"https://www.youtube.com/watch?v=QlR1agMLyMk","live":false,"priority":2},
        ]),
    );
    let v = streams::pick(&cache(vec![l], all_live()), now, &cfg);
    assert_eq!(v["kind"], "launch_webcast");
    assert_eq!(v["video_id"], "dl4O6RqbvOs");
    assert_eq!(v["is_youtube"], true);
    assert_eq!(v["provider"], "SpaceX");
    assert_eq!(v["source"], "ll2");
    assert_eq!(v["live"], true);
    assert!(
        v["embed_url"]
            .as_str()
            .unwrap()
            .contains("/embed/dl4O6RqbvOs")
    );
    assert_eq!(v["launch"]["id"], "ft15");
    // A non-YouTube live webcast is still picked, without an embed.
    let x = launch(
        "x",
        "2026-11-13T22:47:36Z",
        "Somewhere",
        true,
        json!([{"url":"https://x.com/i/broadcasts/abc","live":true}]),
    );
    let v = streams::pick(&cache(vec![x], vec![]), now, &cfg);
    assert_eq!(v["is_youtube"], false);
    assert!(v["embed_url"].is_null());
    // Stale "live" flags 13 h after NET are ignored.
    let old = launch(
        "old",
        "2026-11-13T09:00:00Z",
        "Nowhere",
        true,
        json!([{"url":"https://www.youtube.com/watch?v=dl4O6RqbvOs","live":true}]),
    );
    let v = streams::pick(&cache(vec![old], vec![]), now, &cfg);
    assert!(v.is_null());
}

#[test]
fn pad_cam_within_window_at_matching_pad() {
    let cfg = StreamsConfig::default();
    let now = t("2026-11-14T05:00:00Z");
    let vulcan = launch(
        "vulcan",
        "2026-11-14T17:32:30Z",
        "Cape Canaveral SFS, FL, USA",
        false,
        json!([{"url":"https://www.youtube.com/watch?v=qM5A1ZO9oh8","live":false}]),
    );
    let v = streams::pick(&cache(vec![vulcan.clone()], all_live()), now, &cfg);
    assert_eq!(v["kind"], "pad_cam");
    assert!(["nsf-space-coast", "labpadre-cape"].contains(&v["id"].as_str().unwrap()));
    assert_eq!(v["launch"]["id"], "vulcan");
    assert_eq!(v["reason"], "launch within window at pad");
    // Out of window (> 24 h) → rotation instead.
    let far = launch(
        "far",
        "2026-11-15T17:32:30Z",
        "Cape Canaveral SFS, FL, USA",
        false,
        json!([]),
    );
    let v = streams::pick(&cache(vec![far], all_live()), now, &cfg);
    assert_eq!(v["reason"], "rotation");
    // A pad without a configured cam falls through to rotation.
    let siberia = launch(
        "soyuz",
        "2026-11-14T06:00:00Z",
        "Vostochny Cosmodrome",
        false,
        json!([]),
    );
    let v = streams::pick(&cache(vec![siberia], all_live()), now, &cfg);
    assert_eq!(v["reason"], "rotation");
    // No live pad cam → rotation among what is live.
    let v = streams::pick(
        &cache(vec![vulcan], vec![live("nasa-iss", "AAAAAAAAAAA")]),
        now,
        &cfg,
    );
    assert_eq!(v["kind"], "iss");
}

#[test]
fn rotation_is_deterministic_per_slot_and_skips_dead_streams() {
    let cfg = StreamsConfig::default();
    let mut statuses = all_live();
    statuses[1].live = false; // dead Sen stream is dropped
    let c = cache(vec![], statuses);
    let base = t("2026-11-14T06:00:00Z"); // slot boundary (1800 s)
    let mut ids = Vec::new();
    for i in 0..4 {
        let now = base + Duration::seconds(1800 * i);
        let a = streams::pick(&c, now, &cfg);
        let b = streams::pick(&c, now + Duration::seconds(1799), &cfg);
        assert_eq!(a, b, "same pick for every screen within a slot");
        assert_eq!(
            a["rotates_at"],
            json!(now + Duration::seconds(1800)),
            "rotates at the slot end"
        );
        ids.push(a["id"].as_str().unwrap().to_owned());
    }
    assert!(!ids.contains(&"sen-iss-4k".to_owned()));
    let unique: std::collections::BTreeSet<_> = ids.iter().collect();
    assert_eq!(unique.len(), 4, "rotates through ISS and pad cams: {ids:?}");
    assert!(streams::pick(&cache(vec![], vec![]), base, &cfg).is_null());
}

const LIVE_PAGE: &str = r#"<html><head><link rel="canonical" href="https://www.youtube.com/watch?v=ROboUHfPUrU"><meta name="title" content="Live HD Views from the ISS &amp; more"></head><script>{"liveBroadcastDetails":{"isLiveNow":true}}</script></html>"#;
const OFFLINE_PAGE: &str = r#"<html><head><link rel="canonical" href="https://www.youtube.com/channel/UCxyz"></head></html>"#;
fn streams_page() -> String {
    let lockup = |id: &str, title: &str, live: bool| {
        let overlay = if live {
            json!([{"thumbnailBadgeViewModel":{"badgeStyle":"THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE","text":"LIVE"}}])
        } else {
            json!([{"thumbnailBadgeViewModel":{"text":"1:02:03"}}])
        };
        json!({"richItemRenderer":{"content":{"lockupViewModel":{"contentId":id,"contentImage":{"overlays":overlay},"metadata":{"lockupMetadataViewModel":{"title":{"content":title}}}}}}})
    };
    let data = json!({"contents":[
        lockup("gTpn5Whu2ao","SPACEX ATTEMPTS TO CATCH A STARSHIP",false),
        lockup("Jm8wRjD3xVA","Space Coast Live: 24/7 Views",true),
        lockup("mhJRzQsLZGg","Starbase Live: 24/7 Starship",true),
    ]});
    format!("<script>var ytInitialData = {data};</script><script>other()</script>")
}

#[test]
fn parses_youtube_pages_without_api_key() {
    assert_eq!(
        streams::parse_watch(LIVE_PAGE),
        Some((
            "ROboUHfPUrU".into(),
            "Live HD Views from the ISS & more".into()
        ))
    );
    assert_eq!(streams::parse_watch(OFFLINE_PAGE), None);
    let not_live = LIVE_PAGE.replace("\"isLiveNow\":true", "\"isLiveNow\":false");
    assert_eq!(streams::parse_watch(&not_live), None);
    let found = streams::parse_streams(&streams_page());
    assert_eq!(
        found.iter().map(|(id, _)| id.as_str()).collect::<Vec<_>>(),
        ["Jm8wRjD3xVA", "mhJRzQsLZGg"]
    );
    assert!(streams::parse_streams("<html>nothing</html>").is_empty());
    for (url, id) in [
        (
            "https://www.youtube.com/watch?v=dl4O6RqbvOs&t=1",
            Some("dl4O6RqbvOs"),
        ),
        ("https://youtu.be/dl4O6RqbvOs?si=x", Some("dl4O6RqbvOs")),
        (
            "https://www.youtube.com/live/dl4O6RqbvOs",
            Some("dl4O6RqbvOs"),
        ),
        ("https://x.com/i/broadcasts/abc", None),
        ("https://www.youtube.com/watch?v=short", None),
    ] {
        assert_eq!(streams::youtube_id(url).as_deref(), id, "{url}");
    }
}

#[test]
fn apply_backs_off_and_drops_stale_live() {
    let now = t("2026-11-14T00:00:00Z");
    let mut s = Status::default();
    streams::apply(
        &mut s,
        Check::Live {
            video_id: "AAAAAAAAAAA".into(),
            title: "x".into(),
        },
        now,
        720,
    );
    assert!(s.live);
    assert_eq!(s.next_check, Some(now + Duration::seconds(720)));
    let later = now + Duration::seconds(720);
    streams::apply(&mut s, Check::Error("HTTP 429".into()), later, 720);
    assert!(s.live, "a single error keeps a recently confirmed stream");
    assert_eq!(s.next_check, Some(later + Duration::seconds(1440)));
    let much_later = now + Duration::seconds(3000);
    streams::apply(&mut s, Check::Error("HTTP 429".into()), much_later, 720);
    assert!(!s.live, "dropped once confirmation is older than two TTLs");
    assert_eq!(s.failures, 2);
    for _ in 0..10 {
        streams::apply(&mut s, Check::Error("x".into()), much_later, 720);
    }
    assert_eq!(s.next_check, Some(much_later + Duration::seconds(21600)));
    streams::apply(&mut s, Check::Offline, much_later, 720);
    assert!(!s.live);
    assert_eq!(s.failures, 0);
}

#[test]
fn config_defaults_toml_and_rejections() {
    let d = StreamsConfig::default();
    d.validate().unwrap();
    assert_eq!(
        (d.ttl_seconds, d.rotate_seconds, d.pad_window_hours),
        (720, 1800, 24)
    );
    let c: Config = toml::from_str(
        r#"
[streams]
ttl_seconds = 900
entries = [
  { id = "iss", kind = "iss", provider = "NASA", channel = "@NASA", match = "Space Station" },
  { id = "cam", kind = "pad_cam", provider = "LabPadre", video_id = "XTNRGKHiZNg", channel = "@LabPadre", match = "Cape Cam", pads = ["Kennedy"] },
]
"#,
    )
    .unwrap();
    c.streams.validate().unwrap();
    assert_eq!(c.streams.entries.len(), 2);
    assert_eq!(
        c.streams.entries[0].needle.as_deref(),
        Some("Space Station")
    );
    for bad in [
        r#"ttl_seconds = 30"#,
        r#"entries = [{ id = "a", kind = "iss", provider = "x" }]"#,
        r#"entries = [{ id = "a", kind = "iss", provider = "x", channel = "NASA" }]"#,
        r#"entries = [{ id = "a", kind = "iss", provider = "x", video_id = "bad" }]"#,
        r#"entries = [{ id = "a", kind = "iss", provider = "x", channel = "@a", pads = ["Cape"] }]"#,
        r#"entries = [{ id = "a", kind = "tv", provider = "x", channel = "@a" }]"#,
        r#"entries = [{ id = "a", kind = "iss", provider = "x", channel = "@a" }, { id = "a", kind = "iss", provider = "x", channel = "@a" }]"#,
    ] {
        let parsed: Result<StreamsConfig, _> = toml::from_str(bad);
        assert!(
            parsed.map(|c| c.validate().is_err()).unwrap_or(true),
            "should reject {bad}"
        );
    }
}

#[tokio::test]
async fn poll_resolves_against_local_pages_and_persists() {
    use axum::{Router, extract::Path, routing::get};
    let page = streams_page();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        let app = Router::new()
            .route("/@NASA/live", get(|| async { LIVE_PAGE }))
            .route("/@Dark/live", get(|| async { OFFLINE_PAGE }))
            .route(
                "/@Broken/live",
                get(|| async { (axum::http::StatusCode::TOO_MANY_REQUESTS, "") }),
            )
            .route(
                "/{channel}/streams",
                get(move |Path(_c): Path<String>| {
                    let page = page.clone();
                    async move { page }
                }),
            );
        axum::serve(listener, app).await.unwrap()
    });
    let dir = tempfile::tempdir().unwrap();
    let a = App::new(Config {
        data_dir: dir.path().into(),
        ..Default::default()
    })
    .await
    .unwrap();
    let cfg: StreamsConfig = toml::from_str(
        r#"
entries = [
  { id = "iss", kind = "iss", provider = "NASA", channel = "@NASA" },
  { id = "dark", kind = "nasa_live", provider = "NASA", channel = "@Dark" },
  { id = "broken", kind = "iss", provider = "X", channel = "@Broken" },
  { id = "starbase", kind = "pad_cam", provider = "NSF", channel = "@NSF", match = "starbase live", pads = ["Starbase"] },
  { id = "gone", kind = "pad_cam", provider = "NSF", channel = "@NSF", match = "McGregor" },
]
"#,
    )
    .unwrap();
    let cfg = StreamsConfig {
        youtube_base: format!("http://{addr}"),
        ..cfg
    };
    cfg.validate().unwrap();
    let poller = tokio::spawn(streams::poll_with(a.clone(), cfg.clone()));
    let mut got = None;
    for _ in 0..300 {
        if let Some(c) = a.cache.read().await.get("streams")
            && dir.path().join("streams.json").exists()
        {
            got = Some(c.clone());
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    poller.abort();
    server.abort();
    let c = got.expect("streams cache written");
    let entries: Vec<Status> = serde_json::from_value(c.data["entries"].clone()).unwrap();
    let by = |id: &str| entries.iter().find(|s| s.id == id).unwrap().clone();
    assert!(by("iss").live);
    assert_eq!(by("iss").video_id.as_deref(), Some("ROboUHfPUrU"));
    assert!(!by("dark").live && by("dark").error.is_none());
    assert!(!by("broken").live);
    assert_eq!(by("broken").error.as_deref(), Some("HTTP 429"));
    assert_eq!(by("starbase").video_id.as_deref(), Some("mhJRzQsLZGg"));
    assert!(!by("gone").live);
    assert_eq!(c.error, None);
    assert!(dir.path().join("streams.json").exists());
    let mut map = BTreeMap::new();
    map.insert("streams".into(), c);
    let v = streams::pick(&map, Utc::now(), &cfg);
    assert!(["iss", "starbase"].contains(&v["id"].as_str().unwrap()));
}

#[test]
fn example_config_streams_match_defaults() {
    let c = Config::load(Some(
        concat!(env!("CARGO_MANIFEST_DIR"), "/wallhub.example.toml").into(),
    ))
    .unwrap();
    assert_eq!(c.streams.entries, StreamsConfig::default().entries);
}
