//! Shared orbital predictions. TEME -> WGS84 uses GMST, without EOP corrections.
use crate::{
    home::Home,
    hub::{App, Cached},
};
use axum::{
    Json,
    extract::{Path, Query, State},
    http::StatusCode,
};
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;

pub struct Orbit {
    pub elements: sgp4::Elements,
    constants: sgp4::Constants,
}
impl Orbit {
    pub fn new(elements: sgp4::Elements) -> anyhow::Result<Self> {
        let constants = sgp4::Constants::from_elements_afspc_compatibility_mode(&elements)?;
        Ok(Self {
            elements,
            constants,
        })
    }
    pub fn predict(&self, t: DateTime<Utc>) -> anyhow::Result<sgp4::Prediction> {
        let minutes = self
            .elements
            .datetime_to_minutes_since_epoch(&t.naive_utc())?;
        Ok(self.constants.propagate_afspc_compatibility_mode(minutes)?)
    }
    pub fn position(&self, t: DateTime<Utc>) -> anyhow::Result<Position> {
        let p = self.predict(t)?;
        let ecef = rotate(p.position, -gmst(t));
        let (lat, lon, alt) = geodetic(ecef);
        anyhow::ensure!(alt > 0.0 && alt.is_finite(), "decayed or invalid orbit");
        Ok(Position {
            time: t,
            latitude: lat,
            longitude: lon,
            altitude_km: alt,
            velocity_km_s: norm(p.velocity),
            teme_position_km: p.position,
            teme_velocity_km_s: p.velocity,
        })
    }
}
#[derive(Serialize)]
pub struct Position {
    pub time: DateTime<Utc>,
    pub latitude: f64,
    pub longitude: f64,
    pub altitude_km: f64,
    pub velocity_km_s: f64,
    pub teme_position_km: [f64; 3],
    pub teme_velocity_km_s: [f64; 3],
}
pub fn norm(v: [f64; 3]) -> f64 {
    v.iter().map(|x| x * x).sum::<f64>().sqrt()
}
fn rotate(v: [f64; 3], a: f64) -> [f64; 3] {
    [
        v[0] * a.cos() - v[1] * a.sin(),
        v[0] * a.sin() + v[1] * a.cos(),
        v[2],
    ]
}
fn gmst(t: DateTime<Utc>) -> f64 {
    let jd = t.timestamp_millis() as f64 / 86400000.0 + 2440587.5;
    let c = (jd - 2451545.0) / 36525.0;
    (280.46061837 + 360.98564736629 * (jd - 2451545.0) + 0.000387933 * c * c
        - c * c * c / 38710000.0)
        .rem_euclid(360.0)
        .to_radians()
}
fn geodetic(p: [f64; 3]) -> (f64, f64, f64) {
    let r = p[0].hypot(p[1]);
    let mut lat = p[2].atan2(r);
    let e2 = 0.00669437999014;
    for _ in 0..10 {
        let n = 6378.137 / (1.0 - e2 * lat.sin().powi(2)).sqrt();
        lat = (p[2] + e2 * n * lat.sin()).atan2(r);
    }
    let n = 6378.137 / (1.0 - e2 * lat.sin().powi(2)).sqrt();
    let alt = if lat.cos().abs() > 1e-8 {
        r / lat.cos() - n
    } else {
        p[2].abs() - 6356.752314245
    };
    (lat.to_degrees(), p[1].atan2(p[0]).to_degrees(), alt)
}
fn elevation(h: &Home, p: [f64; 3], t: DateTime<Utc>) -> f64 {
    let p = rotate(p, -gmst(t));
    let lat = h.lat.to_radians();
    let lon = h.lon.to_radians();
    let n = 6378.137 / (1.0 - 0.00669437999014 * lat.sin().powi(2)).sqrt();
    let alt = h.elevation / 1000.0;
    let d = [
        p[0] - (n + alt) * lat.cos() * lon.cos(),
        p[1] - (n + alt) * lat.cos() * lon.sin(),
        p[2] - (n * (1.0 - 0.00669437999014) + alt) * lat.sin(),
    ];
    ((d[0] * lat.cos() * lon.cos() + d[1] * lat.cos() * lon.sin() + d[2] * lat.sin()) / norm(d))
        .clamp(-1.0, 1.0)
        .asin()
        .to_degrees()
}
// Low precision geocentric Sun direction in equatorial coordinates; cylindrical shadow.
fn sunlit(p: [f64; 3], t: DateTime<Utc>) -> bool {
    let d = t.timestamp() as f64 / 86400.0 + 2440587.5 - 2451545.0;
    let g = (357.529 + 0.98560028 * d).to_radians();
    let l = (280.459 + 0.98564736 * d + 1.915 * g.sin() + 0.020 * (2.0 * g).sin()).to_radians();
    let e = (23.439 - 0.00000036 * d).to_radians();
    let sun = [l.cos(), l.sin() * e.cos(), l.sin() * e.sin()];
    let dot = p.iter().zip(sun).map(|(x, y)| x * y).sum::<f64>();
    dot >= 0.0 || (norm(p).powi(2) - dot * dot).max(0.0).sqrt() > 6378.137
}
pub fn passes_for(o: &Orbit, h: &Home, now: DateTime<Utc>) -> anyhow::Result<Value> {
    let mut result = Vec::new();
    let mut rise = None;
    let mut peak = now;
    let mut max = -90.0_f64;
    let mut visible = false;
    // Start one orbit before now so ongoing passes have an actual rise time.
    for step in -360..=5760 {
        let t = now + Duration::seconds(step * 15);
        let p = o.predict(t)?;
        let el = elevation(h, p.position, t);
        if el > 0.0 {
            if rise.is_none() {
                rise = Some(t);
                max = el;
                peak = t;
                visible = false;
            }
            if el > max {
                max = el;
                peak = t;
            }
            visible |= el >= 10.0 && h.sun_elevation(t) < -6.0 && sunlit(p.position, t);
        } else if let Some(start) = rise.take() {
            if t > now {
                result.push(json!({"rise":start,"culmination":peak,"set":t,"max_elevation_deg":max,"visible":visible}));
            }
            if result.len() >= 12 {
                break;
            }
        }
    }
    Ok(
        json!({"available":true,"passes":result,"window_hours":24,"resolution_seconds":15,"visibility_estimated":true,"visibility_rule":"elevation >=10 deg, home Sun <-6 deg, satellite outside cylindrical Earth shadow; no clouds/terrain"}),
    )
}
fn tracked(e: &sgp4::Elements) -> bool {
    let name = e.object_name.as_deref().unwrap_or("").to_uppercase();
    [25544, 20580, 48274].contains(&e.norad_id)
        || name.contains("CREW DRAGON")
        || name.contains("STARLINER")
        || name.contains("TIANGONG")
}
pub fn parse_elements(v: &Value) -> anyhow::Result<Vec<sgp4::Elements>> {
    let elements: Vec<sgp4::Elements> = serde_json::from_value(v.clone())?;
    anyhow::ensure!(!elements.is_empty(), "empty element set");
    for e in &elements {
        Orbit::new(e.clone())?;
    }
    Ok(elements)
}
async fn catalog(a: &App) -> (Vec<Orbit>, Value) {
    let cache = a.cache.read().await;
    let c = cache.get("elements");
    let orbits = c
        .and_then(|c| parse_elements(&c.data).ok())
        .unwrap_or_default()
        .into_iter()
        .filter(tracked)
        .filter_map(|e| Orbit::new(e).ok())
        .collect();
    let meta = c
        .map(|c| {
            let mut v = c.view();
            v.as_object_mut().unwrap().remove("data");
            v
        })
        .unwrap_or(json!({"stale":true,"error":"elements unavailable"}));
    (orbits, meta)
}
pub async fn objects_value(a: &App) -> Value {
    let (orbits, meta) = catalog(a).await;
    let now = Utc::now();
    let objects:Vec<Value>=orbits.iter().map(|o|{
        let epoch=o.elements.datetime.and_utc();let age=(now-epoch).num_seconds();
        let position=if age.abs()<=7*86400 {o.position(now).ok()} else {None};
        json!({"id":o.elements.norad_id.to_string(),"name":o.elements.object_name,"epoch":epoch,"element_age_seconds":age,"elements_stale":age.abs()>3*86400,"available":position.is_some(),"position":position,"source":"CelesTrak GP / SGP4","crew_status":"not independently verified"})
    }).collect();
    json!({"generated_at":now,"data":objects,"source":meta})
}
#[utoipa::path(get,path="/v1/objects",responses((status=200,description="SGP4 positions with element age and source freshness",body=Value)))]
pub async fn objects(State(a): State<App>) -> Json<Value> {
    Json(objects_value(&a).await)
}
#[derive(Deserialize)]
pub struct TrackQuery {
    pub minutes: Option<i32>,
}
async fn find(a: &App, id: &str) -> Result<(Orbit, Value), (StatusCode, Json<Value>)> {
    let (list, meta) = catalog(a).await;
    let o = list
        .into_iter()
        .find(|o| o.elements.norad_id.to_string() == id)
        .ok_or((
            StatusCode::NOT_FOUND,
            Json(json!({"error":"object unavailable","source":meta})),
        ))?;
    if (Utc::now() - o.elements.datetime.and_utc())
        .num_seconds()
        .abs()
        > 7 * 86400
    {
        return Err((
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({"error":"elements older than seven days"})),
        ));
    }
    Ok((o, meta))
}
#[utoipa::path(get,path="/v1/objects/{id}/track",params(("id"=String,Path,description="NORAD ID"),("minutes"=Option<i32>,Query,description="-90..90; default symmetric +/-90 minutes")),responses((status=200,description="Ground track, 30 second spacing",body=Value),(status=400,description="Invalid minutes"),(status=404,description="Unknown object"),(status=503,description="Invalid elements")))]
pub async fn track(
    State(a): State<App>,
    Path(id): Path<String>,
    Query(q): Query<TrackQuery>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let n = q.minutes.unwrap_or(90);
    if !(-90..=90).contains(&n) {
        return Err((
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"minutes must be -90..90"})),
        ));
    }
    let (o, meta) = find(&a, &id).await?;
    let now = Utc::now();
    let (start, end) = if q.minutes.is_none() {
        (-90 * 60, 90 * 60)
    } else {
        (n.min(0) * 60, n.max(0) * 60)
    };
    let points: Result<Vec<_>, _> = (start..=end)
        .step_by(30)
        .map(|s| o.position(now + Duration::seconds(s as i64)))
        .collect();
    points
        .map(|p| Json(json!({"id":id,"epoch":o.elements.datetime,"source":meta,"points":p})))
        .map_err(|_| {
            (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error":"propagation failed"})),
            )
        })
}
#[utoipa::path(get,path="/v1/objects/{id}/passes",params(("id"=String,Path,description="NORAD ID")),responses((status=200,description="Next passes or home unavailable",body=Value),(status=404,description="Unknown object"),(status=503,description="Invalid elements")))]
pub async fn passes(
    State(a): State<App>,
    Path(id): Path<String>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let (o, meta) = find(&a, &id).await?;
    let Some(home) = a.home.read().await.clone() else {
        return Ok(Json(json!({"available":false,"reason":"home unavailable"})));
    };
    // Run bounded 24-hour propagation away from the async reactor.
    let value = tokio::task::spawn_blocking(move || passes_for(&o, &home, Utc::now())).await;
    match value {
        Ok(Ok(mut v)) => {
            v["source"] = meta;
            Ok(Json(v))
        }
        _ => Err((
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({"error":"pass prediction failed"})),
        )),
    }
}

