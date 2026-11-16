#!/usr/bin/env python3
"""Prepare external TestFlight; GET-only unless --execute and exact SUBMIT authorization.
Never prints request/response bodies, credentials, or review contact values.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

import asc
from testflight_artifact import audit_artifact, ArtifactError

ROOT = Path(__file__).resolve().parent.parent
APP = '6834667707'
PRIVACY = 'https://flightday.app/privacy/'
PLATFORMS = {'ios': ('IOS', 'SUBMIT iOS'), 'tvos': ('TV_OS', 'SUBMIT tvOS'), 'macos': ('MAC_OS', 'SUBMIT macOS')}
CONTACT = {'contactFirstName': 'FD_REVIEW_FIRST', 'contactLastName': 'FD_REVIEW_LAST', 'contactPhone': 'FD_REVIEW_PHONE'}


class Stop(RuntimeError):
    pass


class API:
    def __init__(self, execute=False):
        self.execute = execute

    def call(self, method, path, data=None):
        if method != 'GET' and not self.execute:
            raise Stop('Mutation refused in dry-run')
        # asc.call accepts absolute pagination links. Never send its JWT to another host.
        if path.startswith('http') and urllib.parse.urlparse(path).netloc != 'api.appstoreconnect.apple.com':
            raise Stop('Unexpected pagination host')
        status, body = asc.call(method, path, data)
        if not 200 <= status < 300:
            raise Stop(f'ASC {method} {path.split("?")[0]}: HTTP {status}; response withheld')
        return body

    def rows(self, path):
        result = []
        while path:
            body = self.call('GET', path)
            result.extend(body['data'])
            path = body.get('links', {}).get('next')
        return result


def privacy_status():
    try:
        request = urllib.request.Request(PRIVACY, headers={'User-Agent': 'FlightDay-TestFlight-Preflight/1.0'})
        with urllib.request.urlopen(request, timeout=20) as response:
            return response.status
    except urllib.error.HTTPError as error:
        return error.code
    except Exception:
        return 'unreachable'


def upsert(api, kind, rows, attributes, relationship=None):
    if len(rows) > 1:
        raise Stop('Ambiguous metadata resources')
    if rows:
        row = rows[0]
        delta = {k: v for k, v in attributes.items() if row.get('attributes', {}).get(k) != v}
        if delta:
            api.call('PATCH', f'/v1/{kind}/{row["id"]}', {'data': {'type': kind, 'id': row['id'], 'attributes': delta}})
    else:
        data = {'type': kind, 'attributes': attributes, 'relationships': relationship}
        api.call('POST', f'/v1/{kind}', {'data': data})


def related(kind, ident):
    return {'data': {'type': kind, 'id': ident}}


def audit_private_paths(artifact):
    """Independent Website artifact content/path guard; native signing audit remains separate."""
    guard = ROOT.parent / 'oss/privacy-guard/guard.mjs'
    reports = ROOT.parent / 'oss/reports'
    if os.getloadavg()[0] >= 20:
        raise Stop('Website artifact guard requires one-minute load below 20; submission refused')
    try:
        result = subprocess.run(['nice', '-n', '19', 'node', str(guard), '--artifact', str(Path(artifact).resolve()),
                                 '--report', str(reports / 'public-beta-artifact.md'),
                                 '--json', str(reports / 'public-beta-artifact.json')],
                                capture_output=True, text=True, timeout=120,
                                cwd=ROOT.parent,
                                env={k: v for k, v in os.environ.items() if not k.startswith('FD_REVIEW_')})
    except (OSError, subprocess.SubprocessError):
        raise Stop('Website artifact content/path guard unavailable; submission refused') from None
    if result.returncode:
        raise Stop(f'Website artifact content/path guard: exit={result.returncode}; submission refused; report contents withheld')
    print('Website artifact content/path guard: exit=0; complete inspection with no denied content or paths')


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', required=True, choices=PLATFORMS)
    parser.add_argument('--build', required=True, help='Exact CFBundleVersion, never latest')
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument('--dry-run', action='store_true', help='GET only (default)')
    modes.add_argument('--execute', action='store_true')
    parser.add_argument('--authorization', default='', help='Exact coordinator SUBMIT command; never infer approval')
    parser.add_argument('--public-link-limit', type=int, default=1000)
    parser.add_argument('--artifact', help='Actual clean public .xcarchive, .app or .ipa for this platform/build')
    args = parser.parse_args(argv)
    if not re.fullmatch(r'[0-9]+', args.build):
        raise Stop('Build must be a numeric CFBundleVersion')
    if not 1 <= args.public_link_limit <= 10000:
        raise Stop('Public link limit must be 1..10000')
    if args.build == '202611141723':
        raise Stop('Build 202611141723 is permanently internal-only; public submission refused')
    manifest_path = ROOT / 'scripts/testflight-builds.json'
    if manifest_path.exists():
        manifest = json.loads(manifest_path.read_text())
        entry = manifest['builds'].get(args.build, {})
        if entry.get('track') == 'house' or entry.get('internal_only') is True:
            raise Stop('House build is permanently internal-only; external submission refused')
    platform, authorization = PLATFORMS[args.platform]
    if args.execute and args.authorization != authorization:
        raise Stop('Real run requires exact coordinator authorization: ' + authorization)
    metadata = json.loads((ROOT / 'scripts/testflight-external.en-US.json').read_text())
    if metadata['localization']['privacyPolicyUrl'] != PRIVACY:
        raise Stop('Metadata must use the canonical privacy URL')
    api = API(args.execute)
    app = api.call('GET', f'/v1/apps/{APP}')['data']
    if app['attributes']['bundleId'] != 'com.collincraig.omarchywall':
        raise Stop('Unexpected app identity')
    review = api.call('GET', f'/v1/apps/{APP}/betaAppReviewDetail')['data']
    a = review['attributes']
    print('contact: ' + ('set' if all(a.get(k) for k in (*CONTACT, 'contactEmail')) else 'not set'))
    candidates = api.rows('/v1/builds?' + urllib.parse.urlencode({'filter[app]': APP, 'filter[version]': args.build, 'limit': 200}))
    matched = []
    for build in candidates:
        pv = api.call('GET', f'/v1/builds/{build["id"]}/preReleaseVersion')['data']
        if pv['attributes']['platform'] == platform:
            matched.append(build)
    if len(matched) != 1:
        raise Stop('Need exactly one uploaded build matching app, platform and number')
    build = matched[0]
    bid = build['id']
    problems = []
    try:
        if not args.artifact:
            raise ArtifactError('Public artifact path is required')
        evidence = audit_artifact(args.artifact, args.platform, args.build,
                                  team_id=asc.CONFIG.get('APPLE_DEVELOPMENT_TEAM', ''))
        audit_private_paths(args.artifact)
        print('Public artifact audit: PASS sha256=' + evidence['sha256'])
        for match in evidence.get('allowed_matches', []):
            print('ALLOWED IDENTITY: ' + json.dumps(match, ensure_ascii=True))
    except (ArtifactError, OSError, ValueError) as error:
        for match in getattr(error, 'allowed_matches', []):
            print('ALLOWED IDENTITY: ' + json.dumps(match, ensure_ascii=True))
        problems.append('public artifact privacy audit failed or artifact is missing; details withheld')
        print('Public artifact audit: BLOCKED')
    status = privacy_status()
    print(f'Privacy {PRIVACY}: HTTP {status}')
    if status != 200:
        problems.append('privacy URL must return 200')
    missing = [name for name in CONTACT.values() if not os.environ.get(name, '').strip()]
    print('Contact environment: ' + ('present (values masked)' if not missing else 'missing ' + ', '.join(missing)))
    if missing:
        problems.append('review contact environment is incomplete')
    ba = build['attributes']
    print(f'Build {args.platform} {args.build}: processing={ba.get("processingState")} usesNonExemptEncryption={ba.get("usesNonExemptEncryption")}')
    if ba.get('processingState') != 'VALID' or ba.get('usesNonExemptEncryption') is not False or ba.get('expired') is not False:
        problems.append('build must be VALID, unexpired, with usesNonExemptEncryption=false')
    if ba.get('buildAudienceType') == 'INTERNAL_ONLY':
        problems.append('build was uploaded for internal testing only')
    changelog = (ROOT / 'CHANGELOG.md').read_text()
    entry = re.search(r'^## \[' + re.escape(args.build) + r'\][^\n]*\n(.*?)(?=^## |\Z)', changelog, re.M | re.S)
    logged = bool(entry and re.search(r'^- \S', entry.group(1), re.M))
    print('CHANGELOG entry: ' + ('yes' if logged else 'no'))
    if not logged:
        problems.append('CHANGELOG needs an entry for this exact build')
    groups = [g for g in api.rows(f'/v1/apps/{APP}/betaGroups?limit=200') if g['attributes']['name'] == 'Public beta']
    if len(groups) > 1 or (groups and groups[0]['attributes'].get('isInternalGroup') is not False):
        raise Stop('Public beta group is ambiguous or internal')
    localizations = api.rows(f'/v1/apps/{APP}/betaAppLocalizations?limit=200')
    app_loc = [r for r in localizations if r['attributes']['locale'] == 'en-US']
    build_loc = [r for r in api.rows(f'/v1/builds/{bid}/betaBuildLocalizations?limit=200') if r['attributes']['locale'] == 'en-US']
    if len(app_loc) > 1 or len(build_loc) > 1:
        raise Stop('Ambiguous en-US localization')
    # Filtered collection avoids treating an unexpected relationship 404 as permission to POST.
    submissions = api.rows('/v1/betaAppReviewSubmissions?' + urllib.parse.urlencode({'filter[build]': bid, 'limit': 200}))
    if len(submissions) > 1:
        raise Stop('Ambiguous beta review submissions')
    if submissions and submissions[0]['attributes'].get('betaReviewState') not in ('WAITING_FOR_REVIEW', 'IN_REVIEW', 'APPROVED'):
        problems.append('existing review submission needs coordinator disposition')
    print('Plan: ensure external Public beta; upsert en-US app/build localization and review details (contact masked); add only selected build; enable capped public link; submit review if absent')
    print('Group metadata and review contact are app-wide; other platforms/build memberships are preserved')
    for problem in problems:
        print('BLOCKED: ' + problem)
    if not args.execute:
        print('DRY RUN: GET only; no ASC mutations; no public link printed')
        return 0
    if problems:
        raise Stop('Preflight failed; zero mutations performed')
    if groups:
        group = groups[0]
    else:
        group = api.call('POST', '/v1/betaGroups', {'data': {'type': 'betaGroups', 'attributes': {'name': 'Public beta', 'isInternalGroup': False, 'hasAccessToAllBuilds': False, 'publicLinkEnabled': False}, 'relationships': {'app': related('apps', APP)}}})['data']
    gid = group['id']
    upsert(api, 'betaAppLocalizations', app_loc, metadata['localization'], {'app': related('apps', APP)})
    contact = {k: os.environ[v].strip() for k, v in CONTACT.items()}
    contact['contactEmail'] = os.environ.get('FD_REVIEW_EMAIL', '').strip() or metadata['review']['contactEmail']
    upsert(api, 'betaAppReviewDetails', [review], dict(metadata['review'], **contact))
    upsert(api, 'betaBuildLocalizations', build_loc, {'locale': 'en-US', 'whatsNew': metadata['whatToTest'][args.platform]}, {'build': related('builds', bid)})
    members = api.rows(f'/v1/betaGroups/{gid}/builds?limit=200')
    if not any(b['id'] == bid for b in members):
        api.call('POST', f'/v1/betaGroups/{gid}/relationships/builds', {'data': [{'type': 'builds', 'id': bid}]})
    upsert(api, 'betaGroups', [group], {'publicLinkEnabled': True, 'publicLinkLimitEnabled': True, 'publicLinkLimit': args.public_link_limit})
    # Print enabled link even if a subsequent submission is rejected by ASC. Never retry POST blindly.
    enabled = api.call('GET', f'/v1/betaGroups/{gid}')['data']['attributes']
    if enabled.get('publicLinkEnabled') and enabled.get('publicLink'):
        print('Public link: ' + enabled['publicLink'])
    else:
        raise Stop('ASC did not confirm an enabled public link')
    if not submissions:
        api.call('POST', '/v1/betaAppReviewSubmissions', {'data': {'type': 'betaAppReviewSubmissions', 'relationships': {'build': related('builds', bid)}}})
        print('Beta review submission created; approval pending')
    else:
        print('Existing beta review submission preserved')
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except Stop as error:
        sys.exit(str(error))
    except Exception:
        sys.exit('External TestFlight stopped; diagnostic details withheld to protect credentials/contact data')
