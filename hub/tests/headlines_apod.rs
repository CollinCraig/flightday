use axum::{
    body::{Body, to_bytes},
    http::{Request, StatusCode},
};
use chrono::{NaiveDate, Utc};
use omarchy_wall::{
    apod,
    headlines::{self, HeadlinesConfig, Item, merge, parse_feed, sanitize},
    hub::{App, Cached, Config, router},
};
use serde_json::{Value, json};
use tower::ServiceExt;

const RSS: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:media="http://search.yahoo.com/mrss/">
<channel><title>Synthetic</title><link>https://example.org/</link>
<item>
  <title><![CDATA[Storm &amp; flood <b>warning</b> issued]]></title>
  <description><![CDATA[<p>Rain&nbsp;expected <script>alert(1)</script>&#8212; stay safe.</p><img src='https://example.org/pixel.png' />]]></description>
  <pubDate>Fri, 13 Nov 2026 17:36:46 -0500</pubDate>
  <link>https://example.org/a?utm=rss&amp;x=1</link>
  <media:thumbnail url="https://example.org/t.jpg"/>
</item>
<item>
  <title>Older story</title>
  <pubDate>Fri, 13 Nov 2026 08:00:00 GMT</pubDate>
  <guid isPermaLink="true">https://example.org/b</guid>
  <content:encoded><![CDATA[<p>Only in content</p>]]></content:encoded>
</item>
<item><title>No link at all</title></item>
<item><title>Bad scheme</title><link>javascript:alert(1)</link></item>
</channel></rss>"#;

const ATOM: &str = r#"<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom"><title>Atom synthetic</title>
<entry>
  <title type="html">Atom &lt;em&gt;headline&lt;/em&gt;</title>
  <link rel="self" href="https://example.net/self"/>
  <link rel="alternate" href="https://example.net/story"/>
  <updated>2026-11-14T01:00:00Z</updated>
  <published>2026-11-13T23:00:00Z</published>
  <summary>Short &amp; sweet</summary>
</entry>
</feed>"#;

#[test]
fn rss_items_are_sanitized_and_validated() {
    let items = parse_feed(RSS.as_bytes(), "Synthetic").unwrap();
    assert_eq!(items.len(), 2, "linkless and non-http items dropped");
    let a = &items[0];
    assert_eq!(a.title, "Storm & flood warning issued");
    assert_eq!(a.source, "Synthetic");
    assert_eq!(a.url, "https://example.org/a?utm=rss&x=1");
    assert_eq!(
        a.published_at.unwrap().to_rfc3339(),
        "2026-11-13T22:36:46+00:00"
    );
    let summary = a.summary.as_deref().unwrap();
    assert!(
        !summary.contains('<') && !summary.contains("pixel"),
        "{summary}"
    );
    assert!(summary.starts_with("Rain expected") && summary.contains("— stay safe."));
    assert_eq!(items[1].url, "https://example.org/b");
    assert_eq!(items[1].summary.as_deref(), Some("Only in content"));
}

#[test]
fn atom_entries_use_alternate_link_and_published() {
    let items = parse_feed(ATOM.as_bytes(), "Atom").unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].title, "Atom headline");
    assert_eq!(items[0].url, "https://example.net/story");
    assert_eq!(
        items[0].published_at.unwrap().to_rfc3339(),
        "2026-11-13T23:00:00+00:00"
    );
    assert_eq!(items[0].summary.as_deref(), Some("Short & sweet"));
}

#[test]
fn non_feeds_and_garbage_are_errors() {
    assert!(
        parse_feed(
            b"<!DOCTYPE html><html><body>Just a moment...</body></html>",
            "x"
        )
        .is_err()
    );
    assert!(parse_feed(b"", "x").is_err());
    assert!(parse_feed(b"{\"json\":true}", "x").is_err());
}

#[test]
fn sanitize_bounds_length_and_decodes_entities() {
    assert_eq!(
        sanitize("a &amp;&lt;b&gt; &#x27;c&#39; &unknown; &", 100),
        "a &<b> 'c' &unknown; &"
    );
    let long = "word ".repeat(200);
    let s = sanitize(&long, 50);
    assert!(s.chars().count() <= 50 && s.ends_with('…'));
}