pub async fn load_cache(a: &App, key: &str) -> Option<Cached> {
    tokio::fs::read(a.config.data_dir.join(format!("{key}.json")))
        .await
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
}
pub async fn save_cache(a: &App, key: &str, c: &Cached) -> anyhow::Result<()> {
    crate::hub::atomic(
        &a.config.data_dir.join(format!("{key}.json")),
        &serde_json::to_vec(c)?,
    )
    .await?;
    a.cache.write().await.insert(key.to_owned(), c.clone());
    Ok(())
}
pub async fn ingest(a: App) {
    let mut old = load_cache(&a, "elements").await;
    loop {
        if let Some(c) = &old {
            a.cache.write().await.insert("elements".into(), c.clone());
            if c.error.as_deref().is_some_and(|e| e.starts_with("HALTED")) {
                return;
            }
            tokio::time::sleep(std::time::Duration::from_secs(
                (c.next_attempt - Utc::now()).num_seconds().max(0) as u64,
            ))
            .await;
        }
        // Reserve the next request time durably before any outbound request (restart-safe).
        let mut c = old.clone().unwrap_or(Cached {
            data: Value::Null,
            fetched_at: None,
            next_attempt: Utc::now(),
            error: None,
            ttl_seconds: 7200,
        });
        c.next_attempt = Utc::now() + Duration::seconds(7200 + rand::random_range(0..120));
        if save_cache(&a, "elements", &c).await.is_err() {
            eprintln!("elements cache unwritable; polling stopped");
            return;
        }
        match fetch_elements(&a).await {
            Ok(v) => {
                c.data = v;
                c.fetched_at = Some(Utc::now());
                c.error = None;
            }
            Err(e) => {
                c.error = Some(format!("HALTED: {e}; operator investigation required"));
                eprintln!("CelesTrak polling halted: {e}");
            }
        }
        if save_cache(&a, "elements", &c).await.is_err() {
            return;
        }
        old = Some(c);
    }
}
async fn fetch_elements(a: &App) -> anyhow::Result<Value> {
    let mut all = BTreeMap::new();
    for query in ["GROUP=stations", "CATNR=20580", "CATNR=48274"] {
        if query == "CATNR=48274" && all.contains_key(&48274) {
            continue;
        }
        let r = a
            .client
            .get(format!(
                "https://celestrak.org/NORAD/elements/gp.php?{query}&FORMAT=JSON"
            ))
            .send()
            .await?;
        anyhow::ensure!(r.status() == StatusCode::OK, "HTTP {}", r.status());
        let bytes = crate::hub::bounded(r, 4 * 1024 * 1024)
            .await
            .map_err(anyhow::Error::msg)?;
        for e in parse_elements(&serde_json::from_slice(&bytes)?)? {
            if tracked(&e) {
                all.insert(e.norad_id, e);
            }
        }
    }
    Ok(serde_json::to_value(all.into_values().collect::<Vec<_>>())?)
}

#[cfg(test)]
mod geometry_tests {
    use super::*;
    #[test]
    fn geodetic_axes_and_earth_shadow() {
        let (lat, lon, alt) = geodetic([6378.137 + 400.0, 0.0, 0.0]);
        assert!(lat.abs() < 1e-8 && lon.abs() < 1e-8 && (alt - 400.0).abs() < 1e-8);
        let t = "2026-03-20T12:00:00Z".parse().unwrap();
        assert!(sunlit([7000.0, 0.0, 0.0], t));
        assert!(!sunlit([-7000.0, 0.0, 0.0], t));
        assert!(sunlit([-7000.0, 7000.0, 0.0], t));
    }
}
