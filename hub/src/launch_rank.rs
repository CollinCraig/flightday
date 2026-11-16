//! Explainable v1.6.1 launch ranking; metadata heuristics are not visibility forecasts.
use crate::home::Home;
use serde::Serialize;
use serde_json::{Value, json};
#[derive(Clone, Debug, Serialize)]
pub struct Significance {
    pub priority_tier: u8,
    pub significance_score: u8,
    pub significance_reason: &'static str,
}
fn text(v: &Value) -> String {
    v.as_str().unwrap_or("").to_lowercase()
}
fn has(s: &str, needles: &[&str]) -> bool {
    needles.iter().any(|n| s.contains(n))
}
fn usa(v: &Value) -> bool {
    if let Some(s) = v.as_str() {
        return ["usa", "us", "united states", "united states of america"]
            .contains(&s.to_lowercase().as_str());
    }
    if let Some(a) = v.as_array() {
        return a.iter().any(usa);
    }
    [
        "name",
        "country_code",
        "country",
        "countries",
        "iso_3166_1_alpha_3",
        "iso_3166_1_alpha_2",
    ]
    .iter()
    .any(|k| v.get(k).is_some_and(usa))
}
fn number(v: &Value) -> Option<f64> {
    v.as_f64().or_else(|| v.as_str()?.parse().ok())
}
fn cape_near_home(v: &Value, home: Option<&Home>) -> bool {
    let Some(h) = home.filter(|h| h.valid()) else {
        return false;
    };
    let pad = &v["pad"];
    let site = format!("{} {}", text(&pad["name"]), text(&pad["location"]["name"]));
    if !has(&site, &["cape canaveral", "kennedy space center"]) {
        return false;
    }
    let Some(lat) = number(&pad["latitude"]).or_else(|| number(&pad["location"]["latitude"]))
    else {
        return false;
    };
    let Some(lon) = number(&pad["longitude"]).or_else(|| number(&pad["location"]["longitude"]))
    else {
        return false;
    };
    if !(-90.0..=90.0).contains(&lat) || !(-180.0..=180.0).contains(&lon) {
        return false;
    }
    let a = ((lat - h.lat).to_radians() / 2.0).sin().powi(2)
        + h.lat.to_radians().cos()
            * lat.to_radians().cos()
            * ((lon - h.lon).to_radians() / 2.0).sin().powi(2);
    let km = 6371.0 * 2.0 * a.clamp(0.0, 1.0).sqrt().asin();
    km <= 1000.0
}
pub fn significance(v: &Value, home: Option<&Home>) -> Significance {
    let provider = &v["launch_service_provider"];
    let prov = format!("{} {}", text(&provider["name"]), text(&provider["abbrev"]));
    let mission = &v["mission"];
    let name = format!("{} {}", text(&v["name"]), text(&mission["name"]));
    let vehicle = text(&v["rocket"]["configuration"]["name"]);
    let agencies = mission["agencies"]
        .as_array()
        .map(|a| {
            a.iter()
                .map(|a| format!("{} {}", text(&a["name"]), text(&a["abbrev"])))
                .collect::<Vec<_>>()
                .join(" ")
        })
        .unwrap_or_default();
    let nasa = has(
        &format!("{prov} {agencies} {name}"),
        &["nasa", "national aeronautics", "artemis"],
    );
    let top = nasa || prov.contains("spacex");
    let blue = has(
        &format!("{prov} {name}"),
        &["blue origin", "amazon", "kuiper"],
    );
    let us = prov.split_whitespace().any(|w| w == "ula")
        || usa(provider)
        || usa(&v["pad"]["location"])
        || usa(&mission["agencies"])
        || has(
            &prov,
            &[
                "united launch alliance",
                "ula ",
                "firefly",
                "northrop grumman",
                "relativity",
            ],
        );
    let tier = if top {
        1
    } else if blue {
        2
    } else if us {
        3
    } else {
        4
    };
    let crew = v["rocket"]["spacecraft_stage"]["launch_crew"]
        .as_array()
        .is_some_and(|a| !a.is_empty())
        || v["crewed"] == true
        || mission["crewed"] == true
        || name
            .split(|c: char| !c.is_alphanumeric())
            .any(|w| w == "crewed")
        || name.contains("crew-");
    let starship = has(&format!("{vehicle} {name}"), &["starship"]);
    let flagship = nasa
        && (name.contains("artemis")
            || has(
                &format!("{name} {}", text(&mission["description"])),
                &[
                    "flagship",
                    "europa clipper",
                    "james webb",
                    "nancy grace roman",
                    "roman space telescope",
                    "dragonfly",
                    "mars sample return",
                    "mars 2020",
                    "perseverance",
                ],
            ));
    let maiden = has(
        &name,
        &[
            "maiden",
            "inaugural",
            "first flight",
            "debut",
            "new vehicle",
        ],
    ) || v["maiden_flight"] == true;
    let heavy = has(&format!("{vehicle} {name}"), &["falcon heavy", "new glenn"]);
    let routine = has(&name, &["starlink", "kuiper"]) && !maiden;
    let webcast = ["vid_urls", "vidURLs"].iter().any(|key| {
        v[key].as_array().is_some_and(|a| {
            a.iter().any(|x| {
                x["url"].as_str().is_some_and(|s| !s.is_empty())
                    || x.as_str().is_some_and(|s| !s.is_empty())
            })
        })
    });
    let (score, reason) = if crew {
        (80, "crewed mission")
    } else if starship {
        (70, "Starship flight")
    } else if flagship {
        (60, "Artemis or NASA science flagship")
    } else if maiden {
        (50, "maiden flight or new vehicle")
    } else if routine {
        (0, "routine Starlink or Kuiper batch")
    } else if heavy {
        (40, "Falcon Heavy or New Glenn")
    } else if cape_near_home(v, home) {
        (30, "Cape pad within 1000 km of home; visibility heuristic")
    } else if webcast {
        (20, "webcast available")
    } else {
        (10, "routine or unspecified mission")
    };
    Significance {
        priority_tier: tier,
        significance_score: score,
        significance_reason: reason,
    }
}
pub fn annotate(v: &Value, home: Option<&Home>) -> Value {
    let mut v = v.clone();
    if let Some(object) = v.as_object_mut() {
        let s = significance(&Value::Object(object.clone()), home);
        object.insert("priority_tier".into(), json!(s.priority_tier));
        object.insert("significance_score".into(), json!(s.significance_score));
        object.insert("significance_reason".into(), json!(s.significance_reason));
    }
    v
}
pub fn source_view(key: &str, c: &crate::hub::Cached, home: Option<&Home>) -> Value {
    let mut view = c.view();
    if ["launches", "previous"].contains(&key)
        && let Some(results) = view["data"]["results"].as_array_mut()
    {
        for launch in results {
            *launch = annotate(launch, home);
        }
    }
    view
}
