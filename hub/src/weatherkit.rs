//! Apple next-hour rain. Only the poller fetches; reads never spend API calls.
use crate::{
    home::Home,
    hub::{App, atomic, bounded, retry_after},
};
use axum::{Json, extract::State as AxumState};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD as B64};
use chrono::{DateTime, SecondsFormat, Utc};
use p256::{
    ecdsa::{Signature, SigningKey, signature::Signer},
    pkcs8::DecodePrivateKey,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{path::Path, time::Duration};

pub const TTL: i64 = 300;
const ATTRIBUTION: &str = "https://weatherkit.apple.com/legal-attribution.html";
#[derive(Clone, Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    pub key_file: Option<std::path::PathBuf>,
    pub team_id: String,
    pub key_id: String,
    pub service_id: String,
    pub country_code: String,
}
impl Config {
    fn configured(&self) -> bool {
        !self.team_id.is_empty()
            && !self.key_id.is_empty()
            && !self.service_id.is_empty()
            && self.country_code.len() == 2
            && self.country_code.bytes().all(|c| c.is_ascii_uppercase())
    }
}

#[derive(Clone, Serialize, Deserialize)]
struct Minute {
    t: DateTime<Utc>,
    intensity_mm_h: f64,
    chance: f64,
}
#[derive(Clone, Serialize, Deserialize)]
struct Forecast {
    as_of: DateTime<Utc>,
    minutes: Vec<Minute>,
}
#[derive(Clone, Serialize, Deserialize)]
pub struct State {
    home_id: String,
    fetched_at: Option<DateTime<Utc>>,
    next_attempt: DateTime<Utc>,
    forecast: Option<Forecast>,
}
impl Default for State {
    fn default() -> Self {
        Self {
            home_id: String::new(),
            fetched_at: None,
            next_attempt: Utc::now(),
            forecast: None,
        }
    }
}
pub async fn load(dir: &Path) -> State {
    tokio::fs::read(dir.join("weather_nowcast.json"))
        .await
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
        .unwrap_or_default()
}
fn home_id(home: &Home) -> String {
    format!("{:x}", Sha256::digest(format!("{},{}", home.lat, home.lon)))
}
fn unavailable() -> Value {
    json!({"source":"apple","summary":null,"unavailable":true})
}
fn iso(t: DateTime<Utc>) -> String {
    t.to_rfc3339_opts(SecondsFormat::Secs, true)
}

/// Apple rates are mm/hour: a comparable 15-minute amount is rate / 4.
fn wet(m: &Minute) -> bool {
    m.intensity_mm_h / 4.0 >= 0.1
}
fn intensity(m: &Minute) -> &'static str {
    let amount = m.intensity_mm_h / 4.0;
    if amount < 1.0 {
        "light"
    } else if amount <= 4.0 {
        "moderate"
    } else {
        "heavy"
    }
}
fn summary(minutes: &[Minute], now: DateTime<Utc>) -> Option<String> {
    let first = minutes.first()?;
    if first.t > now {
        return None;
    }
    if wet(first) {
        if let Some(end) = minutes.iter().find(|m| !wet(m)) {
            let duration = ((end.t - now).num_seconds() as f64 / 60.0).ceil().max(1.0) as i64;
            return Some(format!(
                "Rain for the next {duration} min, ending ~{}",
                iso(end.t)
            ));
        }
        let end = minutes.last()?.t + chrono::Duration::minutes(1);
        let duration = ((end - now).num_seconds() as f64 / 60.0).ceil().max(1.0) as i64;
        Some(format!("Rain for at least the next {duration} min"))
    } else {
        let start = minutes.iter().find(|m| wet(m))?;
        Some(format!(
            "Rain starting ~{} · {}",
            iso(start.t),
            intensity(start)
        ))
    }
}

