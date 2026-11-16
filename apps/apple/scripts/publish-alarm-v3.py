#!/usr/bin/env python3
"""Exclusive copies of accepted Apple v3 film stills; no image processing or v2 writes."""
from pathlib import Path
import argparse, hashlib, json, re, struct

parser = argparse.ArgumentParser()
parser.add_argument('--receipt', type=Path, required=True)
parser.add_argument('--watch-receipt', type=Path, help='Successful Watch-only retry, preserving passed phone/tablet captures')
parser.add_argument('--tv-only', action='store_true', help='Validate and copy only the TV v3 still; preserve existing phone/Watch assets')
parser.add_argument('--assets', type=Path, required=True, help='flightday-site/public/assets')
args = parser.parse_args()
root = args.receipt.resolve()
def verified_source(folder):
    before = json.loads((folder / 'source-files.json').read_text())
    after_path = folder / 'source-after/source-files.json'
    if not after_path.exists():
        # A later gate can stop a serial batch. Verify the exact shared-tree manifest
        # taken before any fix; never assert that a failed destination completed.
        after_path = folder / 'shared-before-crown-fix/source-files.json'
    after = json.loads(after_path.read_text())
    a = {row['path']: row for row in before}; b = {row['path']: row for row in after}
    changed = sorted(key for key in a.keys() | b.keys() if a.get(key) != b.get(key))
    generated = 'FlightDayCore/Tests/Fixtures/ha-v3/'
    authored = 'FlightDayCore/Tests/FlightDayCoreTests/Fixtures/ha-v3/'
    expected = {'demo-controls-baseline.json', 'demo-fixture-handoff.json', 'entity-info-examples.json', 'entity-info-h6e.json', 'model.json'}
    if changed:
        if set(changed) != {generated + name for name in expected}:
            raise SystemExit('Unexpected source mutation: ' + repr(changed))
        for name in expected:
            if b[generated + name]['sha256'] != a[authored + name]['sha256']:
                raise SystemExit('Generated test fixture differs from its authored source')
        if 'Prepared canonical demo and recorded v3 fixture folders' not in (folder / 'xcodegen.log').read_text():
            raise SystemExit('Missing XcodeGen fixture-generation provenance')
    retained = [row for row in before if row['path'] not in changed]
    return {'before_sha256': hashlib.sha256((folder / 'source-files.json').read_bytes()).hexdigest(),
        'after_sha256': hashlib.sha256(after_path.read_bytes()).hexdigest(), 'after_manifest': str(after_path),
        'generated_test_fixture_delta': changed, 'unchanged_files': len(retained),
        'unchanged_manifest_sha256': hashlib.sha256(json.dumps(retained, sort_keys=True).encode()).hexdigest()}

