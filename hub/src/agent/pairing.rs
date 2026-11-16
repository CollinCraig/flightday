//! Exact relay #694 approval bodies. Fingerprints are opaque, non-secret display strings.
use serde_json::{Value, json};
pub const SCOPES: [&str; 3] = [
    "flightday:actions:request",
    "flightday:results:read",
    "flightday:state:read",
];
pub fn pending(items: Vec<Value>) -> Value {
    json!({"pending":items})
}
pub fn approved(id: &Value) -> Value {
    json!({"approved":true,"pendingId":id})
}
pub fn denied(id: &Value) -> Value {
    json!({"denied":true,"pendingId":id})
}
pub fn items(body: &Value) -> anyhow::Result<Vec<Value>> {
    anyhow::ensure!(
        super::contract::valid_schema("relay#pending", body),
        "relay_invalid"
    );
    anyhow::ensure!(
        body.as_object().is_some_and(|o| o.len() == 1),
        "relay_invalid"
    );
    let rows = body["pending"]
        .as_array()
        .ok_or_else(|| anyhow::anyhow!("relay_invalid"))?;
    anyhow::ensure!(rows.len() <= 50, "relay_invalid");
    for row in rows {
        anyhow::ensure!(
            row.as_object().is_some_and(|o| o.len() == 6)
                && ["id", "clientId", "fingerprint", "createdAt", "expiresAt"]
                    .iter()
                    .all(|k| row[k].is_string())
                && row["scopes"]
                    .as_array()
                    .is_some_and(|a| a.iter().all(Value::is_string)),
            "relay_invalid"
        );
    }
    Ok(rows.clone())
}
pub fn receipt(body: &Value, approve: bool, id: &Value) -> anyhow::Result<()> {
    anyhow::ensure!(
        super::contract::valid_schema(
            if approve {
                "relay#approved"
            } else {
                "relay#denied"
            },
            body
        ),
        "relay_invalid"
    );
    anyhow::ensure!(
        body.as_object().is_some_and(|o| o.len() == 2)
            && body[if approve { "approved" } else { "denied" }] == true
            && body["pendingId"] == *id,
        "relay_invalid"
    );
    Ok(())
}

pub fn event_id() -> String {
    let mut bytes = rand::random::<[u8; 16]>();
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    let hex = bytes.iter().map(|b| format!("{b:02x}")).collect::<String>();
    format!(
        "{}-{}-{}-{}-{}",
        &hex[..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..]
    )
}
