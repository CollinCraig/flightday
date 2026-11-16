//! Portable contract vectors; transport tests exercise the actual double separately.
use super::{contract, relay};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use chrono::{DateTime, Utc};
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use serde_json::{Value, json};
pub fn device(v: &Value, now: DateTime<Utc>, c: &Value) -> Result<(), &'static str> {
    let now = c["now"]
        .as_i64()
        .and_then(DateTime::from_timestamp_millis)
        .unwrap_or(now);
    let r = &v["request"];
    let h = &r["headers"];
    let get = |k: &str| h[k].as_str().unwrap_or("");
    if h.as_object()
        .is_none_or(|h| h.keys().filter(|k| k.starts_with("x-device-")).count() != 3)
        || get("content-type") != "application/json"
        || r["redirect"] != "error"
        || !contract::matches(r"^[A-Z]+$", r["method"].as_str().unwrap_or(""))
        || !contract::matches(
            r"^/products/[a-z][a-z0-9-]*/device/",
            r["path"].as_str().unwrap_or(""),
        )
        || !contract::matches(r"^\d{10}$", get("x-device-timestamp"))
        || get("x-device-timestamp")
            .parse::<i64>()
            .map_or(true, |t| now.timestamp().abs_diff(t) > 300)
        || !contract::matches(r"^[A-Za-z0-9_-]{22,100}$", get("x-device-nonce"))
        || !contract::matches(r"^[A-Za-z0-9_-]{86}$", get("x-device-signature"))
    {
        return Err("invalid_device_signature");
    }
    if c["deviceConfigured"] == false {
        return Err("device_not_configured");
    }
    let raw: [u8; 32] = URL_SAFE_NO_PAD
        .decode(v["publicKeyRawBase64url"].as_str().unwrap_or(""))
        .map_err(|_| "invalid")?
        .try_into()
        .map_err(|_| "invalid")?;
    let key = VerifyingKey::from_bytes(&raw).map_err(|_| "invalid")?;
    let sig = Signature::from_slice(
        &URL_SAFE_NO_PAD
            .decode(get("x-device-signature"))
            .map_err(|_| "invalid")?,
    )
    .map_err(|_| "invalid")?;
    let body = if r["method"] == "GET" {
        ""
    } else {
        r["bodyUtf8"].as_str().unwrap_or("")
    };
    let canonical = relay::canonical(
        r["method"].as_str().unwrap(),
        r["path"].as_str().unwrap(),
        get("x-device-timestamp"),
        get("x-device-nonce"),
        body.as_bytes(),
    );
    key.verify(canonical.as_bytes(), &sig)
        .map_err(|_| "invalid_device_signature")?;
    if c["seenNonces"]
        .as_array()
        .is_some_and(|a| a.contains(&h["x-device-nonce"]))
    {
        return Err("replayed_nonce");
    }
    Ok(())
}
pub fn batch(input: &Value, c: &Value) -> Result<(), &'static str> {
    let parsed = if let Some(s) = input.as_str() {
        serde_json::from_str(s).ok()
    } else {
        Some(input.clone())
    };
    let status = if c["authenticated"] == false {
        401
    } else if c["productEnabled"] == false {
        503
    } else if input
        .as_str()
        .map_or_else(|| serde_json::to_vec(input).unwrap().len(), str::len)
        > c["maxBytes"].as_u64().unwrap_or(205824) as usize
        || parsed.as_ref().is_some_and(|v| {
            v["results"].as_array().is_some_and(|a| {
                a.len() > 50
                    || a.iter()
                        .any(|r| serde_json::to_vec(r).unwrap().len() > 4096)
            })
        })
    {
        413
    } else if parsed
        .as_ref()
        .is_none_or(|v| !contract::valid_schema("relay#publishResults", v))
    {
        422
    } else {
        200
    };
    if c["expectedStatus"].as_u64() != Some(status) {
        return Err("invalid");
    }
    if status != 200 {
        return Err("batch_failure");
    }
    let v = parsed.unwrap();
    let mut latest = c["latest"].as_object().cloned().unwrap_or_default();
    let (mut stored, mut duplicate, mut rejected) = (0, 0, vec![]);
    for r in v["results"].as_array().unwrap() {
        let id = r["requestId"].as_str().unwrap();
        let code = if c["requests"][id] != "owned" {
            Some("not_found")
        } else if let Some(old) = latest.get(id) {
            if r["seq"].as_u64() < old["seq"].as_u64() {
                Some("seq_stale")
            } else if r["seq"] == old["seq"] {
                if contract::hash(r) == contract::hash(old) {
                    duplicate += 1;
                    continue;
                } else {
                    Some("id_conflict")
                }
            } else {
                None
            }
        } else {
            None
        };
        if let Some(code) = code {
            rejected.push(json!({"requestId":id,"seq":r["seq"],"code":code}));
        } else {
            latest.insert(id.into(), r.clone());
            stored += 1;
        }
    }
    if json!({"stored":stored,"duplicate":duplicate,"rejected":rejected}) != c["expectedBody"]
        || c.get("expectedLatest")
            .is_some_and(|v| v != &Value::Object(latest))
    {
        return Err("invalid");
    }
    Ok(())
}
