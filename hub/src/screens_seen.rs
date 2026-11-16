//! G1 active-contract heartbeats. No request values are logged or reflected in errors.
use crate::hub::{App, atomic};
use axum::{
    Json,
    body::Bytes,
    extract::{ConnectInfo, Path, State},
    http::{HeaderMap, StatusCode},
};
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    net::{IpAddr, SocketAddr},
    path::Path as FilePath,
};

pub const FILE: &str = "screens-seen.json";
pub type Store = BTreeMap<String, Entry>;
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Heartbeat {
    pub contract: u8,
    pub backend: Backend,
    pub app_version: String,
    pub platform: Option<Platform>,
    pub switch_state_seen: Option<SwitchState>,
    /// Which credential the client is using (HA-API-V3 §11 `final` gate).
    pub credential: Option<Credential>,
    /// Client capability level (1 = G1, 2 = switch-over client); the gate keys on this, not app_version.
    pub client_level: Option<u8>,
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Credential {
    Legacy,
    Screen,
    Person,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Backend {
    Legacy,
    V3,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Platform {
    Android,
    Web,
    Apple,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SwitchState {
    Installed,
    Shadow,
    #[serde(rename = "engine_live")]
    EngineLive,
    Live,
    Final,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Entry {
    #[serde(flatten)]
    pub heartbeat: Heartbeat,
    pub last_seen: DateTime<Utc>,
}
fn valid(id: &str, h: &Heartbeat) -> bool {
    !id.is_empty()
        && id.len() <= 40
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        && matches!(h.contract, 2 | 3)
        && h.app_version.chars().count() <= 40
        && !h.app_version.chars().any(char::is_control)
        && h.client_level.is_none_or(|l| (1..=99).contains(&l))
}
fn prune(store: &mut Store, now: DateTime<Utc>) {
    store.retain(|_, e| e.last_seen >= now - Duration::days(30));
}
fn online(at: DateTime<Utc>, now: DateTime<Utc>) -> bool {
    at <= now && now - at <= Duration::seconds(180)
}
pub async fn load(dir: &FilePath) -> anyhow::Result<Store> {
    let mut s: Store = match tokio::fs::read(dir.join(FILE)).await {
        Ok(b) => serde_json::from_slice(&b)?,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Store::new(),
        Err(e) => return Err(e.into()),
    };
    prune(&mut s, Utc::now());
    anyhow::ensure!(
        s.len() <= 32 && s.iter().all(|(id, e)| valid(id, &e.heartbeat)),
        "invalid screens-seen store"
    );
    Ok(s)
}
fn lan(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => v.is_loopback() || v.is_private() || v.is_link_local(),
        IpAddr::V6(v) => v
            .to_ipv4_mapped()
            .map(|v| lan(IpAddr::V4(v)))
            .unwrap_or(v.is_loopback() || v.is_unique_local() || v.is_unicast_link_local()),
    }
}
fn authorize(a: &App, h: &HeaderMap, peer: SocketAddr) -> Result<(), StatusCode> {
    if !a.prefs_authorized(h) {
        return Err(StatusCode::UNAUTHORIZED);
    }
    if !lan(peer.ip()) {
        return Err(StatusCode::FORBIDDEN);
    }
    Ok(())
}
async fn save(a: &App, next: Store, old: &mut Store) -> Result<(), StatusCode> {
    atomic(
        &a.config.data_dir.join(FILE),
        &serde_json::to_vec(&next).map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?,
    )
    .await
    .map_err(|_| StatusCode::INSUFFICIENT_STORAGE)?;
    *old = next;
    Ok(())
}
pub async fn post_seen(
    State(a): State<App>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    Path(id): Path<String>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<StatusCode, StatusCode> {
    authorize(&a, &headers, peer)?;
    if headers
        .get("content-type")
        .and_then(|h| h.to_str().ok())
        .is_none_or(|s| s.split(';').next().unwrap_or("").trim() != "application/json")
    {
        return Err(StatusCode::UNSUPPORTED_MEDIA_TYPE);
    }
    let h: Heartbeat =
        serde_json::from_slice(&body).map_err(|_| StatusCode::UNPROCESSABLE_ENTITY)?;
    if serde_json::from_slice::<Value>(&body)
        .map_err(|_| StatusCode::UNPROCESSABLE_ENTITY)?
        .get("platform")
        .is_some_and(Value::is_null)
    {
        return Err(StatusCode::UNPROCESSABLE_ENTITY);
    }
    if !valid(&id, &h) {
        return Err(StatusCode::UNPROCESSABLE_ENTITY);
    }
    let now = Utc::now();
    let mut old = a.seen.lock().await;
    let mut next = old.clone();
    prune(&mut next, now);
    if next
        .get(&id)
        .is_some_and(|e| now - e.last_seen < Duration::seconds(10))
        || (!next.contains_key(&id) && next.len() >= 32)
    {
        return Err(StatusCode::TOO_MANY_REQUESTS);
    }
    next.insert(
        id,
        Entry {
            heartbeat: h,
            last_seen: now,
        },
    );
    save(&a, next, &mut old).await?;
    Ok(StatusCode::NO_CONTENT)
}
pub async fn get_seen(
    State(a): State<App>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
) -> Result<Json<Value>, StatusCode> {
    authorize(&a, &headers, peer)?;
    let now = Utc::now();
    let mut old = a.seen.lock().await;
    let mut next = old.clone();
    prune(&mut next, now);
    if next.len() != old.len() {
        save(&a, next, &mut old).await?;
    }
    let mut result = serde_json::to_value(&*old).map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    for (id, e) in old.iter() {
        result[id]["online"] = json!(online(e.last_seen, now));
    }
    Ok(Json(result))
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::{
        Router,
        body::{Body, to_bytes},
        http::Request,
    };
    use tower::ServiceExt;
    const TOKEN: &str = "synthetic-preferences-token-b9-0000000000";
    async fn setup(dir: &FilePath) -> (App, Router) {
        let mut a = App::new(crate::hub::Config {
            data_dir: dir.into(),
            ..Default::default()
        })
        .await
        .unwrap();
        a.prefs_token = Some(TOKEN.into());
        let r = crate::hub::router(a.clone()).unwrap();
        (a, r)
    }
    async fn call(
        r: &Router,
        method: &str,
        id: &str,
        token: &str,
        peer: &str,
        body: &str,
    ) -> (StatusCode, Value) {
        let path = if method == "GET" {
            "/v1/screens/seen".into()
        } else {
            format!("/v1/screens/{id}/seen")
        };
        let req = Request::builder()
            .method(method)
            .uri(path)
            .header("authorization", format!("Bearer {token}"))
            .header("content-type", "application/json")
            .extension(ConnectInfo(peer.parse::<SocketAddr>().unwrap()))
            .body(Body::from(body.to_owned()))
            .unwrap();
        let res = r.clone().oneshot(req).await.unwrap();
        let status = res.status();
        let b = to_bytes(res.into_body(), 100000).await.unwrap();
        (status, serde_json::from_slice(&b).unwrap_or(Value::Null))
    }
    const BODY: &str = r#"{"contract":2,"backend":"legacy","app_version":"1.0","platform":"web","switch_state_seen":null}"#;
    #[tokio::test]
    async fn auth_and_lan_required_for_both_routes() {
        let d = tempfile::tempdir().unwrap();
        let (_, r) = setup(d.path()).await;
        for method in ["GET", "POST"] {
            assert_eq!(
                call(&r, method, "panel", "wrong", "127.0.0.1:42", BODY)
                    .await
                    .0,
                StatusCode::UNAUTHORIZED
            );
            assert_eq!(
                call(&r, method, "panel", TOKEN, "8.8.8.8:42", BODY).await.0,
                StatusCode::FORBIDDEN
            );
        }
    }
    #[tokio::test]
    async fn strict_validation() {
        let d = tempfile::tempdir().unwrap();
        let (_, r) = setup(d.path()).await;
        for body in [
            "{}".to_owned(),
            BODY.replace("\"contract\":2", "\"contract\":4"),
            BODY.replace("legacy", "other"),
            BODY.replace("web", "other"),
            BODY.replace("\"web\"", "null"),
            BODY.replace("null", "\"bad\""),
            BODY.replace("1.0", &"a".repeat(41)),
            BODY.replace("{", "{\"name\":\"private\","),
            format!("{BODY} trailing"),
        ] {
            assert_eq!(
                call(&r, "POST", "panel", TOKEN, "127.0.0.1:42", &body)
                    .await
                    .0,
                StatusCode::UNPROCESSABLE_ENTITY
            );
        }
        for id in ["Bad", "bad_id", &"a".repeat(41)] {
            assert_eq!(
                call(&r, "POST", id, TOKEN, "127.0.0.1:42", BODY).await.0,
                StatusCode::UNPROCESSABLE_ENTITY
            );
        }
        assert_eq!(
            call(
                &r,
                "POST",
                "panel",
                TOKEN,
                "127.0.0.1:42",
                r#"{"contract":3,"backend":"v3","app_version":"1"}"#
            )
            .await
            .0,
            StatusCode::NO_CONTENT
        );
    }
    #[tokio::test]
    async fn persists_rate_limit_across_restart_and_per_id() {
        let d = tempfile::tempdir().unwrap();
        let (_, r) = setup(d.path()).await;
        assert_eq!(
            call(&r, "POST", "panel", TOKEN, "127.0.0.1:42", BODY)
                .await
                .0,
            StatusCode::NO_CONTENT
        );
        let (_, r) = setup(d.path()).await;
        let (_, v) = call(&r, "GET", "", TOKEN, "127.0.0.1:42", "").await;
        assert_eq!(v["panel"]["contract"], 2);
        assert_eq!(v["panel"]["online"], true);
        assert_eq!(
            call(&r, "POST", "panel", TOKEN, "127.0.0.1:42", BODY)
                .await
                .0,
            StatusCode::TOO_MANY_REQUESTS
        );
        assert_eq!(
            call(&r, "POST", "tv-bedroom", TOKEN, "127.0.0.1:42", BODY)
                .await
                .0,
            StatusCode::NO_CONTENT
        );
    }
    #[tokio::test]
    async fn final_switch_state_persists_and_returns_after_restart() {
        let d = tempfile::tempdir().unwrap();
        let (_, r) = setup(d.path()).await;
        let body =
            r#"{"contract":3,"backend":"v3","app_version":"1.0","switch_state_seen":"final"}"#;
        assert_eq!(
            call(&r, "POST", "panel", TOKEN, "127.0.0.1:42", body)
                .await
                .0,
            StatusCode::NO_CONTENT
        );
        let (_, restarted) = setup(d.path()).await;
        let (status, map) = call(&restarted, "GET", "", TOKEN, "127.0.0.1:42", "").await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(map["panel"]["switch_state_seen"], "final");
        assert_eq!(map["panel"]["contract"], 3);
        assert_eq!(map["panel"]["online"], true);
    }
    #[tokio::test]
    async fn engine_live_switch_state_is_accepted_and_returned() {
        let d = tempfile::tempdir().unwrap();
        let (_, r) = setup(d.path()).await;
        let body = r#"{"contract":2,"backend":"legacy","app_version":"1.10.6","switch_state_seen":"engine_live"}"#;
        assert_eq!(
            call(&r, "POST", "panel", TOKEN, "127.0.0.1:42", body)
                .await
                .0,
            StatusCode::NO_CONTENT
        );
        let (status, map) = call(&r, "GET", "", TOKEN, "127.0.0.1:42", "").await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(map["panel"]["switch_state_seen"], "engine_live");
        assert_eq!(map["panel"]["backend"], "legacy");
    }
    #[tokio::test]
    async fn credential_is_optional_validated_and_returned() {
        let d = tempfile::tempdir().unwrap();
        let (_, r) = setup(d.path()).await;
        let with = r#"{"contract":2,"backend":"legacy","app_version":"2.0.0","switch_state_seen":"engine_live","credential":"legacy"}"#;
        assert_eq!(
            call(&r, "POST", "panel", TOKEN, "127.0.0.1:42", with)
                .await
                .0,
            StatusCode::NO_CONTENT
        );
        let (status, map) = call(&r, "GET", "", TOKEN, "127.0.0.1:42", "").await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(map["panel"]["credential"], "legacy");
        let bad = r#"{"contract":3,"backend":"v3","app_version":"2.0.0","credential":"admin"}"#;
        assert_eq!(
            call(&r, "POST", "tv-living", TOKEN, "127.0.0.1:43", bad)
                .await
                .0,
            StatusCode::UNPROCESSABLE_ENTITY
        );
        let without = r#"{"contract":2,"backend":"legacy","app_version":"1.10.6"}"#;
        assert_eq!(
            call(&r, "POST", "tv-bedroom", TOKEN, "127.0.0.1:44", without)
                .await
                .0,
            StatusCode::NO_CONTENT
        );
        let (_, map) = call(&r, "GET", "", TOKEN, "127.0.0.1:42", "").await;
        assert!(map["tv-bedroom"]["credential"].is_null());
    }
    #[tokio::test]
    async fn client_level_is_optional_bounded_and_returned() {
        let d = tempfile::tempdir().unwrap();
        let (_, r) = setup(d.path()).await;
        let ok = r#"{"contract":2,"backend":"legacy","app_version":"1.0","platform":"apple","credential":"legacy","client_level":2}"#;
        assert_eq!(
            call(&r, "POST", "panel", TOKEN, "127.0.0.1:42", ok).await.0,
            StatusCode::NO_CONTENT
        );
        let (_, map) = call(&r, "GET", "", TOKEN, "127.0.0.1:42", "").await;
        assert_eq!(map["panel"]["client_level"], 2);
        for bad in [
            r#"{"contract":2,"backend":"legacy","app_version":"1","client_level":0}"#,
            r#"{"contract":2,"backend":"legacy","app_version":"1","client_level":100}"#,
            r#"{"contract":2,"backend":"legacy","app_version":"1","client_level":"2"}"#,
        ] {
            assert_eq!(
                call(&r, "POST", "tv-living", TOKEN, "127.0.0.1:43", bad)
                    .await
                    .0,
                StatusCode::UNPROCESSABLE_ENTITY
            );
        }
        let none = r#"{"contract":2,"backend":"legacy","app_version":"1.10.6"}"#;
        assert_eq!(
            call(&r, "POST", "tv-bedroom", TOKEN, "127.0.0.1:44", none)
                .await
                .0,
            StatusCode::NO_CONTENT
        );
        let (_, map) = call(&r, "GET", "", TOKEN, "127.0.0.1:42", "").await;
        assert!(map["tv-bedroom"]["client_level"].is_null());
    }
    #[test]
    fn online_boundaries_and_expiry() {
        let now = Utc::now();
        assert!(online(now - Duration::seconds(180), now));
        assert!(!online(now - Duration::seconds(181), now));
        assert!(!online(now + Duration::seconds(1), now));
        let h = serde_json::from_str(BODY).unwrap();
        let mut s = Store::from([(
            "old".into(),
            Entry {
                heartbeat: h,
                last_seen: now - Duration::days(30) - Duration::seconds(1),
            },
        )]);
        prune(&mut s, now);
        assert!(s.is_empty());
    }
    #[tokio::test]
    async fn capacity_expiry_retry_and_storage_failure() {
        let d = tempfile::tempdir().unwrap();
        let (a, r) = setup(d.path()).await;
        for i in 0..32 {
            assert_eq!(
                call(&r, "POST", &format!("id-{i}"), TOKEN, "127.0.0.1:42", BODY)
                    .await
                    .0,
                StatusCode::NO_CONTENT
            );
        }
        assert_eq!(
            call(&r, "POST", "extra", TOKEN, "127.0.0.1:42", BODY)
                .await
                .0,
            StatusCode::TOO_MANY_REQUESTS
        );
        a.seen.lock().await.get_mut("id-0").unwrap().last_seen = Utc::now() - Duration::days(31);
        assert_eq!(
            call(&r, "POST", "extra", TOKEN, "127.0.0.1:42", BODY)
                .await
                .0,
            StatusCode::NO_CONTENT
        );
        a.seen.lock().await.get_mut("extra").unwrap().last_seen =
            Utc::now() - Duration::seconds(11);
        assert_eq!(
            call(&r, "POST", "extra", TOKEN, "127.0.0.1:42", BODY)
                .await
                .0,
            StatusCode::NO_CONTENT
        );
        tokio::fs::remove_file(d.path().join(FILE)).await.unwrap();
        tokio::fs::create_dir(d.path().join(FILE)).await.unwrap();
        a.seen.lock().await.get_mut("extra").unwrap().last_seen =
            Utc::now() - Duration::seconds(181);
        assert_eq!(
            call(&r, "POST", "extra", TOKEN, "127.0.0.1:42", BODY)
                .await
                .0,
            StatusCode::INSUFFICIENT_STORAGE
        );
        let (_, v) = call(&r, "GET", "", TOKEN, "127.0.0.1:42", "").await;
        assert_eq!(v["extra"]["online"], false);
    }
}
