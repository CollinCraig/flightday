//! Loopback-only protocol double. No OAuth or house access; seed via receiver API.
use super::{contract, pairing, relay};
use axum::{
    Json, Router,
    extract::{Request, State},
    http::StatusCode,
    response::{IntoResponse, Response},
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use chrono::{DateTime, Duration, Utc};
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use serde_json::{Value, json};
use std::{collections::BTreeMap, sync::Arc};
use tokio::sync::Mutex;
#[derive(Default)]
pub struct Store {
    pub items: Vec<Value>,
    pub pairing: Vec<Value>,
    pub pending_polls: u64,
    pair_history: Vec<(String, DateTime<Utc>)>,
    pub results: BTreeMap<String, Value>,
    pub state: Option<Value>,
    leases: BTreeMap<String, DateTime<Utc>>,
    nonces: BTreeMap<String, DateTime<Utc>>,
    pub revoked: bool,
    pub revoked_families: Vec<String>,
    owned: BTreeMap<String, DateTime<Utc>>,
    pub throttle: Option<(u16, u64)>,
}
#[derive(Clone)]
pub struct Double {
    pub store: Arc<Mutex<Store>>,
    key: VerifyingKey,
}
impl Double {
    pub fn new(_device: String, key: VerifyingKey) -> Self {
        Self {
            store: Arc::default(),
            key,
        }
    }
    pub async fn listen(self) -> anyhow::Result<(String, tokio::task::JoinHandle<()>)> {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let url = format!("http://{}", listener.local_addr()?);
        let app = Router::new().fallback(handler).with_state(self);
        let task = tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
        Ok((url, task))
    }
}
fn error(status: u16, code: &str) -> Response {
    (
        StatusCode::from_u16(status).unwrap(),
        Json(json!({"error":{"code":code,"message":"Device request refused.","path":""}})),
    )
        .into_response()
}
async fn handler(State(d): State<Double>, req: Request) -> Response {
    let method = req.method().to_string();
    let path = req.uri().to_string();
    let h = req.headers().clone();
    let now = Utc::now();
    let get = |k: &str| h.get(k).and_then(|v| v.to_str().ok()).unwrap_or("");
    let ts = get(relay::TS_HEADER);
    let nonce = get(relay::NONCE_HEADER);
    if h.keys()
        .filter(|k| k.as_str().starts_with("x-device-"))
        .count()
        != 3
        || h.contains_key("x-device-id")
        || !contract::matches(r"^\d{10}$", ts)
        || ts
            .parse::<i64>()
            .map_or(true, |t| now.timestamp().abs_diff(t) > 300)
        || !contract::matches(r"^[A-Za-z0-9_-]{22,100}$", nonce)
    {
        return error(401, "unauthorized");
    }
    let Ok(bytes) = axum::body::to_bytes(req.into_body(), 205824).await else {
        return error(413, "too_large");
    };
    let Ok(sig) = URL_SAFE_NO_PAD
        .decode(get(relay::SIG_HEADER))
        .ok()
        .and_then(|s| Signature::from_slice(&s).ok())
        .ok_or(())
    else {
        return error(401, "unauthorized");
    };
    if d.key
        .verify(
            relay::canonical(&method, &path, ts, nonce, &bytes).as_bytes(),
            &sig,
        )
        .is_err()
    {
        return error(401, "unauthorized");
    }
    let mut s = d.store.lock().await;
    s.nonces.retain(|_, t| *t > now - Duration::minutes(10));
    if s.nonces.insert(nonce.into(), now).is_some() {
        return error(401, "unauthorized");
    }
    if let Some((status, secs)) = s.throttle {
        let mut e = error(
            status,
            if status == 401 {
                "reconsent_required"
            } else if status == 429 {
                "rate_limited"
            } else {
                "product_disabled"
            },
        );
        e.headers_mut()
            .insert("retry-after", secs.to_string().parse().unwrap());
        return e;
    }
    let body: Value = if bytes.is_empty() {
        json!({})
    } else {
        match serde_json::from_slice(&bytes) {
            Ok(v) => v,
            Err(_) => return error(422, "invalid"),
        }
    };
    let expired = s
        .owned
        .iter()
        .filter(|(_, until)| **until <= now)
        .map(|(id, _)| id.clone())
        .collect::<Vec<_>>();
    for id in expired {
        s.owned.remove(&id);
        s.items
            .retain(|e| e["id"] != id || e["product"] != "flightday");
    }
    let owned = s
        .items
        .iter()
        .filter(|e| e["product"] == "flightday")
        .filter_map(|e| {
            Some((
                e["id"].as_str()?.to_owned(),
                contract::time(&e["receivedAt"]).unwrap_or(now) + Duration::hours(24),
            ))
        })
        .collect::<Vec<_>>();
    for (id, until) in owned {
        if until > now {
            s.owned.entry(id).or_insert(until);
        }
    }
    s.pairing
        .retain(|p| contract::time(&p["expiresAt"]).is_some_and(|t| t > now));
    let out = match (method.as_str(), path.as_str()) {
        ("GET", "/products/flightday/device/pull") => {
            let items: Vec<_> = s
                .items
                .iter()
                .filter(|e| {
                    e["product"] == "flightday"
                        && e["type"] == "flightday.action-request/v1"
                        && contract::time(&e["body"]["expiresAt"]).is_some_and(|t| t > now)
                        && s.leases
                            .get(e["id"].as_str().unwrap_or(""))
                            .is_none_or(|t| *t <= now)
                })
                .take(50)
                .cloned()
                .collect();
            for e in &items {
                s.leases.insert(
                    e["id"].as_str().unwrap().into(),
                    now + Duration::seconds(60),
                );
            }
            json!({"items":items})
        }
        ("POST", "/products/flightday/device/ack") => {
            if !contract::valid_schema("relay#ack", &body) {
                return error(422, "invalid");
            }
            let ids = body["ids"].as_array().unwrap();
            s.items
                .retain(|e| e["product"] != "flightday" || !ids.contains(&e["id"]));
            json!({"stored":true})
        }
        ("POST", "/products/flightday/device/results") => {
            if body["results"].as_array().is_some_and(|a| a.len() > 50) {
                return error(413, "too_large");
            }
            if !contract::valid_schema("relay#publishResults", &body)
                || body["results"].as_array().is_none_or(|a| {
                    a.iter()
                        .any(|r| r["seq"].as_u64().is_none_or(|n| n > 9007199254740991))
                })
            {
                return error(422, "invalid");
            }
            let (mut stored, mut duplicate, mut rejected) = (0, 0, vec![]);
            for r in body["results"].as_array().unwrap() {
                let id = r["requestId"].as_str().unwrap();
                let code = if !s.owned.contains_key(id) {
                    Some("not_found")
                } else if let Some(old) = s.results.get(id) {
                    if r["seq"] == old["seq"] {
                        if contract::hash(r) == contract::hash(old) {
                            duplicate += 1;
                            continue;
                        } else {
                            Some("id_conflict")
                        }
                    } else if r["seq"].as_u64() < old["seq"].as_u64() {
                        Some("seq_stale")
                    } else {
                        None
                    }
                } else {
                    None
                };
                if let Some(code) = code {
                    rejected.push(json!({"requestId":id,"seq":r["seq"],"code":code}));
                } else {
                    s.results.insert(id.into(), r.clone());
                    stored += 1;
                }
            }
            json!({"stored":stored,"duplicate":duplicate,"rejected":rejected})
        }
        ("PUT", "/products/flightday/device/state") => {
            if contract::validate("house-state", &body, now, &json!({})).is_err() {
                return error(422, "invalid");
            }
            s.state = Some(body.clone());
            json!({"stored":true,"expiresAt":body["expiresAt"]})
        }
        ("POST", "/products/flightday/device/revoke") => {
            if !contract::valid_schema("relay#revoke", &body) {
                return error(422, "invalid");
            }
            s.revoked = true;
            if let Some(family) = body["grantId"].as_str() {
                s.revoked_families.push(family.into());
            }
            json!({"stored":true})
        }
        ("GET", "/products/flightday/device/pending") => {
            s.pending_polls += 1;
            pairing::pending(s.pairing.iter().filter(|p|p["product"]=="flightday" && p["used"]!=true && contract::time(&p["expiresAt"]).is_some_and(|t|t>now)).map(|p|json!({"id":p["id"],"clientId":p["clientId"],"scopes":p["scopes"],"fingerprint":p["fingerprint"],"createdAt":p["createdAt"],"expiresAt":p["expiresAt"]})).collect::<Vec<_>>())
        }
        ("POST", "/products/flightday/device/approve") => {
            if !contract::valid_schema("relay#approve", &body) {
                return error(422, "invalid");
            }
            let candidates = s
                .pairing
                .iter()
                .enumerate()
                .filter(|(_, p)| {
                    p["product"] == "flightday"
                        && p["clientId"] == body["clientId"]
                        && (body["pendingId"].is_null() || p["id"] == body["pendingId"])
                })
                .map(|(i, _)| i)
                .collect::<Vec<_>>();
            if candidates.len() > 1 {
                return error(409, "ambiguous");
            }
            let Some(i) = candidates.first() else {
                return error(410, "expired");
            };
            let p = &mut s.pairing[*i];
            if contract::time(&p["expiresAt"]).is_none_or(|t| t <= now) {
                return error(410, "expired");
            }
            if p["used"] == true
                || ![
                    p["fingerprint"].as_str().unwrap_or("").to_owned(),
                    p["fingerprint"].as_str().unwrap_or("").replace('·', " "),
                    p["fingerprint"].as_str().unwrap_or("").replace('·', "-"),
                ]
                .contains(&body["fingerprint"].as_str().unwrap_or("").to_owned())
            {
                return error(409, "fingerprint_mismatch");
            }
            if p["scopes"].as_array().is_none_or(|a| {
                a.iter()
                    .any(|s| s.as_str().is_none_or(|s| !pairing::SCOPES.contains(&s)))
            }) {
                return error(403, "scope_denied");
            }
            p["used"] = json!(true);
            pairing::approved(&p["id"])
        }
        ("POST", "/products/flightday/device/deny") => {
            if !contract::valid_schema("relay#deny", &body) {
                return error(422, "invalid");
            }
            let Some(p) = s.pairing.iter_mut().find(|p| {
                p["product"] == "flightday" && p["id"] == body["pendingId"] && p["used"] != true
            }) else {
                return error(410, "expired");
            };
            p["used"] = json!(true);
            pairing::denied(&p["id"])
        }
        _ => return error(404, "not_found"),
    };
    Json(out).into_response()
}

impl Store {
    pub fn purge_request(&mut self, id: &str) {
        self.items
            .retain(|e| e["id"] != id || e["product"] != "flightday");
        self.owned.remove(id);
    }

    /// Synthetic subset of EFF Large Wordlist (CC BY 3.0 US); never a credential.
    pub fn authorize(&mut self, client: &str, scopes: Vec<String>) -> anyhow::Result<Value> {
        let now = Utc::now();
        anyhow::ensure!(
            self.pair_history
                .iter()
                .filter(|(c, t)| c == client && *t > now - Duration::hours(1))
                .count()
                < 3,
            "rate_limited"
        );
        self.pairing.retain(|p| {
            p["clientId"] != client && contract::time(&p["expiresAt"]).is_some_and(|t| t > now)
        });
        const WORDS: [&str; 8] = [
            "abacus",
            "abdomen",
            "abdominal",
            "abide",
            "abiding",
            "ability",
            "ablaze",
            "able",
        ];
        let fingerprint = (0..4)
            .map(|_| WORDS[(rand::random::<u8>() & 7) as usize])
            .collect::<Vec<_>>()
            .join("·");
        let mut bytes = rand::random::<[u8; 16]>();
        bytes[6] = (bytes[6] & 15) | 64;
        bytes[8] = (bytes[8] & 63) | 128;
        let hex = bytes.iter().map(|b| format!("{b:02x}")).collect::<String>();
        let id = format!(
            "{}-{}-{}-{}-{}",
            &hex[..8],
            &hex[8..12],
            &hex[12..16],
            &hex[16..20],
            &hex[20..]
        );
        let p = json!({"id":id,"product":"flightday","clientId":client,"scopes":scopes,"fingerprint":fingerprint,"createdAt":now.to_rfc3339_opts(chrono::SecondsFormat::Millis,true),"expiresAt":(now+Duration::minutes(10)).to_rfc3339_opts(chrono::SecondsFormat::Millis,true),"used":false});
        self.pair_history.push((client.into(), now));
        self.pairing.push(p.clone());
        Ok(p)
    }
}