fn render(state: &State, home: Option<&Home>, now: DateTime<Utc>) -> Value {
    if !home.is_some_and(|h| h.valid() && home_id(h) == state.home_id)
        || !state
            .fetched_at
            .is_some_and(|t| (0..TTL).contains(&(now - t).num_seconds()))
    {
        return unavailable();
    }
    let Some(forecast) = &state.forecast else {
        return unavailable();
    };
    let minutes: Vec<_> = forecast
        .minutes
        .iter()
        .filter(|m| {
            m.t + chrono::Duration::minutes(1) > now && m.t < now + chrono::Duration::hours(1)
        })
        .take(60)
        .cloned()
        .collect();
    if minutes.is_empty() || minutes[0].t > now {
        return unavailable();
    }
    json!({"source":"apple","as_of":forecast.as_of,"summary":summary(&minutes, now),"minutes":minutes,"attribution_url":ATTRIBUTION})
}
pub async fn view(app: &App) -> Value {
    if !app.config.weatherkit.configured() || app.config.weatherkit.key_file.is_none() {
        return unavailable();
    }
    let home = app.home.read().await.clone();
    render(&*app.nowcast.read().await, home.as_ref(), Utc::now())
}
#[utoipa::path(get,path="/v1/weather/nowcast",responses((status=200,body=Value,description="Apple next-hour rain, or {source:apple,summary:null,unavailable:true}. Public like headlines/background. ISO times; chance 0-1; intensity mm/hour. Apple Weather attribution required.")))]
pub async fn endpoint(AxumState(app): AxumState<App>) -> Json<Value> {
    Json(view(&app).await)
}

fn normalize(raw: &Value, now: DateTime<Utc>) -> Option<Forecast> {
    let next = &raw["forecastNextHour"];
    let as_of = next["metadata"]["readTime"]
        .as_str()
        .and_then(|s| s.parse::<DateTime<Utc>>().ok())
        .unwrap_or(now);
    if (now - as_of).num_seconds() > 600 || as_of > now + chrono::Duration::minutes(5) {
        return None;
    }
    // Missing, empty, invalid, out-of-order or gapped data is unknown, never dry.
    let mut minutes = Vec::new();
    for m in next["minutes"].as_array()? {
        let t = m["startTime"].as_str()?.parse::<DateTime<Utc>>().ok()?;
        if t + chrono::Duration::minutes(1) <= now || t >= now + chrono::Duration::hours(1) {
            continue;
        }
        let rate = m["precipitationIntensity"].as_f64()?;
        let chance = m["precipitationChance"].as_f64()?;
        if !rate.is_finite() || rate < 0.0 || !(0.0..=1.0).contains(&chance) {
            return None;
        }
        if minutes
            .last()
            .is_some_and(|m: &Minute| t - m.t != chrono::Duration::minutes(1))
        {
            return None;
        }
        minutes.push(Minute {
            t,
            intensity_mm_h: rate,
            chance,
        });
        if minutes.len() == 60 {
            break;
        }
    }
    if minutes.is_empty() || minutes[0].t > now {
        return None;
    }
    Some(Forecast { as_of, minutes })
}

/// ES256 JWT uses the 64-byte JOSE signature (r || s), never DER.
fn jwt(pem: &str, now: DateTime<Utc>, config: &Config) -> Option<String> {
    let (team, key_id, service) = (&config.team_id, &config.key_id, &config.service_id);
    let key = SigningKey::from(p256::SecretKey::from_pkcs8_pem(pem).ok()?);
    let header = json!({"alg":"ES256","kid":key_id,"id":format!("{team}.{service}")});
    let claims = json!({"iss":team,"iat":now.timestamp(),"exp":now.timestamp()+3600,"sub":service});
    let input = format!(
        "{}.{}",
        B64.encode(header.to_string()),
        B64.encode(claims.to_string())
    );
    let signature: Signature = key.sign(input.as_bytes());
    Some(format!("{input}.{}", B64.encode(signature.to_bytes())))
}
async fn fetch(app: &App, url: &str, key_path: &Path) -> Result<Forecast, i64> {
    let pem = tokio::fs::read_to_string(key_path).await.map_err(|_| TTL)?;
    let token = jwt(&pem, Utc::now(), &app.config.weatherkit).ok_or(TTL)?;
    let response = app
        .client
        .get(url)
        .bearer_auth(token)
        .send()
        .await
        .map_err(|_| TTL)?;
    let retry = response
        .headers()
        .get("retry-after")
        .and_then(|h| h.to_str().ok())
        .map(retry_after)
        .unwrap_or(0)
        .clamp(TTL as u64, 604800) as i64;
    if !response.status().is_success() {
        return Err(retry);
    }
    let bytes = bounded(response, 1024 * 1024).await.map_err(|_| TTL)?;
    let raw: Value = serde_json::from_slice(&bytes).map_err(|_| TTL)?;
    normalize(&raw, Utc::now()).ok_or(TTL)
}

