use crate::hub::Cached;
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use utoipa::ToSchema;
/// Largest accepted `/v1/prefs` request body.
pub const MAX_PREFS_BYTES: usize = 64 * 1024;
pub const MAX_SCREENS: usize = 64;

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Prefs {
    /// Canonical `launch:<LL id>` or `event:<LL id>`.
    pub pinned_mission_id: Option<String>,
    pub pin_expires_at: Option<DateTime<Utc>>,
    pub priorities: Vec<String>,
    pub hidden_providers: Vec<String>,
    /// Per-screen settings keyed by device id (always present, possibly empty). At most 64.
    pub screens: BTreeMap<String, ScreenPrefs>,
    pub global: GlobalPrefs,
}
impl Default for Prefs {
    fn default() -> Self {
        Self {
            pinned_mission_id: None,
            pin_expires_at: None,
            priorities: vec!["spacex+nasa", "blue-origin+amazon", "usa", "others"]
                .into_iter()
                .map(str::to_owned)
                .collect(),
            hidden_providers: vec![],
            screens: BTreeMap::new(),
            global: GlobalPrefs::default(),
        }
    }
}

/// How one screen is set up. Every field is optional; an absent field means "client default".
#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema, PartialEq)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct ScreenPrefs {
    /// Display name, e.g. "Bedroom TV" (1-64 characters).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    /// Areas shown, in order (ids such as home, space, house, night, status).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub areas: Option<Vec<String>>,
    /// Visible Home tiles, in order; tiles not listed are hidden.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub home_tiles: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub night_look: Option<NightLook>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ambient: Option<AmbientMode>,
    /// Daytime brightness percent, 0-100.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub brightness: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub night_behavior: Option<NightBehavior>,
    /// Brightness percent while dimmed at night, 0-100.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub night_brightness: Option<u8>,
    /// Theme id, e.g. tokyo-night, starship.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub theme: Option<String>,
}

/// Night look: `black` (pure black) or `clock` (night clock). `pure_black` / `night_clock` are accepted as input aliases.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum NightLook {
    #[serde(alias = "pure_black")]
    Black,
    #[serde(alias = "night_clock")]
    Clock,
}
#[derive(Debug, Clone, Copy, Serialize, Deserialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum AmbientMode {
    Still,
    Animated,
    Live,
}
/// What the screen does in the night window: dim to `nightBrightness`, turn the display off, or stay as by day.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum NightBehavior {
    Dim,
    Off,
    StayOn,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema, PartialEq)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub struct GlobalPrefs {
    /// Mirror of the house alarm maximum volume, percent 0-100 (the Home Assistant helper stays authoritative).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub alarm_max_volume: Option<u8>,
    pub launch_priority_tweaks: LaunchTweaks,
}
/// Adjustments on top of `priorities`. Each rule is colon-separated tokens that must all appear in the
/// lowercased provider, vehicle and mission name (e.g. `rocket lab`, `spacex:starlink`). Boosted launches sort
/// ahead of every priority tier, demoted ones after; pins and live webcasts still lead.
#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct LaunchTweaks {
    pub boost: Vec<String>,
    pub demote: Vec<String>,
}

