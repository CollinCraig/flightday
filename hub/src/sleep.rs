//! Opt-in household sleep summaries (`/v1/sleep`). Personal health data: every route needs the preferences
//! token, only per-person summaries are stored (never samples), entries expire 48 h after their last update,
//! and request bodies are never logged.
use crate::hub::App;
use axum::{
    Json,
    body::Bytes,
    extract::{Path, State},
    http::{HeaderMap, StatusCode},
    response::{IntoResponse, Response},
};
use chrono::{DateTime, Duration, SubsecRound, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use utoipa::ToSchema;

pub const MAX_SLEEP_BYTES: usize = 8 * 1024;
pub const MAX_PEOPLE: usize = 8;
pub const FILE: &str = "sleep.json";
/// An entry not updated for this long is dropped.
pub const TTL_HOURS: i64 = 48;
const MAX_MINUTES: u32 = 1440;
const MAX_NIGHTS: u32 = 31;
/// Allowed clock skew for times in the future.
const SKEW_MINUTES: i64 = 10;

pub type Store = BTreeMap<String, SleepSummary>;

#[derive(Debug, Clone, Copy, Serialize, Deserialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum SleepSource {
    AppleWatch,
    Iphone,
    HomeAssistant,
}

/// One person's shared summary. `lastNight` is null when there was no recent night.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema, PartialEq)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct SleepSummary {
    /// Must equal the path `personId`.
    pub id: String,
    /// Display name, 1-64 printable characters.
    pub name: String,
    pub source: SleepSource,
    /// RFC 3339 / ISO 8601, at most 10 minutes ahead and less than 48 hours old.
    pub updated_at: DateTime<Utc>,
    /// Nights in the averaging window, 0-31.
    pub nights: u32,
    /// 0-1440, or null when there were no nights.
    #[serde(default)]
    pub average_asleep_minutes: Option<u32>,
    #[serde(default)]
    pub last_night: Option<SleepNight>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema, PartialEq)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct SleepNight {
    pub bed: DateTime<Utc>,
    /// After `bed`, at most 24 hours later.
    pub wake: DateTime<Utc>,
    pub asleep_minutes: u32,
    pub in_bed_minutes: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub awake_minutes: Option<u32>,
    /// Stage fields are present only when a watch recorded them.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rem_minutes: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub core_minutes: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub deep_minutes: Option<u32>,
}

#[derive(Serialize, ToSchema)]
pub struct SleepPeople {
    pub people: Vec<SleepSummary>,
}

/// A lowercase slug of 1-32 `a-z 0-9 - _`, or a lowercase hyphenated UUID (what the Apple app generates).
pub fn person_id(s: &str) -> bool {
    let slug = !s.is_empty()
        && s.len() <= 32
        && s.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_');
    let uuid = s.len() == 36
        && s.bytes().enumerate().all(|(i, b)| {
            if [8, 13, 18, 23].contains(&i) {
                b == b'-'
            } else {
                b.is_ascii_digit() || (b'a'..=b'f').contains(&b)
            }
        });
    slug || uuid
}

fn minutes(field: &str, v: Option<u32>) -> Result<(), String> {
    match v {
        Some(n) if n > MAX_MINUTES => Err(format!("{field}: must be 0-{MAX_MINUTES}")),
        _ => Ok(()),
    }
}