fn item(source: &str, title: &str, url: &str, hour: u32) -> Item {
    Item {
        id: headlines::item_id(url),
        title: title.into(),
        source: source.into(),
        published_at: Some(
            NaiveDate::from_ymd_opt(2026, 11, 13)
                .unwrap()
                .and_hms_opt(hour, 0, 0)
                .unwrap()
                .and_utc(),
        ),
        url: url.into(),
        summary: None,
    }
}

#[test]
fn merge_dedupes_caps_and_shares_between_sources() {
    let busy: Vec<Item> = (0..12)
        .map(|h| {
            item(
                "Busy",
                &format!("Busy {h}"),
                &format!("https://busy.example/{h}"),
                h,
            )
        })
        .collect();
    let quiet = vec![
        // Same story as Busy 11 by URL (tracking query/www differ) and by title.
        item(
            "Quiet",
            "Different title",
            "https://www.busy.example/11?at_medium=RSS",
            23,
        ),
        item("Quiet", "BUSY 10!", "https://quiet.example/x", 22),
        item("Quiet", "Quiet unique", "https://quiet.example/y", 1),
    ];
    let out = merge(&[busy, quiet], 10);
    assert_eq!(out.len(), 10);
    assert!(
        out.iter().any(|i| i.title == "Quiet unique"),
        "quiet source not crowded out"
    );
    let mut urls: Vec<_> = out.iter().map(|i| i.url.clone()).collect();
    urls.sort();
    urls.dedup();
    assert_eq!(urls.len(), 10);
    let mut titles: Vec<String> = out
        .iter()
        .map(|i| {
            i.title
                .to_lowercase()
                .replace(|c: char| !c.is_alphanumeric(), "")
        })
        .collect();
    titles.sort();
    titles.dedup();
    assert_eq!(titles.len(), 10, "one copy per story title");
    assert!(
        !out.iter().any(|i| i.title == "Different title"),
        "URL duplicate dropped"
    );
    assert!(
        out.windows(2)
            .all(|w| w[0].published_at >= w[1].published_at)
    );
}

#[test]
fn headlines_config_defaults_and_bounds() {
    let d = HeadlinesConfig::default();
    assert_eq!(d.feeds.len(), 3);
    assert!(d.validate().is_ok());
    assert!((900..=1800).contains(&d.ttl_seconds));
    let c: Config = toml::from_str(
        r#"[headlines]
max_items = 8
feeds = [{ name = "Only", url = "https://example.org/rss" }]"#,
    )
    .unwrap();
    assert_eq!(c.headlines.max_items, 8);
    assert_eq!(c.headlines.ttl_seconds, 1200);
    let bad = HeadlinesConfig {
        feeds: vec![headlines::Feed {
            name: "x".into(),
            url: "http://example.org".into(),
            ..Default::default()
        }],
        ..Default::default()
    };
    assert!(bad.validate().is_err(), "plain http rejected");
    assert!(toml::from_str::<Config>("[headlines]\nbogus = 1").is_err());
}

#[test]
fn apod_placeholder_is_rejected() {
    let placeholder = json!({"date":"2026-11-14","explanation":"real text","hdurl":"https://science.nasa.gov/wp-content/themes/nasa-child/assets/images/nasa-logo@2x.png","media_type":"image","service_version":"v1","title":"NASA Science","url":"https://science.nasa.gov/wp-content/themes/nasa-child/assets/images/nasa-logo@2x.png"});
    assert!(apod::normalize(&placeholder).is_err());
    assert!(apod::normalize(&json!({"code":500,"msg":"Internal Service Error"})).is_err());
    let good = json!({"date":"2026-11-14","title":"NGC 206","media_type":"image","url":"https://apod.nasa.gov/apod/image/x.jpg","service_version":"v1"});
    let n = apod::normalize(&good).unwrap();
    assert_eq!(n["source"], "apod");
    assert!(n.get("service_version").is_none());
}

