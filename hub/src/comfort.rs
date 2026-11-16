//! Authenticated re-plan signal. Does not run a command or accept a plan from the caller.
use axum::{
    Json,
    extract::State,
    http::{HeaderMap, StatusCode},
    response::{IntoResponse, Response},
};

use crate::hub::App;
use serde_json::json;

pub async fn replan(State(a): State<App>, headers: HeaderMap) -> Response {
    if !a.prefs_authorized(&headers) {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"unauthorized"})),
        )
            .into_response();
    }
    let Some(dir) = std::env::var_os("WALLHUB_COMFORT_TRIGGER_DIR").map(std::path::PathBuf::from)
    else {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({"error":"replan unavailable"})),
        )
            .into_response();
    };
    crate::trigger::request_in_zone(dir, "replan", 2, a.comfort_tz().await).await
}
#[cfg(test)]
async fn request(dir: std::path::PathBuf) -> Response {
    crate::trigger::request(dir, "replan", 2).await
}
pub async fn house_check(State(a): State<App>, headers: HeaderMap) -> Response {
    if !a.prefs_authorized(&headers) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    let Some(dir) = std::env::var_os("WALLHUB_COMFORT_TRIGGER_DIR") else {
        return StatusCode::SERVICE_UNAVAILABLE.into_response();
    };
    crate::trigger::request_in_zone(dir.into(), "house-check", 2, a.comfort_tz().await).await
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn two_requests_then_limit() {
        let d = tempfile::tempdir().unwrap();
        assert_eq!(
            request(d.path().into()).await.status(),
            StatusCode::ACCEPTED
        );
        assert_eq!(
            request(d.path().into()).await.status(),
            StatusCode::ACCEPTED
        );
        assert_eq!(
            request(d.path().into()).await.status(),
            StatusCode::TOO_MANY_REQUESTS
        );
    }
    #[tokio::test]
    async fn corrupt_ledger_fails_closed() {
        let d = tempfile::tempdir().unwrap();
        tokio::fs::write(d.path().join("requests.json"), b"invalid")
            .await
            .unwrap();
        assert_eq!(
            request(d.path().into()).await.status(),
            StatusCode::SERVICE_UNAVAILABLE
        );
    }
    #[tokio::test]
    async fn unauthorized_cannot_create_trigger() {
        let d = tempfile::tempdir().unwrap();
        let a = App::new(crate::hub::Config {
            data_dir: d.path().into(),
            ..Default::default()
        })
        .await
        .unwrap();
        assert_eq!(
            replan(State(a), HeaderMap::new()).await.status(),
            StatusCode::UNAUTHORIZED
        );
    }
}
