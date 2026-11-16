//! Deliberately approximate launch visualization, not telemetry or flight dynamics.
use crate::hub::App;
use axum::{
    Json,
    extract::{Path, State},
    http::StatusCode,
};
use chrono::{DateTime, Utc};
use serde_json::{Value, json};
fn number(v: &Value) -> Option<f64> {
    v.as_f64()
        .or_else(|| v.as_str()?.parse().ok())
        .filter(|x| x.is_finite())
}
fn destination(lat: f64, lon: f64, az: f64, km: f64) -> (f64, f64) {
    let p = lat.to_radians();
    let l = lon.to_radians();
    let b = az.to_radians();
    let d = km / 6371.0;
    let q = (p.sin() * d.cos() + p.cos() * d.sin() * b.cos())
        .clamp(-1.0, 1.0)
        .asin();
    let r = l + (b.sin() * d.sin() * p.cos()).atan2(d.cos() - p.sin() * q.sin());
    (
        q.to_degrees(),
        (r.to_degrees() + 180.0).rem_euclid(360.0) - 180.0,
    )
}
/// Shared ascent direction; no time, vehicle profile or in-flight requirement.
pub fn azimuth(v: &Value) -> Result<(f64, &'static str), String> {
    inclination_azimuth(v).map(|(az, _, basis)| (az, basis))
}
fn inclination_azimuth(v: &Value) -> Result<(f64, f64, &'static str), String> {
    let lat = number(&v["pad"]["latitude"]).ok_or("pad latitude unavailable")?;
    let orbit = v["mission"]["orbit"]["name"]
        .as_str()
        .unwrap_or("")
        .to_lowercase();
    let mission = v["mission"]["description"]
        .as_str()
        .unwrap_or("")
        .to_lowercase();
    let explicit = number(&v["mission"]["orbit"]["inclination"])
        .or_else(|| number(&v["mission"]["inclination"]));
    let (inc, basis) = if let Some(i) = explicit {
        (i, "LL inclination")
    } else if orbit.contains("sun-synchronous") || orbit == "sso" {
        (97.5, "assumed SSO 97.5 deg")
    } else if orbit.contains("polar") {
        (90.0, "assumed polar 90 deg")
    } else if mission.contains("international space station") || mission.contains("iss") {
        (51.6, "assumed ISS 51.6 deg")
    } else if orbit.contains("geostationary") || orbit.contains("geosynchronous") || orbit == "gto"
    {
        (lat.abs(), "assumed direct east transfer ascent")
    } else {
        return Err("target inclination unavailable".into());
    };
    if !(0.0..=180.0).contains(&inc) || lat.abs() > 89.0 {
        return Err("invalid inclination or polar pad".into());
    }
    let ratio = inc.to_radians().cos() / lat.to_radians().cos();
    if ratio.abs() > 1.00001 {
        return Err("inclination requires unmodeled dogleg".into());
    }
    let az = ratio.clamp(-1.0, 1.0).asin().to_degrees().rem_euclid(360.0);
    Ok((az, inc, basis))
}
pub fn estimate(v: &Value, now: DateTime<Utc>) -> Result<Value, String> {
    let lat = number(&v["pad"]["latitude"]).ok_or("pad latitude unavailable")?;
    let lon = number(&v["pad"]["longitude"]).ok_or("pad longitude unavailable")?;
    if !(-90.0..=90.0).contains(&lat) || !(-180.0..=180.0).contains(&lon) {
        return Err("invalid pad coordinates".into());
    }
    let net = v["net"]
        .as_str()
        .and_then(|s| s.parse::<DateTime<Utc>>().ok())
        .ok_or("launch time unavailable")?;
    if !v["status"]["name"]
        .as_str()
        .is_some_and(|s| s.eq_ignore_ascii_case("in flight"))
    {
        return Err("launch not confirmed In Flight".into());
    }
    let met = (now - net).num_seconds();
    let vehicle = v["rocket"]["configuration"]["name"]
        .as_str()
        .unwrap_or("")
        .to_lowercase();
    let (family, end, range, alt) = if vehicle.contains("falcon") {
        ("Falcon", 540, 1800.0, 200.0)
    } else if vehicle.contains("starship") {
        ("Starship", 540, 2200.0, 200.0)
    } else if vehicle.contains("new glenn") {
        ("New Glenn", 780, 2500.0, 250.0)
    } else if vehicle.contains("electron") {
        ("Electron", 600, 1600.0, 300.0)
    } else if vehicle.contains("vulcan") || vehicle.contains("atlas") {
        ("Centaur family", 900, 3000.0, 200.0)
    } else if vehicle.contains("sls") {
        ("SLS", 510, 1800.0, 160.0)
    } else {
        return Err("vehicle profile unavailable".into());
    };
    if met < 0 || met > end {
        return Err("outside modeled ascent interval; awaiting orbital elements".into());
    }
    let (az, inc, basis) = inclination_azimuth(v)?;
    let point = |t: i64| {
        let u = t as f64 / end as f64;
        let down = range * u * u;
        let height = alt * (3.0 * u * u - 2.0 * u * u * u);
        let (p, l) = destination(lat, lon, az, down);
        json!({"met_seconds":t,"latitude":p,"longitude":l,"altitude_km":height,"downrange_km":down,"velocity_km_s":((2.0*range*u/end as f64).powi(2)+(6.0*alt*u*(1.0-u)/end as f64).powi(2)).sqrt()})
    };
    let points: Vec<_> = (0..=end).step_by(10).map(point).collect();
    let mut boosters = vec![];
    if let Some(stages) = v["rocket"]["launcher_stage"].as_array() {
        for stage in stages {
            let landing = &stage["landing"];
            let kind = landing["type"]["abbrev"].as_str().unwrap_or("");
            if landing["attempt"] != true || !["RTLS", "ASDS"].contains(&kind) {
                continue;
            }
            let sep = 150;
            let finish = if kind == "RTLS" { 480 } else { 540 };
            let sep_u = sep as f64 / end as f64;
            let start_down = range * sep_u * sep_u;
            let start_alt = alt * (3.0 * sep_u * sep_u - 2.0 * sep_u.powi(3));
            let end_down = if kind == "RTLS" { 0.0 } else { 600.0 };
            let path: Vec<_> = (sep..=finish)
                .step_by(10)
                .map(|t| {
                    let u = (t - sep) as f64 / (finish - sep) as f64;
                    let down = start_down + (end_down - start_down) * u;
                    let height = start_alt * (1.0 - u) + 60.0 * (std::f64::consts::PI * u).sin();
                    let (p, l) = destination(lat, lon, az, down);
                    json!({"met_seconds":t,"latitude":p,"longitude":l,"altitude_km":height})
                })
                .collect();
            boosters.push(
                json!({"mode":kind,"estimated":true,"landing_site_estimated":true,"points":path}),
            );
        }
    }
    Ok(
        json!({"id":v["id"],"estimated":true,"source":"analytic visualization v1","vehicle_family":family,"met_seconds":met,"met_basis":"LL NET; actual liftoff may differ","inclination_deg":inc,"inclination_basis":basis,"azimuth_deg":az,"azimuth_branch":"ascending; range safety and doglegs not modeled","current":point(met),"points":points,"booster_returns":boosters,"limitations":"Nominal profile, no live telemetry; ASDS distance assumed 600 km; RTLS returns to pad vicinity"}),
    )
}
#[utoipa::path(get,path="/v1/launches/{id}/trajectory",params(("id"=String,Path,description="LL launch ID")),responses((status=200,description="Estimated ascent or explicit unavailable reason",body=Value),(status=404,description="Launch absent from cache")))]
pub async fn endpoint(State(a): State<App>, Path(id): Path<String>) -> (StatusCode, Json<Value>) {
    let cache = a.cache.read().await;
    for key in ["launches", "previous"] {
        if let Some(c) = cache.get(key)
            && let Some(rows) = c.data["results"].as_array()
            && let Some(v) = rows.iter().find(|r| r["id"] == id)
        {
            if c.view()["stale"] == true {
                return (
                    StatusCode::OK,
                    Json(
                        json!({"available":false,"estimated":true,"reason":"launch source stale"}),
                    ),
                );
            }
            return (
                StatusCode::OK,
                Json(match estimate(v, Utc::now()) {
                    Ok(mut v) => {
                        v["available"] = json!(true);
                        v
                    }
                    Err(e) => json!({"available":false,"estimated":true,"reason":e}),
                }),
            );
        }
    }
    (
        StatusCode::NOT_FOUND,
        Json(json!({"available":false,"error":"launch unavailable"})),
    )
}
