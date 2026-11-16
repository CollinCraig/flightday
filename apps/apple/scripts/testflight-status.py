#!/usr/bin/env python3
"""TestFlight status for Flight Day: every build with its platform, processing state and internal-testing state.
   scripts/testflight-status.py            (uses scripts/asc.py and the App Store Connect API key)"""
import os, sys, json, argparse, urllib.parse
from pathlib import Path
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import asc

BUNDLE = "com.collincraig.omarchywall"

def app_id():
    if asc.CONFIG.get("ASC_APP_ID"):
        return asc.CONFIG["ASC_APP_ID"]
    st, js = asc.call("GET", f"/v1/apps?filter[bundleId]={BUNDLE}&fields[apps]=name")
    return js["data"][0]["id"] if st == 200 and js.get("data") else None

def builds(app, number=None):
    selected = '&' + urllib.parse.urlencode({'filter[version]': number}) if number else ''
    st, js = asc.call("GET", f"/v1/builds?filter[app]={app}{selected}&include=preReleaseVersion,buildBetaDetail&limit=100&sort=-uploadedDate"
                             "&fields[builds]=version,processingState,usesNonExemptEncryption,expired,preReleaseVersion,buildBetaDetail"
                             "&fields[preReleaseVersions]=platform,version&fields[buildBetaDetails]=internalBuildState,externalBuildState")
    inc = {(i["type"], i["id"]): i["attributes"] for i in js.get("included", [])}
    out = []
    for b in js.get("data", []):
        r = b.get("relationships", {})
        pv = inc.get(("preReleaseVersions", (r.get("preReleaseVersion", {}).get("data") or {}).get("id")), {})
        bd = inc.get(("buildBetaDetails", (r.get("buildBetaDetail", {}).get("data") or {}).get("id")), {})
        out.append({"id": b["id"], "platform": pv.get("platform"), "version": pv.get("version"), "build": b["attributes"]["version"],
                    "processing": b["attributes"]["processingState"], "encryption": b["attributes"].get("usesNonExemptEncryption"),
                    "internal": bd.get("internalBuildState")})
    return out

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build', help='Exact build number to query, including newly ingested builds')
    args = parser.parse_args()
    manifest = Path(__file__).with_name('testflight-builds.json')
    tracks = json.loads(manifest.read_text()).get('builds', {}) if manifest.exists() else {}
    app = app_id()
    if not app:
        sys.exit("no app record for " + BUNDLE)
    rows = builds(app, args.build)
    for r in rows:
        track = tracks.get(r['build'], {}).get('track', 'unrecorded')
        print(f"{r['platform'] or '?':8} {r['version'] or '?':5} build {r['build']:14} track={track} processing={r['processing']:10} internal={r['internal']} encryption={r['encryption']}")
    print(f"{len(rows)} build(s) on app {app}")