roots = {'tv': root} if args.tv_only else {'ios': root, 'ipad': root, 'watch': args.watch_receipt.resolve() if args.watch_receipt else root}
checks = {str(folder): verified_source(folder) for folder in set(roots.values())}
inputs = [('tv', 'appletv-alarm-v3-full.png')] if args.tv_only else [('ios', 'iphone-alarm-v3-full.png'), ('ipad', 'ipad-alarm-v3-full.png'), ('watch', 'watch-alarm-v3-full.png')]
if not args.tv_only and (root / 'watch42').is_dir(): inputs.append(('watch42', 'watch42-alarm-v3-full.png'))
validated = {}
for platform, filename in inputs:
    folder = roots[platform] if platform in roots else roots['watch']
    receipt = json.loads((folder / 'receipt.json').read_text())
    review = json.loads((folder / 'privacy-review.json').read_text())
    if review.get('result') != 'PASS' or not review.get('reviewer'):
        raise SystemExit('Inspect every original, then record hash-bound privacy PASS')
    source = folder / platform / filename
    data = source.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if review.get('sha256', {}).get(platform + '/' + filename) != digest:
        raise SystemExit('Privacy review does not match captured bytes: ' + platform)
    if not (folder / platform / 'test-ended-at.txt').is_file():
        raise SystemExit('XCTest destination did not finish successfully: ' + platform)
    capture = json.loads((folder / platform / 'capture.json').read_text())
    if capture.get('demo') is not True or capture.get('state') != 'alarm' or capture.get('ambient') != 'still':
        raise SystemExit('Expected Demo alarm with still Ambient')
    if capture.get('capture_route') != 'XCUIScreen.main.screenshot' or capture.get('label') != 'Real app · sample data':
        raise SystemExit('Expected original XCTest screenshot and sample-data label')
    if platform in ('ios', 'ipad', 'tv'):
        frames = capture.get('alarm_layout_frames', {})
        if not all(k in frames for k in ['rocket_pad', 'safe_area_minus_margins', 'countdown', 'snooze', 'scrub', 'up', 'advance', 'now']):
            raise SystemExit('Phone/tablet/TV layout assertion evidence missing')
    else:
        frames = capture.get('watch_alarm_layout_frames', {})
        if frames.get('demo_short_form') != 'Demo' or frames.get('crown_scroll_passed') is not True or frames.get('assertions_passed') is not True:
            raise SystemExit('Watch chip/Crown/layout evidence missing')
    if data[:8] != b'\x89PNG\r\n\x1a\n' or data[12:16] != b'IHDR':
        raise SystemExit('Invalid PNG')
    width, height = struct.unpack('>II', data[16:24])
    if platform == 'ios' and (width, height) != (1206, 2622):
        raise SystemExit('Expected full native iPhone 18 Pro image')
    if platform == 'tv' and (width, height) != (1920, 1080):
        raise SystemExit('Expected full native Apple TV 1080p image')
    if platform == 'watch' and (width, height) != (416, 496):
        raise SystemExit('Expected full native Watch 46mm image')
    clock = re.fullmatch(r'T-(\d{2}):(\d{2})', capture.get('countdown_label', ''))
    if not clock or int(clock[1]) * 60 + int(clock[2]) <= 5:
        raise SystemExit('Expected countdown safely before liftoff')
    arguments = capture.get('launch_arguments', [])
    if '-FDCaptureAmbient' not in arguments or arguments[arguments.index('-FDCaptureAmbient') + 1] != 'still':
        raise SystemExit('Missing still-Ambient launch flag')
    validated[platform] = {'source': str(source), 'sha256': digest, 'bytes': len(data), 'width': width, 'height': height,
        'codec': 'png', 'duration': None, 'captured_at': capture['captured_at'], 'scheme': capture['scheme'],
        'app_version': receipt['app_version'], 'app_build': receipt['app_build'],
        'source_snapshot_sha256': receipt['source_snapshot_sha256'], 'source_verification': checks[str(folder)],
        'platform': next(p for p in receipt['platforms'] if p['platform'] == platform),
        'capture': capture, 'privacy_review': review, 'label': 'Real app · sample data',
        'intended_use': 'launch film only', 'crop': 'none', 'trim': 'none', 'resize': 'none'}
# Validate every output and privacy record before creating either asset. No site manifest is changed.
outputs = [('tv', 'appletv-alarm-v3-full.png')] if args.tv_only else [('ios', 'iphone-alarm-v3-full.png'), ('watch', 'watch-alarm-v3-full.png')]
publish_receipt = root / 'alarm-v3-publish.json'
if publish_receipt.exists() or any((args.assets / 'shots' / name).exists() for _, name in outputs):
    raise SystemExit('Refusing to overwrite an earlier v3 output/receipt')
records = []
for platform, filename in outputs:
    destination = args.assets.resolve() / 'shots' / filename
    record = validated[platform] | {'path': str(destination)}
    with destination.open('xb') as output:
        output.write(Path(record['source']).read_bytes())
    records.append(record)
publish_receipt.write_text(json.dumps(records, indent=2, ensure_ascii=False) + '\n')
print(json.dumps([{k: r[k] for k in ['path', 'sha256', 'bytes', 'width', 'height', 'label']} for r in records], ensure_ascii=False))
