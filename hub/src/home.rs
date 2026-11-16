//! Approximate NOAA solar position and spherical-Earth satellite elevation.
use chrono::{DateTime, Datelike, Timelike, Utc};
use serde::Deserialize;
use serde_json::{Value, json};
#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Home {
    pub lat: f64,
    pub lon: f64,
    #[serde(default)]
    pub elevation: f64,
    #[serde(default)]
    pub time_zone: Option<String>,
}
impl Home {
    pub fn valid(&self) -> bool {
        self.lat.is_finite()
            && self.lon.is_finite()
            && (-90.0..=90.0).contains(&self.lat)
            && (-180.0..=180.0).contains(&self.lon)
            && self.elevation.is_finite()
            && (-500.0..=10000.0).contains(&self.elevation)
            && !(self.lat == 0.0 && self.lon == 0.0)
            && self
                .time_zone
                .as_ref()
                .is_none_or(|s| s.parse::<chrono_tz::Tz>().is_ok())
    }
    pub fn from_ha(v: &Value) -> Option<Self> {
        let h = Self {
            lat: v["latitude"].as_f64()?,
            lon: v["longitude"].as_f64()?,
            elevation: v["elevation"].as_f64().unwrap_or(0.0),
            time_zone: v["time_zone"].as_str().map(str::to_owned),
        };
        h.valid().then_some(h)
    }
    // NOAA https://gml.noaa.gov/grad/solcalc/solareqns.PDF . Approximate,
    // including refraction at sunrise; no terrain or weather horizon modelling.
    pub fn sun_elevation(&self, t: DateTime<Utc>) -> f64 {
        let days = if chrono::NaiveDate::from_ymd_opt(t.year(), 2, 29).is_some() {
            366.0
        } else {
            365.0
        };
        let hour = t.hour() as f64 + t.minute() as f64 / 60.0 + t.second() as f64 / 3600.0;
        let g = std::f64::consts::TAU / days * (t.ordinal0() as f64 + (hour - 12.0) / 24.0);
        let eq = 229.18
            * (0.000075 + 0.001868 * g.cos()
                - 0.032077 * g.sin()
                - 0.014615 * (2.0 * g).cos()
                - 0.040849 * (2.0 * g).sin());
        let dec = 0.006918 - 0.399912 * g.cos() + 0.070257 * g.sin() - 0.006758 * (2.0 * g).cos()
            + 0.000907 * (2.0 * g).sin()
            - 0.002697 * (3.0 * g).cos()
            + 0.00148 * (3.0 * g).sin();
        let ha = ((hour * 60.0 + eq + 4.0 * self.lon) / 4.0 - 180.0).to_radians();
        let lat = self.lat.to_radians();
        (lat.sin() * dec.sin() + lat.cos() * dec.cos() * ha.cos())
            .clamp(-1.0, 1.0)
            .asin()
            .to_degrees()
    }
    pub fn daypart(&self, now: DateTime<Utc>) -> &'static str {
        let e = self.sun_elevation(now);
        if e > 6.0 {
            "day"
        } else if e < -6.0 {
            "night"
        } else if self.sun_elevation(now + chrono::Duration::minutes(5)) > e {
            "dawn"
        } else {
            "dusk"
        }
    }
    pub fn sun_times(&self, now: DateTime<Utc>) -> (Option<DateTime<Utc>>, Option<DateTime<Utc>>) {
        // Find next horizon crossings, handling polar day/night without invented times.
        let mut rise = None;
        let mut set = None;
        let mut prev = self.sun_elevation(now) + 0.833;
        for step in 1..=288 {
            let t = now + chrono::Duration::minutes(step * 5);
            let next = self.sun_elevation(t) + 0.833;
            if prev <= 0.0 && next > 0.0 {
                rise = Some(t);
            }
            if prev > 0.0 && next <= 0.0 {
                set = Some(t);
            }
            prev = next;
        }
        (rise, set)
    }
    pub fn iss(&self, v: &Value, now: DateTime<Utc>) -> Option<Value> {
        let lat = v["latitude"].as_f64()?;
        let lon = v["longitude"].as_f64()?;
        let alt = v["altitude"].as_f64()?;
        let timestamp = v["timestamp"].as_f64()?;
        if !lat.is_finite()
            || !lon.is_finite()
            || !alt.is_finite()
            || !(-90.0..=90.0).contains(&lat)
            || !(-180.0..=180.0).contains(&lon)
            || !(100.0..=1000.0).contains(&alt)
            || (now.timestamp() as f64 - timestamp).abs() > 60.0
        {
            return None;
        }
        let cos = self.lat.to_radians().sin() * lat.to_radians().sin()
            + self.lat.to_radians().cos()
                * lat.to_radians().cos()
                * (lon - self.lon).to_radians().cos();
        let satellite = 6371.0 + alt;
        let observer = 6371.0 + self.elevation / 1000.0;
        let elevation = (satellite * cos - observer)
            .atan2(satellite * (1.0 - cos * cos).max(0.0).sqrt())
            .to_degrees();
        Some(
            json!({"available":true,"elevation_deg":elevation,"overhead":elevation>=10.0,"threshold_deg":10,"optical_visibility_confirmed":false,"observed_at":timestamp}),
        )
    }
}