impl SleepSummary {
    /// Checks bounds against `path_id` and `now`, and truncates times to whole seconds.
    pub fn check(&mut self, path_id: &str, now: DateTime<Utc>) -> Result<(), String> {
        if self.id != path_id {
            return Err("id: must equal the personId in the path".into());
        }
        let name = self.name.trim();
        if name.is_empty() || name.chars().count() > 64 || name.chars().any(char::is_control) {
            return Err("name: must be 1-64 printable characters".into());
        }
        self.name = name.to_owned();
        let ahead = now + Duration::minutes(SKEW_MINUTES);
        self.updated_at = self.updated_at.trunc_subsecs(0);
        if self.updated_at > ahead {
            return Err("updatedAt: must not be in the future".into());
        }
        if self.updated_at <= now - Duration::hours(TTL_HOURS) {
            return Err(format!(
                "updatedAt: must be less than {TTL_HOURS} hours old"
            ));
        }
        if self.nights > MAX_NIGHTS {
            return Err(format!("nights: must be 0-{MAX_NIGHTS}"));
        }
        minutes("averageAsleepMinutes", self.average_asleep_minutes)?;
        if let Some(n) = &mut self.last_night {
            n.bed = n.bed.trunc_subsecs(0);
            n.wake = n.wake.trunc_subsecs(0);
            if n.wake <= n.bed {
                return Err("lastNight.wake: must be after lastNight.bed".into());
            }
            if n.wake - n.bed > Duration::hours(24) {
                return Err("lastNight: bed to wake must be at most 24 hours".into());
            }
            if n.wake > ahead {
                return Err("lastNight.wake: must not be in the future".into());
            }
            if n.wake < now - Duration::days(9) {
                return Err("lastNight.wake: must be within the last 9 days".into());
            }
            for (f, v) in [
                ("asleepMinutes", Some(n.asleep_minutes)),
                ("inBedMinutes", Some(n.in_bed_minutes)),
                ("awakeMinutes", n.awake_minutes),
                ("remMinutes", n.rem_minutes),
                ("coreMinutes", n.core_minutes),
                ("deepMinutes", n.deep_minutes),
            ] {
                minutes(&format!("lastNight.{f}"), v)?;
            }
            let stages = [n.rem_minutes, n.core_minutes, n.deep_minutes]
                .iter()
                .flatten()
                .sum::<u32>();
            if stages > MAX_MINUTES {
                return Err(format!(
                    "lastNight: stage minutes must total at most {MAX_MINUTES}"
                ));
            }
        }
        Ok(())
    }
}

/// Removes entries not updated within the TTL; true if anything was removed.
pub fn prune(store: &mut Store, now: DateTime<Utc>) -> bool {
    let before = store.len();
    store.retain(|_, s| s.updated_at > now - Duration::hours(TTL_HOURS));
    store.len() != before
}

pub fn view(store: &Store) -> Value {
    json!({ "people": store.values().collect::<Vec<_>>() })
}

/// Loads `sleep.json`; a missing or unreadable file starts empty (contents are never logged).
pub async fn load(dir: &std::path::Path) -> Store {
    match tokio::fs::read(dir.join(FILE)).await {
        Ok(b) => match serde_json::from_slice::<Store>(&b) {
            Ok(mut s) => {
                s.retain(|k, v| person_id(k) && v.id == *k);
                s
            }
            Err(e) => {
                eprintln!(
                    "sleep.json unreadable (line {}, column {}); starting empty",
                    e.line(),
                    e.column()
                );
                Store::new()
            }
        },
        Err(_) => Store::new(),
    }
}

/// Atomic write-temp, fsync, rename, owner-only permissions.
async fn persist(dir: &std::path::Path, store: &Store) -> std::io::Result<()> {
    use tokio::io::AsyncWriteExt;
    let path = dir.join(FILE);
    let temp = path.with_extension("tmp");
    let mut opts = tokio::fs::OpenOptions::new();
    opts.write(true).create(true).truncate(true);
    #[cfg(unix)]
    opts.mode(0o600);
    let mut file = opts.open(&temp).await?;
    file.write_all(&serde_json::to_vec(store).map_err(std::io::Error::other)?)
        .await?;
    file.sync_all().await?;
    drop(file);
    tokio::fs::rename(temp, path).await
}

fn err(status: StatusCode, error: &str, detail: impl Into<String>) -> Response {
    (status, Json(json!({"error":error,"detail":detail.into()}))).into_response()
}
fn unauthorized() -> Response {
    err(
        StatusCode::UNAUTHORIZED,
        "unauthorized",
        "a valid preferences bearer token is required",
    )
}
fn storage() -> Response {
    err(
        StatusCode::INSUFFICIENT_STORAGE,
        "storage",
        "sleep summaries could not be saved",
    )
}

/// Saves and broadcasts when changed. The caller holds the store lock.
async fn commit(a: &App, store: &Store) -> Result<(), Response> {
    persist(&a.config.data_dir, store)
        .await
        .map_err(|_| storage())?;
    let _ = a.tx.send(json!({"topic":"sleep","data":view(store)}));
    Ok(())
}

/// Drops expired entries every 10 minutes so a phone that silently stops sharing disappears from the screens.
pub async fn expire_loop(a: App) {
    let mut tick = tokio::time::interval(std::time::Duration::from_secs(600));
    loop {
        tick.tick().await;
        let mut store = a.sleep.lock().await;
        if prune(&mut store, Utc::now()) && commit(&a, &store).await.is_err() {
            eprintln!("sleep: expired entries could not be saved");
        }
    }
}

