//! Embedded, closed contract validation. Errors contain fixed codes only.
use chrono::{DateTime, Utc};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
pub fn hash(v: &Value) -> String {
    format!(
        "{:x}",
        Sha256::digest(serde_jcs::to_vec(v).expect("JSON value"))
    )
}
pub fn time(v: &Value) -> Option<DateTime<Utc>> {
    DateTime::parse_from_rfc3339(v.as_str()?)
        .ok()
        .map(|t| t.with_timezone(&Utc))
}
pub fn matches(pattern: &str, s: &str) -> bool {
    regex::Regex::new(pattern).is_ok_and(|r| r.is_match(s))
}
fn root(kind: &str) -> Value {
    let s = match kind {
        "action-request" => {
            include_str!("../../assets/agent-control/agent-control.v1.action-request.schema.json")
        }
        "action-result" => {
            include_str!("../../assets/agent-control/agent-control.v1.action-result.schema.json")
        }
        "house-state" => {
            include_str!("../../assets/agent-control/agent-control.v1.house-state.schema.json")
        }
        "envelope" => {
            include_str!("../../assets/agent-control/agent-control.v1.envelope.schema.json")
        }
        "relay" => include_str!("../../assets/agent-control/agent-control.v1.relay.schema.json"),
        "confirm-request" => {
            include_str!("../../assets/agent-control/agent-control.v1.confirm-request.schema.json")
        }
        "confirm-response" => {
            include_str!("../../assets/agent-control/agent-control.v1.confirm-response.schema.json")
        }
        "audit-entry" => {
            include_str!("../../assets/agent-control/agent-control.v1.audit-entry.schema.json")
        }
        _ => return Value::Bool(false),
    };
    serde_json::from_str(s).expect("embedded schema")
}
fn schema(s: &Value, v: &Value, r: &Value) -> bool {
    if let Some(b) = s.as_bool() {
        return b;
    }
    if let Some(reference) = s["$ref"].as_str() {
        let (file, pointer) = reference.split_once('#').unwrap_or((reference, ""));
        let other = if file.is_empty() {
            r.clone()
        } else {
            root(
                file.trim_start_matches("agent-control.v1.")
                    .trim_end_matches(".schema.json"),
            )
        };
        return schema(
            if pointer.is_empty() {
                &other
            } else {
                other.pointer(pointer).unwrap_or(&Value::Bool(false))
            },
            v,
            &other,
        );
    }
    for (key, one) in [("oneOf", true), ("anyOf", false)] {
        if let Some(a) = s[key].as_array() {
            let n = a.iter().filter(|x| schema(x, v, r)).count();
            if n == 0 || one && n != 1 {
                return false;
            }
        }
    }
    if let Some(c) = s.get("const")
        && c != v
    {
        return false;
    }
    if let Some(e) = s["enum"].as_array()
        && !e.contains(v)
    {
        return false;
    }
    let ty = |t: &str| match t {
        "object" => v.is_object(),
        "array" => v.is_array(),
        "string" => v.is_string(),
        "number" => v.is_number(),
        "integer" => v.as_f64().is_some_and(|n| n.fract() == 0.),
        "boolean" => v.is_boolean(),
        "null" => v.is_null(),
        _ => false,
    };
    if let Some(t) = s.get("type")
        && !t.as_str().map(&ty).unwrap_or_else(|| {
            t.as_array()
                .is_some_and(|a| a.iter().any(|x| x.as_str().is_some_and(&ty)))
        })
    {
        return false;
    }
    if let Some(o) = v.as_object() {
        if s["maxProperties"]
            .as_u64()
            .is_some_and(|n| o.len() > n as usize)
        {
            return false;
        }
        if s["required"]
            .as_array()
            .is_some_and(|a| a.iter().any(|k| !o.contains_key(k.as_str().unwrap())))
        {
            return false;
        }
        if let Some(deps) = s["dependentRequired"].as_object() {
            for (k, vs) in deps {
                if o.contains_key(k)
                    && vs
                        .as_array()
                        .unwrap()
                        .iter()
                        .any(|d| !o.contains_key(d.as_str().unwrap()))
                {
                    return false;
                }
            }
        }
        for (k, x) in o {
            let mut found = false;
            if let Some(p) = s["properties"].get(k) {
                found = true;
                if !schema(p, x, r) {
                    return false;
                }
            }
            if let Some(ps) = s["patternProperties"].as_object() {
                for (p, rule) in ps {
                    if matches(p, k) {
                        found = true;
                        if !schema(rule, x, r) {
                            return false;
                        }
                    }
                }
            }
            if !found && s["additionalProperties"] == false {
                return false;
            }
        }
    }
    if let Some(a) = v.as_array() {
        if s["minItems"].as_u64().is_some_and(|n| a.len() < n as usize)
            || s["maxItems"].as_u64().is_some_and(|n| a.len() > n as usize)
        {
            return false;
        }
        if s["uniqueItems"] == true && a.iter().enumerate().any(|(i, x)| a[..i].contains(x)) {
            return false;
        }
        if let Some(rule) = s.get("items")
            && a.iter().any(|x| !schema(rule, x, r))
        {
            return false;
        }
    }
    if let Some(t) = v.as_str() {
        if s["minLength"]
            .as_u64()
            .is_some_and(|n| t.chars().count() < n as usize)
            || s["maxLength"]
                .as_u64()
                .is_some_and(|n| t.chars().count() > n as usize)
        {
            return false;
        }
        if s["pattern"].as_str().is_some_and(|p| !matches(p, t)) {
            return false;
        }
        if s["format"] == "date-time" && time(v).is_none() {
            return false;
        }
        if s["format"] == "date" && chrono::NaiveDate::parse_from_str(t, "%Y-%m-%d").is_err() {
            return false;
        }
        if s["format"] == "uuid"
            && !matches(r"^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$", t)
        {
            return false;
        }
    }
    if let Some(n) = v.as_f64()
        && (s["minimum"].as_f64().is_some_and(|x| n < x)
            || s["maximum"].as_f64().is_some_and(|x| n > x))
    {
        return false;
    }
    true
}
pub fn valid_schema(kind: &str, v: &Value) -> bool {
    let (k, d) = kind.split_once('#').unwrap_or((kind, ""));
    let r = root(k);
    schema(if d.is_empty() { &r } else { &r["$defs"][d] }, v, &r)
}
pub fn secret(s: &str) -> bool {
    matches(
        r"(?i)(https?://|www\.|@[a-z0-9_]|\bsk-[a-z0-9_-]{16,}|\b(?:ghp_|github_pat_|AKIA|eyJ)[a-zA-Z0-9_.-]{12,}|-----BEGIN .*PRIVATE KEY|bearer\s+[a-z0-9_.-]{16,})",
        s,
    )
}
fn value_strings(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Array(a) => a.iter().map(value_strings).collect::<Vec<_>>().join("\n"),
        Value::Object(o) => o.values().map(value_strings).collect::<Vec<_>>().join("\n"),
        _ => String::new(),
    }
}
pub fn validate(kind: &str, v: &Value, now: DateTime<Utc>, c: &Value) -> Result<(), &'static str> {
    if kind == "device-request-auth" {
        return super::vectors::device(v, now, c);
    }
    if kind == "result-write-batch" {
        return super::vectors::batch(v, c);
    }
    if !valid_schema(kind, v) {
        return Err("invalid");
    }
    if kind == "relay#pending"
        && v["pending"]
            .as_array()
            .or_else(|| v.as_array())
            .is_some_and(|a| {
                a.iter().any(|p| {
                    time(&p["expiresAt"])
                        .zip(time(&p["createdAt"]))
                        .is_none_or(|(e, a)| e - a != chrono::Duration::minutes(10))
                })
            })
    {
        return Err("invalid");
    }
    if kind == "relay#approve"
        && let Some(canonical) = c["canonicalFingerprint"].as_str()
    {
        let incoming = v["fingerprint"].as_str().unwrap_or("");
        if ![
            canonical.to_owned(),
            canonical.replace('·', " "),
            canonical.replace('·', "-"),
        ]
        .contains(&incoming.to_owned())
        {
            return Err("fingerprint_mismatch");
        }
    }
    if kind == "relay#registryEntry" {
        if c["newAgent"] == true
            && (v["askFirst"] != true
                || time(&v["askFirstUntil"])
                    .zip(time(&v["pairedAt"]))
                    .is_none_or(|(e, a)| e - a != chrono::Duration::hours(48)))
        {
            return Err("invalid");
        }
        if let Some(old) = c.get("previousAgent")
            && (old["askFirst"] != v["askFirst"] || old["askFirstUntil"] != v["askFirstUntil"])
        {
            return Err("invalid");
        }
    }
    if kind == "relay#hubPairWindowResponse"
        && let Some(opened) = time(&c["openedAt"])
        && time(&v["expiresAt"]).is_none_or(|t| t - opened != chrono::Duration::minutes(10))
    {
        return Err("invalid");
    }
    let expiry = if kind == "relay#whoami" {
        time(&v["grantExpiresAt"])
    } else if kind == "envelope" {
        time(&v["agent"]["grantExpiresAt"])
    } else {
        None
    };
    if let (Some(expires), Some(consent)) = (expiry, time(&c["consentAt"]))
        && expires - consent != chrono::Duration::days(30)
    {
        return Err("invalid");
    }
    let num = |k: &str, default: f64| c[k].as_f64().unwrap_or(default);
    match kind {
        "action-request" => {
            if serde_json::to_vec(v).unwrap().len() > 2048 {
                return Err("invalid");
            }
            let issued = time(&v["issuedAt"]).ok_or("invalid")?;
            let expires = time(&v["expiresAt"]).ok_or("invalid")?;
            let received = time(&c["receivedAt"]).unwrap_or(now);
            if (issued - received).abs() > chrono::Duration::seconds(300) {
                return Err("invalid");
            }
            if expires <= now {
                return Err("expired");
            }
            if (expires - issued).num_seconds() < 30
                || expires - received > chrono::Duration::seconds(600)
                || (expires - received).num_seconds() < 30
            {
                return Err("invalid");
            }
            if v["synthetic"] == true && c["staging"] == false {
                return Err("invalid");
            }
            let a = v["action"].as_str().unwrap();
            let p = &v["params"];
            if (["thermostat.set_mode", "alarm.set_day", "goodnight.start"].contains(&a)
                || c["tier"] == "medium")
                && (expires - now).num_seconds() < 60
            {
                return Err("expired");
            }
            if v["reason"].as_str().is_some_and(secret) {
                return Err("invalid");
            }
            if a == "note.post"
                && (secret(p["text"].as_str().unwrap())
                    || time(&p["until"])
                        .is_none_or(|t| t <= now || (t - now).num_seconds() > 172800))
            {
                return Err("invalid");
            }
            if a == "thermostat.set_mode" && c["mode"] == "off" && p["mode"] != "off" {
                return Err("off_sacred");
            }
            if a == "comfort.nudge" {
                let unit = p["unit"].as_str().unwrap();
                let d = p["delta"].as_f64().unwrap();
                let cel = unit == "C";
                if ["unit", "helperUnit"]
                    .iter()
                    .any(|k| c[*k].as_str().is_some_and(|u| u != unit))
                {
                    return Err("invalid");
                }
                if !(if cel {
                    vec![-1., -0.5, 0.5, 1.]
                } else {
                    vec![-2., -1., 1., 2.]
                })
                .contains(&d)
                {
                    return Err("invalid");
                }
                if num("dayChange", 0.) + d.abs() > if cel { 1. } else { 2. }
                    || num("weekChange", 0.) + d.abs() > if cel { 1.5 } else { 3. }
                {
                    return Err("quota_exceeded");
                }
                if let Some(current) = c["current"].as_f64() {
                    let n = current + d;
                    let step = num("step", if cel { 0.5 } else { 1. });
                    let offset = (n - num("helperMin", 0.)) / step;
                    if n < if cel { 19. } else { 66. }
                        || n > if cel { 25.5 } else { 78. }
                        || n < num("helperMin", f64::NEG_INFINITY)
                        || n > num("helperMax", f64::INFINITY)
                        || step <= 0.
                        || (offset - offset.round()).abs() > 1e-9
                    {
                        return Err("invalid");
                    }
                }
            }
        }
        "envelope" => {
            if time(&v["receivedAt"]).is_none_or(|t| t > now + chrono::Duration::seconds(300)) {
                return Err("invalid");
            }
            if v["id"] != v["body"]["id"] || v["sha256"] != hash(&v["body"]) {
                return Err("invalid");
            }
            let mut ctx = c.clone();
            ctx["receivedAt"] = v["receivedAt"].clone();
            validate("action-request", &v["body"], now, &ctx)?;
        }
        "house-state" => {
            if serde_json::to_vec(v).unwrap().len() > 16384
                || time(&v["expiresAt"]).unwrap() - time(&v["asOf"]).unwrap()
                    != chrono::Duration::seconds(900)
                || time(&v["expiresAt"]).unwrap() <= now
            {
                return Err("invalid");
            }
            if matches(
                r"(?i)(camera|alarm_control_panel|person\.|calendar|(?:\b\d{1,3}\.){3}\d{1,3}\b|https?://|\b(?:light|switch|climate|sensor|vacuum)\.[a-z0-9_]+)",
                &value_strings(v),
            ) {
                return Err("invalid");
            }
        }
        "action-result"
            if (serde_json::to_vec(v).unwrap().len() > 4096
                || (!v["confirm"].is_null()
                    && v["confirm"]["expiresAt"] != c["requestExpiresAt"])) =>
        {
            return Err("invalid");
        }
        "confirm-response" if !v["result"].is_null() => {
            validate("action-result", &v["result"], now, c)?
        }
        _ => {}
    }
    if let Some(inputs) = c["untrustedErrorInputs"].as_array()
        && inputs
            .iter()
            .filter_map(Value::as_str)
            .filter(|s| !s.is_empty())
            .any(|s| {
                ["message", "path"]
                    .iter()
                    .any(|k| v["error"][k].as_str().is_some_and(|x| x.contains(s)))
            })
    {
        return Err("invalid");
    }
    Ok(())
}
pub fn result(id: &Value, code: &str, tier: &str, now: DateTime<Utc>) -> Value {
    json!({"schema":"flightday.action-result/v1","requestId":id,"seq":1,"status":if code=="ok"{"done"}else if code=="expired"{"expired"}else{"rejected"},"code":code,"tier":tier,"message":match code{"off_sacred"=>"The thermostat is Off. Only a person can turn it on in the Flight Day app.","ok"=>"Requested action completed.",_=>"Nothing changed. The request did not pass house rules."},"decidedAt":now.to_rfc3339(),"confirm":null,"changes":[],"undo":{"available":false,"until":null},"confirmedBy":null,"budget":{"hourLeft":0,"dayLeft":0}})
}