#[test]
fn apod_video_uses_thumbnail() {
    let video = json!({"date":"2026-11-10","title":"Eclipse video","media_type":"video","url":"https://www.youtube.com/embed/abc","thumbnail_url":"https://img.youtube.com/vi/abc/0.jpg"});
    let n = apod::normalize(&video).unwrap();
    assert_eq!(n["media_type"], "image");
    assert_eq!(n["original_media_type"], "video");
    assert_eq!(n["url"], "https://img.youtube.com/vi/abc/0.jpg");
    assert_eq!(n["video_url"], "https://www.youtube.com/embed/abc");
    let no_thumb = json!({"date":"2026-11-10","title":"V","media_type":"video","url":"https://www.youtube.com/embed/abc"});
    assert!(apod::normalize(&no_thumb).is_err());
    assert!(
        apod::normalize(&json!({"title":"Other","media_type":"other","url":"https://x"})).is_err()
    );
}

#[test]
fn image_library_fallback_is_apod_shaped_and_daily_stable() {
    let entry = |id: &str| {
        json!({"data":[{"media_type":"image","nasa_id":id,"title":format!("Nebula {id}"),"description":"<b>Gas</b> &amp; dust","secondary_creator":"NASA/JPL"}],"links":[
        {"href":format!("https://images-assets.nasa.gov/image/{id}/{id}~thumb.jpg")},
        {"href":format!("https://images-assets.nasa.gov/image/{id}/{id}~large.jpg")},
        {"href":format!("https://images-assets.nasa.gov/image/{id}/{id}~orig.jpg")}]})
    };
    let search = json!({"collection":{"items":[entry("A"),entry("B"),{"data":[{"media_type":"video","title":"skip"}],"links":[]}]}});
    let day = NaiveDate::from_ymd_opt(2026, 11, 14).unwrap();
    let a = apod::from_image_library(&search, day).unwrap();
    assert_eq!(a, apod::from_image_library(&search, day).unwrap());
    assert_ne!(
        a["nasa_id"],
        apod::from_image_library(&search, day.succ_opt().unwrap()).unwrap()["nasa_id"]
    );
    assert_eq!(a["media_type"], "image");
    assert_eq!(a["source"], "nasa-images");
    assert_eq!(a["fallback"], true);
    assert!(a["url"].as_str().unwrap().ends_with("~large.jpg"));
    assert!(a["hdurl"].as_str().unwrap().ends_with("~orig.jpg"));
    assert_eq!(a["explanation"], "Gas & dust");
    assert_eq!(a["copyright"], "NASA Image Library / NASA/JPL");
    assert!(apod::from_image_library(&json!({"collection":{"items":[]}}), day).is_none());
}

async fn get(app: App, uri: &str) -> (StatusCode, Value) {
    let r = router(app)
        .unwrap()
        .oneshot(Request::get(uri).body(Body::empty()).unwrap())
        .await
        .unwrap();
    let status = r.status();
    let body = to_bytes(r.into_body(), 1 << 20).await.unwrap();
    (status, serde_json::from_slice(&body).unwrap())
}

#[tokio::test]
async fn headlines_route_envelope_and_openapi() {
    let dir = tempfile::tempdir().unwrap();
    let app = App::new(Config {
        data_dir: dir.path().into(),
        ..Default::default()
    })
    .await
    .unwrap();
    let (s, _) = get(app.clone(), "/v1/headlines").await;
    assert_eq!(s, StatusCode::SERVICE_UNAVAILABLE);
    let items = parse_feed(RSS.as_bytes(), "Synthetic").unwrap();
    app.cache.write().await.insert(
        "headlines".into(),
        Cached {
            data: json!({"items":items,"sources":[{"name":"Synthetic","ok":true}]}),
            fetched_at: Some(Utc::now()),
            next_attempt: Utc::now(),
            error: None,
            ttl_seconds: 1200,
        },
    );
    let (s, v) = get(app.clone(), "/v1/headlines").await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["stale"], false);
    assert_eq!(
        v["data"]["items"][0]["title"],
        "Storm & flood warning issued"
    );
    assert_eq!(v["data"]["items"][0]["source"], "Synthetic");
    assert!(v["data"]["items"][0]["published_at"].is_string());
    assert!(v["data"]["items"][1].get("summary").is_some());
    for k in [
        "fetched_at",
        "next_attempt",
        "error",
        "ttl_seconds",
        "stale",
    ] {
        assert!(v.get(k).is_some(), "{k}");
    }
    let (_, api) = get(app, "/openapi.json").await;
    assert!(api["paths"]["/v1/headlines"]["get"].is_object());
    assert!(api["paths"]["/v1/apod"]["get"].is_object());
}
