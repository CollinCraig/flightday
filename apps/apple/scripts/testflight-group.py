#!/usr/bin/env python3
"""Create (or reuse) the internal TestFlight group for Flight Day and add the team's account holder to it.
Internal testers are App Store Connect users, so builds reach them without Beta App Review.
   scripts/testflight-group.py        Email addresses are read from App Store Connect and never printed."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import asc

BUNDLE, GROUP = "com.collincraig.omarchywall", "Internal"

st, js = asc.call("GET", f"/v1/apps?filter[bundleId]={BUNDLE}&fields[apps]=name")
app = asc.CONFIG.get("ASC_APP_ID") or js["data"][0]["id"]

st, js = asc.call("GET", f"/v1/apps/{app}/betaGroups?fields[betaGroups]=name,isInternalGroup,hasAccessToAllBuilds")
group = next((g for g in js.get("data", []) if g["attributes"].get("isInternalGroup")), None)
if group:
    print("group exists:", group["attributes"]["name"])
else:
    st, js = asc.call("POST", "/v1/betaGroups", {"data": {"type": "betaGroups",
        "attributes": {"name": GROUP, "isInternalGroup": True, "hasAccessToAllBuilds": True},
        "relationships": {"app": {"data": {"type": "apps", "id": app}}}}})
    if st >= 300:
        sys.exit(f"could not create group: {st} {js.get('errors', [{}])[0].get('detail')}")
    group = js["data"]
    print("group created:", group["attributes"]["name"], "· all builds:", group["attributes"].get("hasAccessToAllBuilds"))
gid = group["id"]

st, js = asc.call("GET", "/v1/users?fields[users]=username,firstName,lastName,roles&limit=50")
holders = [u for u in js.get("data", []) if "ACCOUNT_HOLDER" in (u["attributes"].get("roles") or [])]
if not holders:
    sys.exit("no account holder found among App Store Connect users")
u = holders[0]["attributes"]

st, js = asc.call("GET", f"/v1/betaGroups/{gid}/betaTesters?fields[betaTesters]=email,inviteType,state&limit=50")
already = any((t["attributes"].get("email") or "").lower() == u["username"].lower() for t in js.get("data", []))
if already:
    print(f"tester already in group: {u['firstName']} {u['lastName']} (account holder)")
else:
    st, js = asc.call("POST", "/v1/betaTesters", {"data": {"type": "betaTesters",
        "attributes": {"email": u["username"], "firstName": u["firstName"], "lastName": u["lastName"]},
        "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": gid}]}}}})
    if st >= 300:
        sys.exit(f"could not add tester: {st} {js.get('errors', [{}])[0].get('detail')}")
    print(f"tester added: {u['firstName']} {u['lastName']} (account holder) · state {js['data']['attributes'].get('state')}")

st, js = asc.call("GET", f"/v1/betaGroups/{gid}/betaTesters?fields[betaTesters]=state,inviteType&limit=50")
print("testers in group:", len(js.get("data", [])), [t["attributes"].get("state") for t in js.get("data", [])])
