//! Horizons geometric vectors, ICRF equatorial axes, kilometers, UTC epochs.
use crate::{
    hub::{App, Cached},
    orbits::{load_cache, norm, save_cache},
};
use axum::{Json, extract::State};
use chrono::{DateTime, Duration, Utc};
use serde_json::{Value, json};

pub fn parse_vector(v: &Value) -> anyhow::Result<[f64; 3]> {
    anyhow::ensure!(
        v["signature"]["version"] == "1.2" || v["signature"]["version"] == "1.3",
        "unsupported Horizons response version"
    );
    anyhow::ensure!(v.get("error").is_none(), "Horizons returned an error");
    let text = v["result"]
        .as_str()
        .ok_or_else(|| anyhow::anyhow!("missing result"))?;
    let data = text
        .split("$$SOE")
        .nth(1)
        .and_then(|s| s.split("$$EOE").next())
        .ok_or_else(|| anyhow::anyhow!("no ephemeris for requested epoch"))?;
    let line = data
        .lines()
        .find(|s| !s.trim().is_empty())
        .ok_or_else(|| anyhow::anyhow!("empty vectors"))?;
    let fields: Vec<_> = line.split(',').map(str::trim).collect();
    anyhow::ensure!(fields.len() >= 5, "invalid vector row");
    let p = [
        fields[2].parse::<f64>()?,
        fields[3].parse::<f64>()?,
        fields[4].parse::<f64>()?,
    ];
    anyhow::ensure!(p.iter().all(|x| x.is_finite()), "nonfinite vector");
    Ok(p)
}
async fn vector(a: &App, target: &str, center: &str, t: DateTime<Utc>) -> anyhow::Result<[f64; 3]> {
    let epoch = format!("'{}'", t.format("%Y-%m-%d %H:%M:%S"));
    let command = format!("'{target}'");
    let center = format!("'500@{center}'");
    let r = a
        .client
        .get("https://ssd.jpl.nasa.gov/api/horizons.api")
        .query(&[
            ("format", "json"),
            ("COMMAND", command.as_str()),
            ("CENTER", center.as_str()),
            ("EPHEM_TYPE", "VECTORS"),
            ("OBJ_DATA", "NO"),
            ("MAKE_EPHEM", "YES"),
            ("TLIST", epoch.as_str()),
            ("TLIST_TYPE", "CAL"),
            ("TIME_TYPE", "UT"),
            ("REF_PLANE", "FRAME"),
            ("REF_SYSTEM", "ICRF"),
            ("OUT_UNITS", "KM-S"),
            ("VEC_TABLE", "1"),
            ("VEC_CORR", "NONE"),
            ("CSV_FORMAT", "YES"),
        ])
        .send()
        .await?;
    if !r.status().is_success() {
        let retry = r
            .headers()
            .get("retry-after")
            .and_then(|v| v.to_str().ok())
            .map(crate::hub::retry_after)
            .unwrap_or(0);
        anyhow::bail!("HTTP {}; retry_after={retry}", r.status());
    }
    let b = crate::hub::bounded(r, 1024 * 1024)
        .await
        .map_err(anyhow::Error::msg)?;
    parse_vector(&serde_json::from_slice(&b)?)
}
#[utoipa::path(get,path="/v1/deep-space",responses((status=200,description="Cached Horizons vectors and per-object availability",body=Value)))]
pub async fn endpoint(State(a): State<App>) -> Json<Value> {
    Json(
        a.cache
            .read()
            .await
            .get("deep-space")
            .map(Cached::view)
            .unwrap_or(json!({"data":null,"stale":true,"error":"Horizons cache unavailable"})),
    )
}
pub async fn poll(a: App) {
    let mut old = load_cache(&a, "deep-space").await;
    loop {
        if let Some(c) = &old {
            a.cache.write().await.insert("deep-space".into(), c.clone());
            tokio::time::sleep(std::time::Duration::from_secs(
                (c.next_attempt - Utc::now()).num_seconds().max(0) as u64,
            ))
            .await;
        }
        let now = Utc::now();
        let mut c = old.clone().unwrap_or(Cached {
            data: Value::Null,
            fetched_at: None,
            next_attempt: now,
            error: None,
            ttl_seconds: 3600,
        });
        c.next_attempt = now + Duration::hours(1);
        if save_cache(&a, "deep-space", &c).await.is_err() {
            return;
        }
        let mut targets = vec![("jwst", "-170".to_string())];
        // IDs vary by Artemis mission. Use a confirmed ID override if the name is ambiguous.
        // A dated activation override covers missions after LL marks the launch successful.
        let active = {
            let cache = a.cache.read().await;
            ["launches", "previous"]
                .iter()
                .filter_map(|k| cache.get(*k))
                .filter(|c| {
                    c.error.is_none()
                        && c.fetched_at
                            .is_some_and(|t| (now - t).num_seconds() < c.ttl_seconds as i64)
                })
                .any(|c| {
                    c.data["results"].as_array().is_some_and(|rows| {
                        rows.iter().any(|r| {
                            let name =
                                format!("{} {}", r["name"], r["mission"]["name"]).to_lowercase();
                            r["status"]["name"]
                                .as_str()
                                .is_some_and(|s| s.eq_ignore_ascii_case("in flight"))
                                && (name.contains("artemis") || name.contains("orion"))
                        })
                    })
                })
        };
        if active
            || (a.config.orion_horizons_id.is_some()
                && a.config.orion_active_until.is_some_and(|t| t > now))
        {
            targets.push((
                "orion",
                a.config
                    .orion_horizons_id
                    .clone()
                    .unwrap_or_else(|| "Orion".into()),
            ));
        }
        let mut rows = vec![];
        let mut failed = false;
        let mut retry = 3600;
        for (id, target) in targets {
            let result=async {
                let earth=vector(&a,&target,"399",now).await?;
                let moon=vector(&a,&target,"301",now).await?;
                let sun=vector(&a,&target,"10",now).await?;
                Ok::<_,anyhow::Error>(json!({"id":id,"horizons_id":target,"available":true,"epoch":now,"frame":"ICRF equatorial","units":"km","time_scale":"UTC","geocentric_position_km":earth,"heliocentric_position_km":sun,"distance_earth_km":norm(earth),"distance_moon_km":norm(moon)}))
            }.await;
            match result {
                Ok(v) => rows.push(v),
                Err(e) => {
                    failed = true;
                    if let Some(s) = e.to_string().split("retry_after=").nth(1) {
                        retry = retry.max(s.parse::<i64>().unwrap_or(3600));
                    }
                    let previous = c.data["objects"]
                        .as_array()
                        .and_then(|r| r.iter().find(|r| r["id"] == id))
                        .cloned();
                    rows.push(json!({"id":id,"available":false,"error":e.to_string(),"last_known":previous.and_then(|p|if p["available"]==true {Some(p)} else {p.get("last_known").filter(|v| !v.is_null()).cloned()})}));
                    // Avoid further queries this cycle after an upstream failure.
                    break;
                }
            }
        }
        if !rows.iter().any(|r| r["id"] == "orion") {
            rows.push(json!({"id":"orion","available":false,"reason":"requires fresh LL In Flight evidence; ambiguous Horizons names need orion_horizons_id"}));
        }
        c.data = json!({"objects":rows});
        c.fetched_at = Some(now);
        c.error = failed.then(|| "one or more Horizons targets unavailable".into());
        c.next_attempt = now + Duration::seconds(if failed { retry.max(7200) } else { 3600 });
        if save_cache(&a, "deep-space", &c).await.is_err() {
            return;
        }
        let _ = a.tx.send(json!({"topic":"deep-space","data":c.view()}));
        old = Some(c);
    }
}