#[utoipa::path(get,path="/v1/sleep",responses((status=200,body=SleepPeople),(status=401,description="Invalid preferences token")),security(("prefs_token"=[])))]
pub async fn get_sleep(State(a): State<App>, headers: HeaderMap) -> Response {
    if !a.prefs_authorized(&headers) {
        return unauthorized();
    }
    let mut store = a.sleep.lock().await;
    if prune(&mut store, Utc::now()) && commit(&a, &store).await.is_err() {
        eprintln!("sleep: expired entries could not be saved");
    }
    Json(view(&store)).into_response()
}

/// Shares (creates or replaces) one person's summary.
#[utoipa::path(put,path="/v1/sleep/{personId}",params(("personId"=String,Path,description="Lowercase slug of 1-32 a-z 0-9 - _, or a lowercase UUID")),request_body=SleepSummary,responses((status=200,body=SleepSummary),(status=400,description="Malformed JSON or personId"),(status=401,description="Invalid preferences token"),(status=409,description="Already 8 people sharing"),(status=413,description="Body over 8 KiB"),(status=422,description="Invalid summary: {error, detail} naming the field"),(status=507,description="Storage failure")),security(("prefs_token"=[])))]
pub async fn put_sleep(
    State(a): State<App>,
    Path(person): Path<String>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if !a.prefs_authorized(&headers) {
        return unauthorized();
    }
    if !person_id(&person) {
        return err(
            StatusCode::BAD_REQUEST,
            "invalid_person_id",
            "personId must be a lowercase slug of 1-32 a-z, 0-9, '-' or '_', or a lowercase UUID",
        );
    }
    let v = match serde_json::from_slice::<Value>(&body) {
        Ok(v @ Value::Object(_)) => v,
        Ok(_) => {
            return err(
                StatusCode::UNPROCESSABLE_ENTITY,
                "invalid_sleep",
                "body must be a JSON object",
            );
        }
        Err(e) => {
            return err(
                StatusCode::BAD_REQUEST,
                "invalid_json",
                format!("line {}, column {}", e.line(), e.column()),
            );
        }
    };
    let mut summary: SleepSummary = match serde_path_to_error::deserialize(v) {
        Ok(s) => s,
        Err(e) => {
            let path = e.path().to_string();
            let detail = if path == "." {
                e.inner().to_string()
            } else {
                format!("{path}: {}", e.inner())
            };
            return err(StatusCode::UNPROCESSABLE_ENTITY, "invalid_sleep", detail);
        }
    };
    let now = Utc::now();
    if let Err(detail) = summary.check(&person, now) {
        return err(StatusCode::UNPROCESSABLE_ENTITY, "invalid_sleep", detail);
    }
    let mut store = a.sleep.lock().await;
    let pruned = prune(&mut store, now);
    if !store.contains_key(&person) && store.len() >= MAX_PEOPLE {
        if pruned && commit(&a, &store).await.is_err() {
            eprintln!("sleep: expired entries could not be saved");
        }
        return err(
            StatusCode::CONFLICT,
            "too_many_people",
            format!("at most {MAX_PEOPLE} people can share"),
        );
    }
    if !pruned && store.get(&person) == Some(&summary) {
        return Json(summary).into_response();
    }
    let previous = store.insert(person.clone(), summary.clone());
    if let Err(e) = commit(&a, &store).await {
        match previous {
            Some(p) => store.insert(person, p),
            None => store.remove(&person),
        };
        return e;
    }
    Json(summary).into_response()
}

