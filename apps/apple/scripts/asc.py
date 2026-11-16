#!/usr/bin/env python3
"""App Store Connect API client. Signing values come from environment/local configuration.
The private key is passed to openssl by path and is never printed.
Usage: asc.py GET /v1/... | asc.py POST /v1/... '<json>'
"""
import base64, json, os, subprocess, sys, time, urllib.request, urllib.error

from local_config import load
CONFIG = load()

def credential(name):
    value = CONFIG.get(name)
    if not value:
        raise RuntimeError("Configure " + name + " in the environment or scripts/release.local.json")
    return value


def b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def der_to_raw(der):
    # ECDSA-Sig-Value ::= SEQUENCE { r INTEGER, s INTEGER }
    assert der[0] == 0x30
    i = 2 if der[1] < 0x80 else 2 + (der[1] & 0x7F)
    out = b""
    for _ in range(2):
        assert der[i] == 0x02
        n = der[i + 1]
        v = der[i + 2 : i + 2 + n].lstrip(b"\x00")
        out += v.rjust(32, b"\x00")
        i += 2 + n
    return out


def token():
    KEY_ID = credential("ASC_KEY_ID")
    ISSUER = credential("ASC_ISSUER")
    KEY = CONFIG.get("ASC_KEY_PATH") or os.path.expanduser(f"~/.appstoreconnect/private_keys/AuthKey_{KEY_ID}.p8")
    now = int(time.time())
    h = b64(json.dumps({"alg": "ES256", "kid": KEY_ID, "typ": "JWT"}).encode())
    p = b64(json.dumps({"iss": ISSUER, "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"}).encode())
    msg = f"{h}.{p}".encode()
    der = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", KEY], input=msg, capture_output=True, check=True).stdout
    return f"{h}.{p}.{b64(der_to_raw(der))}"


def call(method, path, body=None):
    url = path if path.startswith("http") else "https://api.appstoreconnect.apple.com" + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", "Bearer " + token())
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, {"raw": raw.decode(errors="replace")[:500]}


if __name__ == "__main__":
    m, path = sys.argv[1], sys.argv[2]
    body = json.loads(sys.argv[3]) if len(sys.argv) > 3 else None
    st, js = call(m, path, body)
    print(json.dumps({"status": st, "body": js}, indent=1)[:20000])