/// Persist an attempt reservation before network I/O. Restarts and request bursts cannot
/// bypass the five-minute floor. Persistence failure spends no API call.
async fn refresh(app: &App, home: &Home, url: &str, key_path: &Path) {
    let path = app.config.data_dir.join("weather_nowcast.json");
    let mut state = app.nowcast.write().await;
    let now = Utc::now();
    if state.next_attempt > now {
        return;
    }
    state.next_attempt = now + chrono::Duration::seconds(TTL);
    if atomic(&path, &serde_json::to_vec(&*state).unwrap())
        .await
        .is_err()
    {
        state.forecast = None;
        eprintln!("WeatherKit attempt reservation failed");
        return;
    }
    drop(state);
    let result = fetch(app, url, key_path).await;
    let mut state = app.nowcast.write().await;
    state.home_id = home_id(home);
    state.fetched_at = Some(Utc::now());
    state.next_attempt =
        Utc::now() + chrono::Duration::seconds(result.as_ref().err().copied().unwrap_or(TTL));
    state.forecast = result.ok();
    if atomic(&path, &serde_json::to_vec(&*state).unwrap())
        .await
        .is_err()
    {
        eprintln!("WeatherKit cache persistence failed");
    }
}

fn changed(before: &Value, after: &Value) -> bool {
    before["summary"] != after["summary"] || before["unavailable"] != after["unavailable"]
}
fn broadcast(app: &App, previous: &Value, value: &Value) {
    if changed(previous, value) {
        let _ = app.tx.send(json!({"topic":"weather_nowcast","data":value}));
    }
}
pub async fn poll(app: App) {
    let Some(key_path) = app.config.weatherkit.key_file.clone() else {
        return;
    };
    if !app.config.weatherkit.configured() {
        return;
    }
    let mut previous = Value::Null;
    loop {
        if let Some(home) = app.home.read().await.clone().filter(Home::valid) {
            let url = format!(
                "https://weatherkit.apple.com/api/v1/weather/en/{}/{}?dataSets=forecastNextHour&countryCode={}",
                home.lat, home.lon, app.config.weatherkit.country_code
            );
            refresh(&app, &home, &url, &key_path).await;
        }
        let value = view(&app).await;
        broadcast(&app, &previous, &value);
        previous = value;
        tokio::time::sleep(Duration::from_secs(5)).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const TEAM: &str = "TESTTEAM";
    const KEY: &str = "TESTKEY";
    const SERVICE: &str = "app.example.weather";
    fn config() -> Config {
        Config {
            key_file: Some("synthetic.p8".into()),
            team_id: TEAM.into(),
            key_id: KEY.into(),
            service_id: SERVICE.into(),
            country_code: "US".into(),
        }
    }
    use axum::{
        Router,
        body::Body,
        http::{Request, StatusCode},
        routing::get,
    };
    use futures_util::StreamExt;
    use p256::{ecdsa::signature::Verifier, pkcs8::EncodePrivateKey};
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    use tower::ServiceExt;

    fn home() -> Home {
        Home {
            lat: 40.0,
            lon: -75.0,
            elevation: 0.0,
            time_zone: None,
        }
    }
    fn now() -> DateTime<Utc> {
        "2026-11-14T15:00:00Z".parse().unwrap()
    }
    fn fixture(now: DateTime<Utc>, rate: impl Fn(usize) -> f64) -> Value {
        let start = DateTime::from_timestamp(now.timestamp() / 60 * 60, 0).unwrap();
        json!({"forecastNextHour":{"metadata":{"readTime":now},"minutes":(0..65).map(|i|json!({
            "startTime":start+chrono::Duration::minutes(i as i64),"precipitationIntensity":rate(i),"precipitationChance":0.75
        })).collect::<Vec<_>>()}})
    }
    fn state(raw: &Value, now: DateTime<Utc>) -> State {
        State {
            home_id: home_id(&home()),
            fetched_at: Some(now),
            next_attempt: now + chrono::Duration::seconds(TTL),
            forecast: normalize(raw, now),
        }
    }
    fn synthetic_key() -> (p256::SecretKey, String) {
        let key = p256::SecretKey::from_slice(&[7u8; 32]).unwrap();
        let pem = key.to_pkcs8_pem(Default::default()).unwrap().to_string();
        (key, pem)
    }
    async fn app(dir: &Path) -> App {
        App::new(crate::hub::Config {
            data_dir: dir.into(),
            home: Some(home()),
            weatherkit: config(),
            ..Default::default()
        })
        .await
        .unwrap()
    }

    #[test]
    fn jwt_has_required_apple_header_claims_and_valid_jose_signature() {
        let (key, pem) = synthetic_key();
        let token = jwt(&pem, now(), &config()).unwrap();
        let parts: Vec<_> = token.split('.').collect();
        let decode = |s: &str| serde_json::from_slice::<Value>(&B64.decode(s).unwrap()).unwrap();
        assert_eq!(
            decode(parts[0]),
            json!({"alg":"ES256","kid":KEY,"id":format!("{TEAM}.{SERVICE}")})
        );
        let claims = decode(parts[1]);
        assert_eq!(claims["iss"], TEAM);
        assert_eq!(claims["sub"], SERVICE);
        assert_eq!(claims["iat"], now().timestamp());
        assert_eq!(claims["exp"], now().timestamp() + 3600);
        let sig = Signature::from_slice(&B64.decode(parts[2]).unwrap()).unwrap();
        p256::ecdsa::VerifyingKey::from(&SigningKey::from(key))
            .verify(format!("{}.{}", parts[0], parts[1]).as_bytes(), &sig)
            .unwrap();
        assert!(jwt("not a key", now(), &config()).is_none());
    }

    #[test]
    fn rates_use_fifteen_minute_equivalents_and_boundary_bands() {
        for (rate, wet_expected, band) in [
            (0.3999, false, "light"),
            (0.4, true, "light"),
            (3.999, true, "light"),
            (4.0, true, "moderate"),
            (16.0, true, "moderate"),
            (16.001, true, "heavy"),
        ] {
            let m = Minute {
                t: now(),
                intensity_mm_h: rate,
                chance: 0.5,
            };
            assert_eq!(wet(&m), wet_expected, "{rate}");
            assert_eq!(intensity(&m), band, "{rate}");
        }
    }

    #[test]
    fn dry_start_ending_and_open_ended_summaries_have_iso_times() {
        for (raw, expected) in [
            (fixture(now(), |_| 0.0), None),
            (
                fixture(now(), |i| if i >= 15 { 0.4 } else { 0.0 }),
                Some("Rain starting ~2026-11-14T15:15:00Z · light"),
            ),
            (
                fixture(now(), |i| if i >= 15 { 4.0 } else { 0.0 }),
                Some("Rain starting ~2026-11-14T15:15:00Z · moderate"),
            ),
            (
                fixture(now(), |i| if i < 25 { 16.1 } else { 0.0 }),
                Some("Rain for the next 25 min, ending ~2026-11-14T15:25:00Z"),
            ),
            (
                fixture(now(), |_| 0.4),
                Some("Rain for at least the next 60 min"),
            ),
        ] {
            let value = render(&state(&raw, now()), Some(&home()), now());
            assert_eq!(value["summary"], json!(expected));
            assert_eq!(value["minutes"].as_array().unwrap().len(), 60);
            assert_eq!(value["minutes"][0]["chance"], 0.75);
            assert_eq!(value["attribution_url"], ATTRIBUTION);
            assert!(value.get("unavailable").is_none());
        }
    }

    #[test]
    fn missing_malformed_gapped_and_stale_forecasts_are_unavailable() {
        for raw in [
            json!({}),
            json!({"forecastNextHour":null}),
            json!({"forecastNextHour":{"minutes":[]}}),
        ] {
            assert_eq!(
                render(&state(&raw, now()), Some(&home()), now()),
                unavailable()
            );
        }
        let original = fixture(now(), |_| 1.0);
        for (field, bad) in [
            ("precipitationIntensity", json!(-0.1)),
            ("precipitationIntensity", Value::Null),
            ("precipitationChance", json!(1.01)),
            ("startTime", json!("bad")),
        ] {
            let mut raw = original.clone();
            raw["forecastNextHour"]["minutes"][10][field] = bad;
            assert!(normalize(&raw, now()).is_none());
        }
        for i in [0, 20] {
            let mut raw = original.clone();
            raw["forecastNextHour"]["minutes"]
                .as_array_mut()
                .unwrap()
                .remove(i);
            assert!(normalize(&raw, now()).is_none());
        }
        let mut raw = original.clone();
        raw["forecastNextHour"]["metadata"]["readTime"] =
            json!(now() - chrono::Duration::minutes(11));
        assert!(normalize(&raw, now()).is_none());
    }

    #[test]
    fn cache_expiry_home_changes_and_elapsed_minutes_fail_closed() {
        let state = state(&fixture(now(), |_| 0.0), now());
        assert_ne!(
            render(
                &state,
                Some(&home()),
                now() + chrono::Duration::seconds(299)
            ),
            unavailable()
        );
        assert_eq!(
            render(
                &state,
                Some(&home()),
                now() + chrono::Duration::seconds(300)
            ),
            unavailable()
        );
        assert_eq!(render(&state, None, now()), unavailable());
        let mut moved = home();
        moved.lat += 1.0;
        assert_eq!(render(&state, Some(&moved), now()), unavailable());
        let later = render(&state, Some(&home()), now() + chrono::Duration::seconds(90));
        assert_eq!(later["minutes"][0]["t"], "2026-11-14T15:01:00Z");
    }

    #[tokio::test]
    async fn fetch_is_cached_across_concurrent_reads_and_restart_and_errors_clear_data() {
        let dir = tempfile::tempdir().unwrap();
        let app = app(dir.path()).await;
        let key_path = dir.path().join("synthetic.p8");
        tokio::fs::write(&key_path, synthetic_key().1)
            .await
            .unwrap();
        let hits = Arc::new(AtomicUsize::new(0));
        let hit_count = hits.clone();
        let reply = Arc::new(tokio::sync::RwLock::new((
            StatusCode::OK,
            fixture(Utc::now(), |_| 0.0),
        )));
        let server_reply = reply.clone();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/", listener.local_addr().unwrap());
        let server = tokio::spawn(async move {
            axum::serve(
                listener,
                Router::new().route(
                    "/",
                    get(move |headers: axum::http::HeaderMap| {
                        let (hit_count, reply) = (hit_count.clone(), server_reply.clone());
                        async move {
                            assert!(
                                headers["authorization"]
                                    .to_str()
                                    .unwrap()
                                    .starts_with("Bearer ey")
                            );
                            hit_count.fetch_add(1, Ordering::SeqCst);
                            let (status, value) = reply.read().await.clone();
                            (status, [("retry-after", "900")], Json(value))
                        }
                    }),
                ),
            )
            .await
            .unwrap();
        });
        let h = home();
        tokio::join!(
            refresh(&app, &h, &url, &key_path),
            refresh(&app, &h, &url, &key_path)
        );
        assert_eq!(hits.load(Ordering::SeqCst), 1);
        assert!(view(&app).await.get("unavailable").is_none());
        let restarted = self::app(dir.path()).await;
        refresh(&restarted, &h, &url, &key_path).await;
        assert_eq!(hits.load(Ordering::SeqCst), 1);
        assert!(view(&restarted).await.get("unavailable").is_none());
        *reply.write().await = (StatusCode::TOO_MANY_REQUESTS, json!({}));
        app.nowcast.write().await.next_attempt = Utc::now();
        refresh(&app, &h, &url, &key_path).await;
        assert_eq!(view(&app).await, unavailable());
        assert!((app.nowcast.read().await.next_attempt - Utc::now()).num_seconds() >= 898);
        assert!(load(dir.path()).await.forecast.is_none());
        for value in [json!({}), json!({"forecastNextHour":{"minutes":[]}})] {
            *reply.write().await = (StatusCode::OK, value);
            app.nowcast.write().await.next_attempt = Utc::now();
            refresh(&app, &h, &url, &key_path).await;
            assert_eq!(view(&app).await, unavailable());
        }
        app.nowcast.write().await.next_attempt = Utc::now();
        let before = hits.load(Ordering::SeqCst);
        refresh(&app, &h, &url, &dir.path().join("missing.p8")).await;
        assert_eq!(hits.load(Ordering::SeqCst), before);
        assert_eq!(view(&app).await, unavailable());
        server.abort();
    }

    #[tokio::test]
    async fn reservation_storage_failure_makes_no_request() {
        let dir = tempfile::tempdir().unwrap();
        let app = app(dir.path()).await;
        tokio::fs::create_dir(dir.path().join("weather_nowcast.json"))
            .await
            .unwrap();
        refresh(&app, &home(), "http://127.0.0.1:1", Path::new("missing.p8")).await;
        assert!(app.nowcast.read().await.next_attempt > Utc::now());
        assert_eq!(view(&app).await, unavailable());
    }

    #[tokio::test]
    async fn public_endpoint_openapi_and_real_websocket_snapshot_and_changes() {
        let dir = tempfile::tempdir().unwrap();
        let app = app(dir.path()).await;
        let at = Utc::now();
        *app.nowcast.write().await = state(&fixture(at, |_| 0.0), at);
        let routes = crate::hub::router(app.clone()).unwrap();
        let response = routes
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/v1/weather/nowcast")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let value: Value = serde_json::from_slice(
            &axum::body::to_bytes(response.into_body(), 1 << 20)
                .await
                .unwrap(),
        )
        .unwrap();
        assert_eq!(value["source"], "apple");
        assert!(value["minutes"].as_array().unwrap().len() <= 60);
        let response = routes
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/openapi.json")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        let schema: Value = serde_json::from_slice(
            &axum::body::to_bytes(response.into_body(), 1 << 22)
                .await
                .unwrap(),
        )
        .unwrap();
        assert!(schema["paths"]["/v1/weather/nowcast"]["get"].is_object());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("ws://{}/v1/stream", listener.local_addr().unwrap());
        let server = tokio::spawn(async move {
            axum::serve(listener, routes).await.unwrap();
        });
        let (mut ws, _) = tokio_tungstenite::connect_async(url).await.unwrap();
        let message = tokio::time::timeout(Duration::from_secs(3), ws.next())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        let snapshot: Value = serde_json::from_str(message.to_text().unwrap()).unwrap();
        assert_eq!(snapshot["data"]["weather_nowcast"]["source"], "apple");
        let mut rx = app.tx.subscribe();
        let mut same = value.clone();
        same["as_of"] = json!(at + chrono::Duration::seconds(1));
        broadcast(&app, &value, &same);
        assert!(rx.try_recv().is_err());
        broadcast(&app, &value, &unavailable());
        let message = tokio::time::timeout(Duration::from_secs(3), ws.next())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        let event: Value = serde_json::from_str(message.to_text().unwrap()).unwrap();
        assert_eq!(
            event,
            json!({"topic":"weather_nowcast","data":unavailable()})
        );
        assert!(changed(
            &unavailable(),
            &json!({"source":"apple","summary":"Rain starting ~2026-11-14T15:15:00Z · light"})
        ));
        server.abort();
    }
}
