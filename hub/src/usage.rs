pub const MAX_REPORT_BYTES: usize = 2 * 1024 * 1024;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema)]
#[serde(default, deny_unknown_fields)]
pub struct Tokens {
    pub input: u64,
    pub output: u64,
    pub cache_read: u64,
    pub cache_write: u64,
    pub total: u64,
}
impl Tokens {
    pub fn add(&mut self, other: &Self) {
        self.input = self.input.saturating_add(other.input);
        self.output = self.output.saturating_add(other.output);
        self.cache_read = self.cache_read.saturating_add(other.cache_read);
        self.cache_write = self.cache_write.saturating_add(other.cache_write);
        self.total = self.total.saturating_add(other.total);
    }
}
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Model {
    pub model: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    pub tokens_today: Tokens,
    pub tokens_week: Tokens,
    #[serde(default)]
    pub requests_today: u64,
    #[serde(default)]
    pub requests_week: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cost_today_usd: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cost_week_usd: Option<f64>,
}
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Window {
    pub used_pct: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub resets_at: Option<DateTime<Utc>>,
}
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Limits {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub five_hour: Option<Window>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub weekly: Option<Window>,
    #[serde(default)]
    pub limit_hit: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub limit_hit_until: Option<DateTime<Utc>>,
    #[serde(default)]
    pub estimated: bool,
}
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Provider {
    pub id: String,
    #[serde(default)]
    pub sources: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    pub models: Vec<Model>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub limits: Option<Limits>,
}
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Report {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub account_limits: Vec<crate::limits::Limit>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub t3: Option<crate::t3::Summary>,
    pub schema: String,
    pub generated_at: DateTime<Utc>,
    pub host: String,
    pub providers: Vec<Provider>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub threads: Vec<Thread>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub machine: Option<Machine>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mock: Option<bool>,
}
impl Report {
    /// Stable diagnostic codes only; never echo names, IDs, titles or payload values.
    pub fn validation_error(&self) -> Option<&'static str> {
        if self.schema != "omarchy-wall.usage/1" {
            return Some("unsupported_schema");
        }
        if self.host.is_empty()
            || self.host.len() > 64
            || !self
                .host
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
        {
            return Some("invalid_host");
        }
        if self.t3.as_ref().is_some_and(|t| !t.validate()) {
            return Some("invalid_t3_metadata");
        }
        if !self.validate() {
            return Some("invalid_usage_metadata");
        }
        None
    }
    pub fn validate(&self) -> bool {
        self.account_limits.len() <= 128
            && self
                .account_limits
                .iter()
                .all(|l| l.valid(self.generated_at))
            && self.t3.as_ref().is_none_or(crate::t3::Summary::validate)
            && self.schema == "omarchy-wall.usage/1"
            && !self.host.is_empty()
            && self.host.len() <= 64
            && self
                .host
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
            && self.threads.len() <= 256
            && self
                .threads
                .iter()
                .all(|t| t.id.len() <= 128 && t.title.len() <= 256)
            && self.providers.len() <= 16
            && self.providers.iter().all(|p| {
                p.id.len() <= 64
                    && p.sources.iter().all(|s| s.len() <= 64)
                    && p.sources.len() <= 16
                    && p.models.len() <= 64
                    && p.models.iter().all(|m| {
                        m.model.len() <= 128
                            && [m.cost_today_usd, m.cost_week_usd]
                                .iter()
                                .flatten()
                                .all(|x| x.is_finite() && *x >= 0.0)
                    })
                    && p.limits.as_ref().is_none_or(|l| {
                        [&l.five_hour, &l.weekly]
                            .iter()
                            .filter_map(|x| x.as_ref())
                            .all(|w| w.used_pct.is_finite() && (0.0..=100.0).contains(&w.used_pct))
                    })
            })
    }
}
#[derive(Clone, Serialize, ToSchema)]
pub struct Merged {
    pub schema: String,
    pub generated_at: DateTime<Utc>,
    pub hosts: Vec<Report>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Thread {
    pub id: String,
    pub title: String,
    pub status: ThreadStatus,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub machine: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub started_at: Option<DateTime<Utc>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ended_at: Option<DateTime<Utc>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub duration_s: Option<u64>,
}
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum ThreadStatus {
    Running,
    Finished,
    Idle,
    Error,
}
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Machine {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub os: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_count: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub load1: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mem_used_pct: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub disk_free_gb: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub uptime_s: Option<u64>,
}
