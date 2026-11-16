use axum::{
    Json,
    http::StatusCode,
    response::{IntoResponse, Response},
};
use chrono::Utc;
use serde::{Deserialize, Serialize};
use serde_json::json;
#[derive(Default, Serialize, Deserialize)]
struct Requests {
    date: String,
    count: u8,
}
pub fn system_tz() -> chrono_tz::Tz {
    std::env::var("TZ")
        .ok()
        .or_else(|| {
            std::fs::read_to_string("/etc/timezone")
                .ok()
                .map(|s| s.trim().to_owned())
        })
        .or_else(|| {
            std::fs::read_link("/etc/localtime").ok().and_then(|p| {
                p.to_str()
                    .and_then(|s| s.split("zoneinfo/").nth(1))
                    .map(str::to_owned)
            })
        })
        .and_then(|s| s.parse().ok())
        .unwrap_or(chrono_tz::UTC)
}
#[cfg(test)]
pub async fn request(dir: std::path::PathBuf, name: &str, cap_per_day: u8) -> Response {
    request_in_zone(dir, name, cap_per_day, system_tz()).await
}
pub async fn request_in_zone(
    dir: std::path::PathBuf,
    name: &str,
    cap_per_day: u8,
    tz: chrono_tz::Tz,
) -> Response {
    // A directory reservation is atomic across concurrent HTTP requests and survives process replacement.
    let lock = dir.join(".request-lock");
    if tokio::fs::create_dir(&lock).await.is_err() {
        return (
            StatusCode::CONFLICT,
            Json(json!({"error":"replan request in progress"})),
        )
            .into_response();
    }
    let result = async {
        if !matches!(name, "replan" | "house-check") {
            return StatusCode::SERVICE_UNAVAILABLE.into_response();
        }
        if name == "replan"
            && !dir.join("requests-replan.json").exists()
            && dir.join("requests.json").exists()
            && tokio::fs::copy(dir.join("requests.json"), dir.join("requests-replan.json"))
                .await
                .is_err()
        {
            return StatusCode::SERVICE_UNAVAILABLE.into_response();
        }
        if name == "house-check" && dir.join("house-check.request").exists() {
            return StatusCode::CONFLICT.into_response();
        }
        let now = Utc::now().with_timezone(&tz);
        let date = now.date_naive().to_string();
        let mut state: Requests =
            match tokio::fs::read(dir.join(format!("requests-{name}.json"))).await {
                Ok(bytes) => match serde_json::from_slice(&bytes) {
                    Ok(v) => v,
                    Err(_) => {
                        return (
                            StatusCode::SERVICE_UNAVAILABLE,
                            Json(json!({"error":"request ledger invalid"})),
                        )
                            .into_response();
                    }
                },
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => Requests::default(),
                Err(_) => return StatusCode::SERVICE_UNAVAILABLE.into_response(),
            };
        if state.date != date {
            state = Requests { date, count: 0 };
        }
        if state.count >= cap_per_day {
            let next = now
                .date_naive()
                .succ_opt()
                .unwrap()
                .and_hms_opt(0, 0, 0)
                .unwrap()
                .and_local_timezone(tz)
                .single()
                .unwrap();
            return (
                StatusCode::TOO_MANY_REQUESTS,
                Json(json!({"error":"daily replan limit","next_allowed":next.to_rfc3339()})),
            )
                .into_response();
        }
        state.count += 1;
        let bytes = serde_json::to_vec(&state).unwrap();
        if durable_write(&dir, &format!("requests-{name}.json"), &bytes)
            .await
            .is_err()
        {
            return (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error":"request reservation failed"})),
            )
                .into_response();
        }
        if durable_write(
            &dir,
            &format!("{name}.request"),
            now.to_rfc3339().as_bytes(),
        )
        .await
        .is_err()
        {
            return (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error":"trigger unavailable"})),
            )
                .into_response();
        }
        (StatusCode::ACCEPTED, Json(json!({"status":"queued"}))).into_response()
    }
    .await;
    let _ = tokio::fs::remove_dir(lock).await;
    result
}

async fn durable_write(dir: &std::path::Path, name: &str, bytes: &[u8]) -> std::io::Result<()> {
    let temporary = dir.join(format!(".{name}.tmp"));
    tokio::fs::write(&temporary, bytes).await?;
    tokio::fs::File::open(&temporary).await?.sync_all().await?;
    tokio::fs::rename(temporary, dir.join(name)).await?;
    tokio::fs::File::open(dir).await?.sync_all().await
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn pending_and_cap() {
        let d = tempfile::tempdir().unwrap();
        assert_eq!(
            request(d.path().into(), "house-check", 2).await.status(),
            StatusCode::ACCEPTED
        );
        assert_eq!(
            request(d.path().into(), "house-check", 2).await.status(),
            StatusCode::CONFLICT
        );
        tokio::fs::remove_file(d.path().join("house-check.request"))
            .await
            .unwrap();
        assert_eq!(
            request(d.path().into(), "house-check", 2).await.status(),
            StatusCode::ACCEPTED
        );
        tokio::fs::remove_file(d.path().join("house-check.request"))
            .await
            .unwrap();
        assert_eq!(
            request(d.path().into(), "house-check", 2).await.status(),
            StatusCode::TOO_MANY_REQUESTS
        );
    }
    #[tokio::test]
    async fn corrupt_house_ledger_fails_closed() {
        let d = tempfile::tempdir().unwrap();
        tokio::fs::write(d.path().join("requests-house-check.json"), b"broken")
            .await
            .unwrap();
        assert_eq!(
            request(d.path().into(), "house-check", 2).await.status(),
            StatusCode::SERVICE_UNAVAILABLE
        );
    }
}
