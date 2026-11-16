//! Signed outbound device transport. Never logs responses or credentials.
use super::contract;
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use chrono::{DateTime, Utc};
use ed25519_dalek::{Signer, SigningKey};
use serde_json::{Value, json};
use std::time::Duration;

pub const TS_HEADER: &str = "x-device-timestamp";
pub const NONCE_HEADER: &str = "x-device-nonce";
pub const SIG_HEADER: &str = "x-device-signature";
pub fn canonical(method: &str, path: &str, ts: &str, nonce: &str, body: &[u8]) -> String {
    use sha2::{Digest, Sha256};
    format!(
        "{method}\n{path}\n{ts}\n{nonce}\n{:x}",
        Sha256::digest(body)
    )
}
pub struct Relay {
    client: reqwest::Client,
    url: String,
    key: SigningKey,
    pub poll: Poll,
    pub retry_status: u16,
}
#[derive(Default)]
pub struct Poll {
    empty: u8,
    backoff: u64,
    pub not_before: Option<DateTime<Utc>>,
}
impl Poll {
    pub fn success(&mut self, empty: bool, quiet: bool) -> u64 {
        self.backoff = 0;
        self.empty = if empty {
            self.empty.saturating_add(1)
        } else {
            0
        };
        if self.empty >= 3 {
            60
        } else if quiet {
            30
        } else {
            10
        }
    }
    pub fn failure(&mut self, retry: Option<&str>, now: DateTime<Utc>) -> u64 {
        self.backoff = (self.backoff.max(5) * 2).min(600);
        let seconds = retry
            .and_then(|s| {
                s.parse::<u64>().ok().or_else(|| {
                    httpdate::parse_http_date(s)
                        .ok()
                        .and_then(|t| t.duration_since(std::time::SystemTime::from(now)).ok())
                        .map(|d| d.as_secs().saturating_add(1))
                })
            })
            .unwrap_or(0)
            .max(self.backoff);
        self.not_before = Some(
            now.checked_add_signed(chrono::Duration::seconds(seconds.min(315360000) as i64))
                .unwrap_or(DateTime::<Utc>::MAX_UTC),
        );
        seconds
    }
}
impl Relay {
    pub fn new(url: &str, _device: String, key: SigningKey) -> anyhow::Result<Self> {
        let u = reqwest::Url::parse(url)?;
        anyhow::ensure!(
            (u.scheme() == "https"
                || u.scheme() == "http"
                    && matches!(u.host_str(), Some("127.0.0.1" | "localhost" | "[::1]")))
                && u.username().is_empty()
                && u.password().is_none()
                && u.query().is_none()
                && u.fragment().is_none()
                && u.path() == "/",
            "invalid relay configuration"
        );
        Ok(Self {
            client: reqwest::Client::builder()
                .redirect(reqwest::redirect::Policy::none())
                .timeout(Duration::from_secs(15))
                .build()?,
            url: url.trim_end_matches('/').into(),
            key,
            poll: Poll::default(),
            retry_status: 503,
        })
    }
    pub async fn send(
        &mut self,
        method: &str,
        path: &str,
        body: Option<&Value>,
    ) -> anyhow::Result<Value> {
        anyhow::ensure!(
            self.poll.not_before.is_none_or(|t| t <= Utc::now()),
            "relay_backoff"
        );
        let bytes = body.map(serde_jcs::to_vec).transpose()?.unwrap_or_default();
        let ts = Utc::now().timestamp().to_string();
        let nonce = URL_SAFE_NO_PAD.encode(rand::random::<[u8; 24]>());
        let sig = self
            .key
            .sign(canonical(method, path, &ts, &nonce, &bytes).as_bytes());
        let response = self
            .client
            .request(
                reqwest::Method::from_bytes(method.as_bytes())?,
                format!("{}{path}", self.url),
            )
            .header(TS_HEADER, ts)
            .header(NONCE_HEADER, nonce)
            .header(SIG_HEADER, URL_SAFE_NO_PAD.encode(sig.to_bytes()))
            .header("content-type", "application/json")
            .body(bytes)
            .send()
            .await
            .map_err(|_| anyhow::anyhow!("relay_unavailable"))?;
        if response.status().as_u16() == 429 || response.status().as_u16() == 503 {
            self.retry_status = response.status().as_u16();
            self.poll.failure(
                response
                    .headers()
                    .get("retry-after")
                    .and_then(|x| x.to_str().ok()),
                Utc::now(),
            );
            anyhow::bail!("relay_backoff")
        }
        if response.status().as_u16() == 401 {
            let v: Value = response.json().await.unwrap_or(Value::Null);
            if v["error"]["code"] == "reconsent_required" {
                anyhow::bail!("reconsent_required")
            }
            anyhow::bail!("unauthorized")
        }
        if !response.status().is_success() {
            let v: Value = response.json().await.unwrap_or(Value::Null);
            anyhow::bail!(
                "{}",
                match v["error"]["code"].as_str() {
                    Some("expired") => "expired",
                    Some("fingerprint_mismatch") => "fingerprint_mismatch",
                    Some("ambiguous") => "ambiguous",
                    _ => "relay_refused",
                }
            )
        }

        let mut response = response;
        let mut bytes = Vec::new();
        while let Some(chunk) = response
            .chunk()
            .await
            .map_err(|_| anyhow::anyhow!("relay_invalid"))?
        {
            anyhow::ensure!(bytes.len() + chunk.len() <= 262144, "relay_invalid");
            bytes.extend_from_slice(&chunk);
        }
        serde_json::from_slice(&bytes).map_err(|_| anyhow::anyhow!("relay_invalid"))
    }
    pub async fn pull(&mut self) -> anyhow::Result<Vec<Value>> {
        let v = self
            .send("GET", "/products/flightday/device/pull", None)
            .await?;
        let items = v["items"]
            .as_array()
            .filter(|a| a.len() <= 50)
            .ok_or_else(|| anyhow::anyhow!("relay_invalid"))?;
        Ok(items.clone())
    }
    pub async fn result(&mut self, result: &Value) -> anyhow::Result<()> {
        anyhow::ensure!(
            contract::valid_schema("action-result", result)
                && result["seq"]
                    .as_u64()
                    .is_some_and(|n| n <= 9007199254740991),
            "invalid_result"
        );
        let receipt = self
            .send(
                "POST",
                "/products/flightday/device/results",
                Some(&json!({"results":[result]})),
            )
            .await?;
        let rejected = receipt["rejected"]
            .as_array()
            .ok_or_else(|| anyhow::anyhow!("relay_invalid"))?;
        anyhow::ensure!(
            contract::valid_schema("relay#stored", &receipt)
                && receipt["stored"]
                    .as_u64()
                    .unwrap_or(2)
                    .saturating_add(receipt["duplicate"].as_u64().unwrap_or(2))
                    .saturating_add(rejected.len() as u64)
                    == 1,
            "relay_invalid"
        );
        if let Some(r) = rejected.first() {
            anyhow::ensure!(
                r["requestId"] == result["requestId"] && r["seq"] == result["seq"],
                "relay_invalid"
            );
            anyhow::bail!(
                "{}",
                match r["code"].as_str() {
                    Some("id_conflict") => "id_conflict",
                    Some("seq_stale") => "seq_stale",
                    Some("not_found") => "not_found",
                    _ => "relay_invalid",
                }
            );
        }
        anyhow::ensure!(
            receipt["stored"].as_u64().unwrap_or(0) + receipt["duplicate"].as_u64().unwrap_or(0)
                == 1,
            "relay_invalid"
        );
        Ok(())
    }
    pub async fn ack(&mut self, id: &Value) -> anyhow::Result<()> {
        self.send(
            "POST",
            "/products/flightday/device/ack",
            Some(&json!({"ids":[id]})),
        )
        .await?;
        Ok(())
    }
    pub async fn state(&mut self, state: &Value) -> anyhow::Result<()> {
        contract::validate("house-state", state, Utc::now(), &json!({}))
            .map_err(|_| anyhow::anyhow!("invalid_state"))?;
        self.send("PUT", "/products/flightday/device/state", Some(state))
            .await?;
        Ok(())
    }
    pub async fn revoke_all(&mut self) -> anyhow::Result<()> {
        self.send(
            "POST",
            "/products/flightday/device/revoke",
            Some(&json!({"product":"flightday","all":true})),
        )
        .await?;
        Ok(())
    }
}