fn slug(s: &str, max: usize) -> bool {
    !s.is_empty()
        && s.len() <= max
        && s.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
}
fn device_id(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 128
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_.:".contains(&b))
}
fn ids(field: &str, v: &[String], max: usize) -> Result<(), String> {
    if v.len() > max {
        return Err(format!("{field}: at most {max} entries"));
    }
    let mut seen = std::collections::HashSet::new();
    for s in v {
        if !slug(s, 32) {
            return Err(format!(
                "{field}: {s:?} must be 1-32 characters of a-z, 0-9, '-' or '_'"
            ));
        }
        if !seen.insert(s) {
            return Err(format!("{field}: duplicate {s:?}"));
        }
    }
    Ok(())
}
fn percent(field: &str, v: Option<u8>) -> Result<(), String> {
    match v {
        Some(n) if n > 100 => Err(format!("{field}: must be 0-100")),
        _ => Ok(()),
    }
}
fn rules(field: &str, v: &[String], max: usize) -> Result<(), String> {
    if v.len() > max {
        return Err(format!("{field}: at most {max} entries"));
    }
    match v.iter().find(|s| s.trim().is_empty() || s.len() > 100) {
        Some(s) => Err(format!("{field}: {s:?} must be 1-100 non-blank characters")),
        None => Ok(()),
    }
}
impl ScreenPrefs {
    fn check(&self, at: &str) -> Result<(), String> {
        if let Some(n) = &self.name
            && (n.trim().is_empty() || n.chars().count() > 64 || n.chars().any(char::is_control))
        {
            return Err(format!("{at}.name: must be 1-64 printable characters"));
        }
        if let Some(a) = &self.areas {
            ids(&format!("{at}.areas"), a, 16)?;
        }
        if let Some(t) = &self.home_tiles {
            ids(&format!("{at}.homeTiles"), t, 32)?;
        }
        percent(&format!("{at}.brightness"), self.brightness)?;
        percent(&format!("{at}.nightBrightness"), self.night_brightness)?;
        if let Some(t) = &self.theme
            && !slug(t, 40)
        {
            return Err(format!(
                "{at}.theme: must be 1-40 characters of a-z, 0-9, '-' or '_'"
            ));
        }
        Ok(())
    }
}
impl Prefs {
    pub fn validate(&self) -> bool {
        self.check().is_ok()
    }
    /// Validates bounds; the error names the offending field.
    pub fn check(&self) -> Result<(), String> {
        if self.priorities.is_empty() {
            return Err("priorities: must not be empty".into());
        }
        rules("priorities", &self.priorities, 32)?;
        rules("hidden_providers", &self.hidden_providers, 64)?;
        if self.pinned_mission_id.as_ref().is_some_and(|s| {
            s.len() > 128 || !(s.starts_with("launch:") || s.starts_with("event:"))
        }) {
            return Err(
                "pinned_mission_id: must be launch:<id> or event:<id>, at most 128 characters"
                    .into(),
            );
        }
        if self.screens.len() > MAX_SCREENS {
            return Err(format!("screens: at most {MAX_SCREENS} screens"));
        }
        for (id, screen) in &self.screens {
            if !device_id(id) {
                return Err(format!(
                    "screens: device id {id:?} must be 1-128 characters of A-Z, a-z, 0-9, '-', '_', '.' or ':'"
                ));
            }
            screen.check(&format!("screens.{id}"))?;
        }
        percent("global.alarmMaxVolume", self.global.alarm_max_volume)?;
        rules(
            "global.launchPriorityTweaks.boost",
            &self.global.launch_priority_tweaks.boost,
            32,
        )?;
        rules(
            "global.launchPriorityTweaks.demote",
            &self.global.launch_priority_tweaks.demote,
            32,
        )
    }
}
/// RFC 7396 JSON merge patch: objects merge recursively, `null` removes a key, anything else replaces.
pub fn merge_patch(target: &mut Value, patch: &Value) {
    let Some(patch) = patch.as_object() else {
        *target = patch.clone();
        return;
    };
    if !target.is_object() {
        *target = json!({});
    }
    let t = target.as_object_mut().unwrap();
    for (k, v) in patch {
        if v.is_null() {
            t.remove(k);
        } else {
            merge_patch(t.entry(k.clone()).or_insert(Value::Null), v);
        }
    }
}
fn time(v: &Value) -> Option<DateTime<Utc>> {
    DateTime::parse_from_rfc3339(v.as_str()?)
        .ok()
        .map(|d| d.with_timezone(&Utc))
}
fn id(kind: &str, v: &Value) -> String {
    format!(
        "{kind}:{}",
        v["id"]
            .as_str()
            .map(str::to_owned)
            .unwrap_or_else(|| v["id"].to_string())
    )
}
fn start(kind: &str, v: &Value) -> Option<DateTime<Utc>> {
    time(&v[if kind == "launch" { "net" } else { "date" }])
}
fn ended(kind: &str, v: &Value, now: DateTime<Utc>) -> bool {
    if kind == "launch" && [3, 4, 7].contains(&v["status"]["id"].as_i64().unwrap_or(0)) {
        return true;
    }
    let end = time(&v["end_date"]).or_else(|| {
        start(kind, v).map(|t| {
            t + if kind == "event" {
                event_duration(v).unwrap_or(Duration::hours(6))
            } else {
                Duration::hours(6)
            }
        })
    });
    end.is_some_and(|t| t < now)
}
fn all(cache: &BTreeMap<String, Cached>) -> Vec<(&'static str, &Value)> {
    [
        ("launch", "launches"),
        ("launch", "previous"),
        ("event", "events"),
    ]
    .iter()
    .flat_map(|(kind, key)| {
        cache
            .get(*key)
            .and_then(|c| c.data["results"].as_array())
            .into_iter()
            .flatten()
            .map(move |v| (*kind, v))
    })
    .collect()
}
/// Expire only from a deadline or affirmative terminal/end evidence, never from a missing/offline feed.
pub fn expire(p: &mut Prefs, cache: &BTreeMap<String, Cached>, now: DateTime<Utc>) -> bool {
    let expired = p.pin_expires_at.is_some_and(|t| t <= now)
        || p.pinned_mission_id.as_ref().is_some_and(|pin| {
            all(cache)
                .iter()
                .any(|(k, v)| id(k, v) == *pin && ended(k, v, now))
        });
    if expired {
        p.pinned_mission_id = None;
        p.pin_expires_at = None;
    }
    expired
}
pub fn prepare(p: &mut Prefs, cache: &BTreeMap<String, Cached>, now: DateTime<Utc>) {
    if p.pinned_mission_id.is_none() {
        p.pin_expires_at = None;
        return;
    }
    if p.pin_expires_at.is_none() {
        let end = all(cache)
            .iter()
            .find(|(k, v)| Some(id(k, v)) == p.pinned_mission_id)
            .and_then(|(k, v)| start(k, v))
            .map(|t| t + Duration::hours(6))
            .unwrap_or(now + Duration::hours(24));
        p.pin_expires_at = Some(end.min(now + Duration::days(30)));
    }
    expire(p, cache, now);
}
fn provider(v: &Value) -> String {
    format!(
        "{} {}",
        v["launch_service_provider"]["name"].as_str().unwrap_or(""),
        v["launch_service_provider"]["abbrev"]
            .as_str()
            .unwrap_or("")
    )
    .to_lowercase()
}
fn combined(v: &Value) -> String {
    let vehicle = v["rocket"]["configuration"]["name"]
        .as_str()
        .unwrap_or("")
        .to_lowercase();
    let name = v["name"].as_str().unwrap_or("").to_lowercase();
    format!("{} {vehicle} {name}", provider(v))
}
fn matches(rule: &str, combined: &str) -> bool {
    rule.to_lowercase()
        .split(':')
        .all(|t| combined.contains(t.trim()))
}
/// 0 boosted, 1 untouched, 2 demoted (boost wins when both match).
fn tweak(p: &Prefs, k: &str, v: &Value) -> u8 {
    if k != "launch" {
        return 1;
    }
    let c = combined(v);
    let t = &p.global.launch_priority_tweaks;
    if t.boost.iter().any(|r| matches(r, &c)) {
        0
    } else if t.demote.iter().any(|r| matches(r, &c)) {
        2
    } else {
        1
    }
}
fn rank(p: &Prefs, v: &Value, tier: u8) -> usize {
    let prov = provider(v);
    let combined = combined(v);
    p.priorities
        .iter()
        .position(|rule| {
            let r = rule.to_lowercase();
            match r.as_str() {
                "spacex+nasa" => tier == 1,
                "blue-origin+amazon" => tier == 2,
                "usa" => tier == 3,
                "spacex:starship" => combined.contains("starship"),
                "nasa:artemis" => {
                    combined.contains("nasa")
                        || combined.contains("artemis")
                        || prov.contains("national aeronautics")
                }
                "others" => true,
                _ => r.split(':').all(|t| combined.contains(t)),
            }
        })
        .unwrap_or(p.priorities.len())
}
pub fn featured(
    p: &Prefs,
    cache: &BTreeMap<String, Cached>,
    now: DateTime<Utc>,
    hours: i64,
) -> Value {
    featured_with_home(p, cache, now, hours, None)
}
pub fn featured_with_home(
    p: &Prefs,
    cache: &BTreeMap<String, Cached>,
    now: DateTime<Utc>,
    _hours: i64,
    home: Option<&crate::home::Home>,
) -> Value {
    let mut candidates = all(cache)
        .into_iter()
        .filter(|(k, v)| {
            !ended(k, v, now)
                && !p
                    .hidden_providers
                    .iter()
                    .any(|h| provider(v).contains(&h.to_lowercase()))
        })
        .collect::<Vec<_>>();
    candidates.sort_by_key(|(k, v)| {
        let pin = p.pinned_mission_id.as_ref().is_some_and(|s| *s == id(k, v))
            && p.pin_expires_at.is_none_or(|t| t > now);
        let live = v["webcast_live"] == true;
        let significance = crate::launch_rank::significance(v, home);
        (
            !pin,
            !live,
            tweak(p, k, v),
            rank(p, v, significance.priority_tier),
            std::cmp::Reverse(if *k == "launch" && significance.priority_tier <= 3 {
                significance.significance_score
            } else {
                0
            }),
            start(k, v).unwrap_or(DateTime::<Utc>::MAX_UTC),
            id(k, v),
        )
    });
    let mut seen = std::collections::HashSet::new();
    candidates.retain(|(k, v)| seen.insert(id(k, v)));
    let selected = candidates
        .first()
        .map(|(k, v)| json!({"id":id(k,v),"kind":k,"data":if *k=="launch" {crate::launch_rank::annotate(v,home)}else{(*v).clone()}}));
    let reason = selected
        .as_ref()
        .map(|v| {
            if p.pinned_mission_id.as_deref() == v["id"].as_str() {
                "pinned"
            } else if v["data"]["webcast_live"] == true {
                "live"
            } else {
                "priority"
            }
        })
        .unwrap_or("unavailable");
    json!({"selected":selected,"reason":reason,"pin_pending":p.pinned_mission_id.is_some()&&reason!="pinned","secondary":candidates.iter().skip(1).take(8).map(|(k,v)|json!({"id":id(k,v),"kind":k,"data":if *k=="launch" {crate::launch_rank::annotate(v,home)}else{(*v).clone()}})).collect::<Vec<_>>(),"sources":(["launches","events"].iter().map(|k|json!({"topic":k,"fetched_at":cache.get(*k).and_then(|c|c.fetched_at),"stale":cache.get(*k).map(|c|c.view()["stale"].clone()).unwrap_or(json!(true))})).collect::<Vec<_>>())})
}

fn event_duration(v: &Value) -> Option<Duration> {
    let s = v["duration"].as_str()?.strip_prefix('P')?;
    let mut num = String::new();
    let mut seconds = 0i64;
    for c in s.chars() {
        if c.is_ascii_digit() {
            num.push(c)
        } else if c == 'T' {
            continue;
        } else {
            let n = num.parse::<i64>().ok()?;
            num.clear();
            seconds = seconds.checked_add(n.checked_mul(match c {
                'D' => 86400,
                'H' => 3600,
                'M' => 60,
                'S' => 1,
                _ => return None,
            })?)?;
        }
    }
    Some(Duration::seconds(seconds))
}
