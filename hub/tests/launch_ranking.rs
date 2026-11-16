use axum::{
    body::{Body, to_bytes},
    http::Request,
};
use chrono::{Duration, Utc};
use omarchy_wall::{
    home::Home,
    hub::{App, Cached, Config, router},
    launch_rank::significance,
    prefs::{Prefs, featured, featured_with_home},
};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use tower::ServiceExt;
fn launch(id: &str, name: &str, provider: &str) -> Value {
    json!({"id":id,"name":name,"net":Utc::now()+Duration::hours(2),"launch_service_provider":{"name":provider},"status":{"id":1}})
}
fn cache(rows: Vec<Value>) -> BTreeMap<String, Cached> {
    BTreeMap::from([(
        "launches".into(),
        Cached {
            data: json!({"results":rows}),
            fetched_at: Some(Utc::now()),
            next_attempt: Utc::now(),
            error: None,
            ttl_seconds: 1800,
        },
    )])
}
fn selected(p: &Prefs, rows: Vec<Value>) -> Value {
    featured(p, &cache(rows), Utc::now(), 6)["selected"]["id"].clone()
}
#[test]
fn tiers_equal_partners_country_metadata_and_unknown() {
    for (provider, name, tier) in [
        ("SpaceX", "Starlink", 1),
        ("NASA", "Science", 1),
        ("Blue Origin", "New Shepard", 2),
        ("ULA", "Project Kuiper", 2),
        ("ULA", "Atlas V", 3),
        ("Firefly", "Alpha", 3),
        ("Northrop Grumman", "Antares", 3),
        ("Relativity", "Terran", 3),
        ("ISRO", "Science", 4),
    ] {
        assert_eq!(
            significance(&launch("x", name, provider), None).priority_tier,
            tier,
            "{provider}/{name}"
        );
    }
    let mut l = launch("x", "Electron", "Rocket Lab");
    l["pad"] = json!({"location":{"country_code":"USA"}});
    assert_eq!(significance(&l, None).priority_tier, 3);
    l["pad"]["location"]["country_code"] = json!("NZL");
    assert_eq!(significance(&l, None).priority_tier, 4);
    l["launch_service_provider"]["countries"] = json!([{"iso_3166_1_alpha_3":"USA"}]);
    assert_eq!(significance(&l, None).priority_tier, 3);
    let mut nasa = launch("x", "Science", "ULA");
    nasa["mission"] = json!({"agencies":[{"abbrev":"NASA"}]});
    assert_eq!(significance(&nasa, None).priority_tier, 1);
    assert_eq!(significance(&json!({}), None).priority_tier, 4);
}
#[test]
fn significance_order_and_routine_batches() {
    for (name, score) in [
        ("Crew-12", 80),
        ("Starship Flight Test", 70),
        ("Artemis III", 60),
        ("Maiden flight", 50),
        ("Falcon Heavy", 40),
        ("Routine payload", 10),
        ("Starlink batch", 0),
        ("New Glenn Kuiper batch", 0),
        ("Kuiper maiden flight", 50),
    ] {
        assert_eq!(
            significance(&launch("x", name, "NASA"), None).significance_score,
            score,
            "{name}"
        );
    }
    let mut v = launch("x", "Uncrewed Artemis test", "NASA");
    v["mission"] = json!({"type":"Human Exploration"});
    assert_eq!(significance(&v, None).significance_score, 60);
    v["rocket"] = json!({"spacecraft_stage":{"launch_crew":[{"astronaut":{"name":"synthetic"}}]}});
    assert_eq!(significance(&v, None).significance_score, 80);
    let mut webcast = launch("w", "Payload", "SpaceX");
    webcast["vidURLs"] = json!([{"url":"https://example.test/watch"}]);
    assert_eq!(significance(&webcast, None).significance_score, 20);
}
#[test]
fn cape_bonus_requires_home_and_location_evidence() {
    let home = Home {
        lat: 28.0,
        lon: -81.0,
        elevation: 0.0,
        time_zone: None,
    };
    let mut l = launch("c", "Payload", "SpaceX");
    l["pad"] = json!({"name":"LC-39A","latitude":"28.6","longitude":"-80.6","location":{"name":"Kennedy Space Center"}});
    assert_eq!(significance(&l, Some(&home)).significance_score, 30);
    assert_eq!(significance(&l, None).significance_score, 10);
    let far = Home {
        lat: 45.0,
        lon: 10.0,
        ..home.clone()
    };
    assert_eq!(significance(&l, Some(&far)).significance_score, 10);
    l["name"] = json!("Starlink batch");
    assert_eq!(significance(&l, Some(&home)).significance_score, 0);
    l["name"] = json!("Payload");
    l["pad"]["latitude"] = Value::Null;
    assert_eq!(significance(&l, Some(&home)).significance_score, 10);
}
#[test]
fn tiers_then_significance_then_time_with_pref_overrides() {
    let p = Prefs::default();
    let mut routine = launch("routine", "Starlink", "SpaceX");
    let mut crew = launch("crew", "Crew-12", "NASA");
    crew["net"] = json!(Utc::now() + Duration::days(2));
    routine["net"] = json!(Utc::now() + Duration::minutes(5));
    assert_eq!(
        selected(&p, vec![routine.clone(), crew.clone()]),
        "launch:crew"
    );
    let blue = launch("blue", "Crewed New Shepard", "Blue Origin");
    assert_eq!(
        selected(&p, vec![blue.clone(), routine.clone()]),
        "launch:routine"
    );
    let mut override_p = p.clone();
    override_p.priorities.swap(0, 1);
    assert_eq!(
        selected(&override_p, vec![blue.clone(), routine.clone()]),
        "launch:blue"
    );
    override_p.priorities = vec!["starlink".into(), "others".into()];
    assert_eq!(
        selected(&override_p, vec![crew.clone(), routine.clone()]),
        "launch:routine"
    );
    let mut pin = p.clone();
    pin.pinned_mission_id = Some("launch:blue".into());
    assert_eq!(
        selected(&pin, vec![blue.clone(), crew.clone()]),
        "launch:blue"
    );
    pin.hidden_providers = vec!["blue origin".into()];
    assert_eq!(
        selected(&pin, vec![blue.clone(), crew.clone()]),
        "launch:crew"
    );
    let mut live = blue;
    live["webcast_live"] = json!(true);
    assert_eq!(selected(&p, vec![live, crew.clone()]), "launch:blue");
    let mut earlier = crew.clone();
    earlier["id"] = json!("earlier");
    earlier["net"] = json!(Utc::now() + Duration::days(1));
    assert_eq!(selected(&p, vec![crew, earlier]), "launch:earlier");
    let mut non_us = launch("foreign", "Crewed mission", "Other");
    non_us["net"] = json!(Utc::now() + Duration::days(1));
    let early = launch("early", "Routine", "Other");
    assert_eq!(selected(&p, vec![non_us, early]), "launch:early");
}
#[tokio::test]
async fn rest_and_featured_expose_same_score_without_mutating_cache() {
    let dir = tempfile::tempdir().unwrap();
    let home = Home {
        lat: 28.0,
        lon: -81.0,
        elevation: 0.0,
        time_zone: None,
    };
    let app = App::new(Config {
        data_dir: dir.path().into(),
        home: Some(home.clone()),
        ..Default::default()
    })
    .await
    .unwrap();
    let mut l = launch("x", "Payload", "SpaceX");
    l["pad"] = json!({"latitude":28.6,"longitude":-80.6,"location":{"name":"Cape Canaveral"}});
    *app.cache.write().await = cache(vec![l]);
    let routes = router(app.clone()).unwrap();
    for url in ["/v1/launches", "/v1/launches/featured"] {
        let r = routes
            .clone()
            .oneshot(Request::builder().uri(url).body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(r.status(), 200);
        let v: Value =
            serde_json::from_slice(&to_bytes(r.into_body(), 100000).await.unwrap()).unwrap();
        let item = if url.ends_with("featured") {
            &v["selected"]["data"]
        } else {
            &v["data"]["results"][0]
        };
        assert_eq!(item["priority_tier"], 1);
        assert_eq!(item["significance_score"], 30);
        assert!(
            item["significance_reason"]
                .as_str()
                .unwrap()
                .contains("heuristic")
        );
    }
    assert!(
        app.cache.read().await["launches"].data["results"][0]
            .get("significance_score")
            .is_none()
    );
    let f = featured_with_home(
        &Prefs::default(),
        &*app.cache.read().await,
        Utc::now(),
        6,
        Some(&home),
    );
    assert_eq!(f["selected"]["data"]["significance_score"], 30);
}
#[test]
fn global_tweaks_boost_and_demote_launches_below_pins() {
    let rows = || {
        vec![
            launch("a", "Starlink Group", "SpaceX"),
            launch("b", "Electron | Mission", "Rocket Lab"),
        ]
    };
    let mut p = Prefs::default();
    assert_eq!(selected(&p, rows()), "launch:a");
    p.global.launch_priority_tweaks.boost = vec!["rocket lab".into()];
    assert_eq!(selected(&p, rows()), "launch:b");
    p.global.launch_priority_tweaks.boost.clear();
    p.global.launch_priority_tweaks.demote = vec!["spacex:starlink".into()];
    assert_eq!(selected(&p, rows()), "launch:b");
    p.pinned_mission_id = Some("launch:a".into());
    assert_eq!(selected(&p, rows()), "launch:a");
}
