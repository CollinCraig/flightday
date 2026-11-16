//! Opt-in, public APIs only; persistent cache prevents repeated CelesTrak fetches.
use axum::{
    body::{Body, to_bytes},
    http::Request,
};
use omarchy_wall::hub::{App, Config, router};
use tower::ServiceExt;
#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let a = App::new(Config {
        data_dir: ".local/mission-smoke".into(),
        ..Default::default()
    })
    .await?;
    let orbit = tokio::spawn(omarchy_wall::orbits::ingest(a.clone()));
    let deep = tokio::spawn(omarchy_wall::deep_space::poll(a.clone()));
    for _ in 0..50 {
        {
            let c = a.cache.read().await;
            if c.get("elements")
                .is_some_and(|c| c.fetched_at.is_some() || c.error.is_some())
                && c.get("deep-space").is_some_and(|c| c.fetched_at.is_some())
            {
                break;
            }
        }
        tokio::time::sleep(std::time::Duration::from_secs(1)).await;
    }
    for path in [
        "/v1/objects",
        "/v1/objects/25544/track?minutes=90",
        "/v1/objects/25544/passes",
        "/v1/deep-space",
    ] {
        let r = router(a.clone())?
            .oneshot(Request::builder().uri(path).body(Body::empty())?)
            .await?;
        let status = r.status();
        let b = to_bytes(r.into_body(), 1024 * 1024).await?;
        let v: serde_json::Value = serde_json::from_slice(&b)?;
        println!(
            "{path} HTTP {status} {}",
            serde_json::json!({"objects":v["data"].as_array().map(|x|x.len()),"points":v["points"].as_array().map(|x|x.len()),"source":v["source"],"deep_space":v["data"]["objects"],"available":v["available"]})
        );
    }
    orbit.abort();
    deep.abort();
    Ok(())
}