/// Stops sharing: removes the person entirely. Idempotent (204 whether or not they were present).
#[utoipa::path(delete,path="/v1/sleep/{personId}",params(("personId"=String,Path,description="Lowercase slug or UUID")),responses((status=204,description="Removed (or was not present)"),(status=400,description="Malformed personId"),(status=401,description="Invalid preferences token"),(status=507,description="Storage failure")),security(("prefs_token"=[])))]
pub async fn delete_sleep(
    State(a): State<App>,
    Path(person): Path<String>,
    headers: HeaderMap,
) -> Response {
    if !a.prefs_authorized(&headers) {
        return unauthorized();
    }
    if !person_id(&person) {
        return err(
            StatusCode::BAD_REQUEST,
            "invalid_person_id",
            "personId must be a lowercase slug of 1-32 a-z, 0-9, '-' or '_', or a lowercase UUID",
        );
    }
    let mut store = a.sleep.lock().await;
    let pruned = prune(&mut store, Utc::now());
    let removed = store.remove(&person);
    if (removed.is_some() || pruned)
        && let Err(e) = commit(&a, &store).await
    {
        if let Some(r) = removed {
            store.insert(person, r);
        }
        return e;
    }
    StatusCode::NO_CONTENT.into_response()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hub::{Config, router};
    use axum::{Router, body::Body, http::Request};
    use futures_util::{SinkExt, StreamExt};
    use tower::ServiceExt;

    const TOKEN: &str = "synthetic-preferences-token-0000000000";
    const ID: &str = "synthetic-test-person";

    async fn app(dir: &std::path::Path) -> App {
        let mut a = App::new(Config {
            data_dir: dir.into(),
            ..Default::default()
        })
        .await
        .unwrap();
        a.prefs_token = Some(TOKEN.into());
        a
    }
    fn body(id: &str, updated: DateTime<Utc>) -> Value {
        json!({"id":id,"name":"Synthetic","source":"apple-watch","updatedAt":updated.to_rfc3339(),
            "nights":6,"averageAsleepMinutes":418,
            "lastNight":{"bed":(updated-Duration::hours(9)).to_rfc3339(),"wake":(updated-Duration::hours(1)).to_rfc3339(),
                "asleepMinutes":431,"inBedMinutes":468,"awakeMinutes":22,"remMinutes":96,"coreMinutes":262,"deepMinutes":73}})
    }
    async fn call(
        r: &Router,
        method: &str,
        uri: &str,
        token: Option<&str>,
        b: Option<Vec<u8>>,
    ) -> (StatusCode, Value) {
        let mut req = Request::builder().method(method).uri(uri);
        if let Some(t) = token {
            req = req.header("authorization", format!("Bearer {t}"));
        }
        let req = req
            .header("content-type", "application/json")
            .body(b.map(Body::from).unwrap_or_default())
            .unwrap();
        let res = r.clone().oneshot(req).await.unwrap();
        let status = res.status();
        let bytes = axum::body::to_bytes(res.into_body(), 1 << 20)
            .await
            .unwrap();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    #[test]
    fn person_ids() {
        for ok in [
            "example",
            "a",
            "x_y-1",
            &"a".repeat(32),
            "0f8e2c1a-9b7d-4e3f-a1b2-c3d4e5f60718",
        ] {
            assert!(person_id(ok), "{ok}");
        }
        for bad in [
            "",
            "Example",
            "a b",
            "../x",
            &"a".repeat(33),
            "0F8E2C1A-9B7D-4E3F-A1B2-C3D4E5F60718",
            "0f8e2c1a-9b7d-4e3f-a1b2-c3d4e5f6071g",
            "é",
        ] {
            assert!(!person_id(bad), "{bad}");
        }
    }

    #[tokio::test]
    async fn every_route_requires_the_token_and_round_trips() {
        let dir = tempfile::tempdir().unwrap();
        let a = app(dir.path()).await;
        let mut rx = a.tx.subscribe();
        let r = router(a.clone()).unwrap();
        let now = Utc::now().trunc_subsecs(0);
        let b = serde_json::to_vec(&body(ID, now)).unwrap();
        let uri = format!("/v1/sleep/{ID}");
        for t in [None, Some("wrong-token-wrong-token-wrong-token-00")] {
            assert_eq!(
                call(&r, "GET", "/v1/sleep", t, None).await.0,
                StatusCode::UNAUTHORIZED
            );
            assert_eq!(
                call(&r, "PUT", &uri, t, Some(b.clone())).await.0,
                StatusCode::UNAUTHORIZED
            );
            assert_eq!(
                call(&r, "DELETE", &uri, t, None).await.0,
                StatusCode::UNAUTHORIZED
            );
        }
        assert!(!dir.path().join(FILE).exists());
        assert!(rx.try_recv().is_err());

        let (s, v) = call(&r, "PUT", &uri, Some(TOKEN), Some(b.clone())).await;
        assert_eq!(s, StatusCode::OK, "{v}");
        assert_eq!(
            v,
            body(ID, now)
                .as_object()
                .map(|o| {
                    let mut o = o.clone();
                    o["updatedAt"] = json!(now);
                    o["lastNight"]["bed"] = json!(now - Duration::hours(9));
                    o["lastNight"]["wake"] = json!(now - Duration::hours(1));
                    Value::Object(o)
                })
                .unwrap()
        );
        assert_eq!(rx.try_recv().unwrap()["topic"], "sleep");
        let (s, list) = call(&r, "GET", "/v1/sleep", Some(TOKEN), None).await;
        assert_eq!(s, StatusCode::OK);
        assert_eq!(list["people"].as_array().unwrap().len(), 1);
        assert_eq!(list["people"][0], v);
        // Identical PUT: no broadcast.
        assert_eq!(
            call(&r, "PUT", &uri, Some(TOKEN), Some(b)).await.0,
            StatusCode::OK
        );
        assert!(rx.try_recv().is_err());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(dir.path().join(FILE))
                .unwrap()
                .permissions()
                .mode();
            assert_eq!(mode & 0o777, 0o600);
        }
        // Survives restart.
        let r2 = router(app(dir.path()).await).unwrap();
        assert_eq!(
            call(&r2, "GET", "/v1/sleep", Some(TOKEN), None).await.1,
            list
        );

        assert_eq!(
            call(&r, "DELETE", &uri, Some(TOKEN), None).await.0,
            StatusCode::NO_CONTENT
        );
        assert_eq!(rx.try_recv().unwrap()["data"], json!({"people":[]}));
        assert_eq!(
            call(&r, "GET", "/v1/sleep", Some(TOKEN), None).await.1,
            json!({"people":[]})
        );
        let on_disk: Store =
            serde_json::from_slice(&std::fs::read(dir.path().join(FILE)).unwrap()).unwrap();
        assert!(on_disk.is_empty());
        // Idempotent.
        assert_eq!(
            call(&r, "DELETE", &uri, Some(TOKEN), None).await.0,
            StatusCode::NO_CONTENT
        );
        assert!(rx.try_recv().is_err());
    }

    #[tokio::test]
    async fn minimal_apple_payload_is_accepted() {
        let dir = tempfile::tempdir().unwrap();
        let r = router(app(dir.path()).await).unwrap();
        let id = "0f8e2c1a-9b7d-4e3f-a1b2-c3d4e5f60718";
        // Swift omits nil optionals: no averageAsleepMinutes, no lastNight.
        let b = json!({"id":id,"name":"Synthetic","source":"home-assistant","updatedAt":"2026-01-01T00:00:00Z","nights":0});
        let mut b = b;
        b["updatedAt"] = json!(Utc::now().trunc_subsecs(0));
        let (s, v) = call(
            &r,
            "PUT",
            &format!("/v1/sleep/{id}"),
            Some(TOKEN),
            Some(serde_json::to_vec(&b).unwrap()),
        )
        .await;
        assert_eq!(s, StatusCode::OK, "{v}");
        assert_eq!(v["lastNight"], Value::Null);
        assert_eq!(v["averageAsleepMinutes"], Value::Null);
        // Fractional seconds are truncated so Swift's .iso8601 decoder can read them back.
        b["updatedAt"] = json!("2026-11-14T03:04:05.678+00:00");
        let mut s2: SleepSummary = serde_json::from_value(b).unwrap();
        s2.check(id, "2026-11-14T04:00:00Z".parse().unwrap())
            .unwrap();
        assert_eq!(json!(s2.updated_at), json!("2026-11-14T03:04:05Z"));
    }

    #[tokio::test]
    async fn rejects_bad_input_and_changes_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let a = app(dir.path()).await;
        let mut rx = a.tx.subscribe();
        let r = router(a).unwrap();
        let now = Utc::now();
        let uri = format!("/v1/sleep/{ID}");
        let put = |v: Value| serde_json::to_vec(&v).unwrap();
        let tweak = |f: &dyn Fn(&mut Value)| {
            let mut v = body(ID, now);
            f(&mut v);
            v
        };
        let cases: Vec<(Value, &str)> = vec![
            (tweak(&|v| v["extra"] = json!(1)), "unknown field"),
            (
                tweak(&|v| v["lastNight"]["heartRate"] = json!(60)),
                "lastNight",
            ),
            (tweak(&|v| v["id"] = json!("someone-else")), "id:"),
            (tweak(&|v| v["name"] = json!("  ")), "name:"),
            (tweak(&|v| v["name"] = json!("x".repeat(65))), "name:"),
            (tweak(&|v| v["source"] = json!("fitbit")), "source"),
            (tweak(&|v| v["updatedAt"] = json!("yesterday")), "updatedAt"),
            (
                tweak(&|v| v["updatedAt"] = json!(now + Duration::hours(1))),
                "updatedAt",
            ),
            (
                tweak(&|v| v["updatedAt"] = json!(now - Duration::hours(49))),
                "updatedAt",
            ),
            (tweak(&|v| v["nights"] = json!(32)), "nights"),
            (tweak(&|v| v["nights"] = json!(-1)), "nights"),
            (tweak(&|v| v["nights"] = json!(1.5)), "nights"),
            (
                tweak(&|v| v["averageAsleepMinutes"] = json!(1441)),
                "averageAsleepMinutes",
            ),
            (
                tweak(&|v| v["lastNight"]["asleepMinutes"] = json!(5000)),
                "asleepMinutes",
            ),
            (
                tweak(&|v| v["lastNight"]["deepMinutes"] = json!(1200)),
                "stage",
            ),
            (
                tweak(&|v| v["lastNight"]["wake"] = v["lastNight"]["bed"].clone()),
                "wake",
            ),
            (
                tweak(&|v| v["lastNight"]["bed"] = json!(now - Duration::hours(30))),
                "24 hours",
            ),
            (
                tweak(&|v| v["lastNight"]["bed"] = json!("2026-11-14 01:00")),
                "bed",
            ),
            (json!([1]), "JSON object"),
        ];
        for (v, needle) in cases {
            let (s, e) = call(&r, "PUT", &uri, Some(TOKEN), Some(put(v.clone()))).await;
            assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY, "{v} -> {e}");
            assert!(
                e["detail"].as_str().unwrap().contains(needle),
                "{needle}: {e}"
            );
        }
        assert_eq!(
            call(&r, "PUT", &uri, Some(TOKEN), Some(b"{".to_vec()))
                .await
                .0,
            StatusCode::BAD_REQUEST
        );
        assert_eq!(
            call(
                &r,
                "PUT",
                "/v1/sleep/Bad%20Id",
                Some(TOKEN),
                Some(put(body("Bad Id", now)))
            )
            .await
            .0,
            StatusCode::BAD_REQUEST
        );
        assert_eq!(
            call(&r, "DELETE", "/v1/sleep/..", Some(TOKEN), None)
                .await
                .0,
            StatusCode::BAD_REQUEST
        );
        let mut big = body(ID, now);
        big["name"] = json!("x".repeat(MAX_SLEEP_BYTES));
        assert_eq!(
            call(&r, "PUT", &uri, Some(TOKEN), Some(put(big))).await.0,
            StatusCode::PAYLOAD_TOO_LARGE
        );
        assert!(!dir.path().join(FILE).exists());
        assert!(rx.try_recv().is_err());
    }

    #[tokio::test]
    async fn caps_people_and_expires_after_48_hours() {
        let dir = tempfile::tempdir().unwrap();
        let now = Utc::now().trunc_subsecs(0);
        // Seed a file with one expired entry; it is dropped on load.
        let mut seed = Store::new();
        let mut old: SleepSummary =
            serde_json::from_value(body("old", now - Duration::hours(49))).unwrap();
        old.id = "old".into();
        seed.insert("old".into(), old);
        std::fs::write(dir.path().join(FILE), serde_json::to_vec(&seed).unwrap()).unwrap();
        let a = app(dir.path()).await;
        assert!(a.sleep.lock().await.is_empty());
        let r = router(a.clone()).unwrap();
        for i in 0..MAX_PEOPLE {
            let id = format!("p{i}");
            let (s, _) = call(
                &r,
                "PUT",
                &format!("/v1/sleep/{id}"),
                Some(TOKEN),
                Some(serde_json::to_vec(&body(&id, now)).unwrap()),
            )
            .await;
            assert_eq!(s, StatusCode::OK);
        }
        let (s, e) = call(
            &r,
            "PUT",
            "/v1/sleep/p9",
            Some(TOKEN),
            Some(serde_json::to_vec(&body("p9", now)).unwrap()),
        )
        .await;
        assert_eq!(
            (s, e["error"].as_str()),
            (StatusCode::CONFLICT, Some("too_many_people"))
        );
        // Updating an existing person still works at the cap.
        assert_eq!(
            call(
                &r,
                "PUT",
                "/v1/sleep/p0",
                Some(TOKEN),
                Some(serde_json::to_vec(&body("p0", now)).unwrap())
            )
            .await
            .0,
            StatusCode::OK
        );
        // Age one entry past the TTL: GET drops it and persists.
        a.sleep.lock().await.get_mut("p1").unwrap().updated_at = now - Duration::hours(48);
        let list = call(&r, "GET", "/v1/sleep", Some(TOKEN), None).await.1;
        assert_eq!(list["people"].as_array().unwrap().len(), MAX_PEOPLE - 1);
        let on_disk: Store =
            serde_json::from_slice(&std::fs::read(dir.path().join(FILE)).unwrap()).unwrap();
        assert!(!on_disk.contains_key("p1") && on_disk.len() == MAX_PEOPLE - 1);
    }

    #[tokio::test]
    async fn stream_sends_sleep_only_to_authorized_clients() {
        let dir = tempfile::tempdir().unwrap();
        let a = app(dir.path()).await;
        let now = Utc::now();
        let mut s: SleepSummary = serde_json::from_value(body(ID, now)).unwrap();
        s.check(ID, now).unwrap();
        a.sleep.lock().await.insert(ID.into(), s);
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let r = router(a.clone()).unwrap();
        tokio::spawn(async move { axum::serve(listener, r).await.unwrap() });
        let text = |m: tokio_tungstenite::tungstenite::Message| -> Value {
            serde_json::from_str(m.to_text().unwrap()).unwrap()
        };
        let (mut open, _) = tokio_tungstenite::connect_async(format!("ws://{addr}/v1/stream"))
            .await
            .unwrap();
        let (mut authed, _) =
            tokio_tungstenite::connect_async(format!("ws://{addr}/v1/stream?token={TOKEN}"))
                .await
                .unwrap();
        let mut header_req =
            tokio_tungstenite::tungstenite::client::IntoClientRequest::into_client_request(
                format!("ws://{addr}/v1/stream"),
            )
            .unwrap();
        header_req
            .headers_mut()
            .insert("authorization", format!("Bearer {TOKEN}").parse().unwrap());
        let (mut header_authed, _) = tokio_tungstenite::connect_async(header_req).await.unwrap();
        let snap = text(open.next().await.unwrap().unwrap());
        assert_eq!(snap["topic"], "snapshot");
        assert!(snap["data"].get("sleep").is_none());
        assert!(!snap.to_string().contains(ID));
        for ws in [&mut authed, &mut header_authed] {
            let snap = text(ws.next().await.unwrap().unwrap());
            assert_eq!(snap["data"]["sleep"]["people"][0]["id"], ID);
        }
        // A wrong token is refused outright.
        assert!(
            tokio_tungstenite::connect_async(format!("ws://{addr}/v1/stream?token=nope"))
                .await
                .is_err()
        );
        // Broadcast: sleep is filtered for the open client, which still gets the next topic.
        let _ =
            a.tx.send(json!({"topic":"sleep","data":view(&*a.sleep.lock().await)}));
        let _ = a.tx.send(json!({"topic":"prefs","data":{}}));
        assert_eq!(text(open.next().await.unwrap().unwrap())["topic"], "prefs");
        assert_eq!(
            text(authed.next().await.unwrap().unwrap())["topic"],
            "sleep"
        );
        assert_eq!(
            text(authed.next().await.unwrap().unwrap())["topic"],
            "prefs"
        );
        let _ = open
            .send(tokio_tungstenite::tungstenite::Message::Close(None))
            .await;
    }

    #[tokio::test]
    async fn openapi_lists_sleep_with_security() {
        let dir = tempfile::tempdir().unwrap();
        let r = router(app(dir.path()).await).unwrap();
        let v = call(&r, "GET", "/openapi.json", None, None).await.1;
        for (p, m) in [
            ("/v1/sleep", "get"),
            ("/v1/sleep/{personId}", "put"),
            ("/v1/sleep/{personId}", "delete"),
        ] {
            assert_eq!(
                v["paths"][p][m]["security"][0]["prefs_token"],
                json!([]),
                "{p} {m}"
            );
        }
        assert!(v["components"]["schemas"]["SleepSummary"].is_object());
    }
}
