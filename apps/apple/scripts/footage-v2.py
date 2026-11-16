#!/usr/bin/env python3
"""No simulator/build side effects. Publish stills only AFTER image-by-image privacy approval."""
import argparse, hashlib, json, os, pathlib, shlex, shutil, struct, subprocess, sys

def digest(p):
    h = hashlib.sha256()
    with p.open('rb') as f:
        for b in iter(lambda: f.read(1024 * 1024), b''): h.update(b)
    return h.hexdigest()

def save(p, value):
    p.write_text(json.dumps(value, indent=2, ensure_ascii=False) + '\n')

def snapshot(root, receipt):
    # Hash relative names and exact file contents; preserve explicit symlink targets.
    rows = []
    excluded = {'build', '.build', 'DerivedData', 'screenshots', '.git', 'FlightDay.xcodeproj'}
    for base, dirs, files in os.walk(root, followlinks=True):
        dirs[:] = sorted(d for d in dirs if d not in excluded)
        for name in sorted(files):
            p = pathlib.Path(base) / name
            rel = str(p.relative_to(root))
            rows.append({'path': rel, 'sha256': digest(p)} if not p.is_symlink() else {'path': rel, 'symlink': os.readlink(p), 'sha256': digest(p)})
    save(receipt / 'source-files.json', rows)
    return digest(receipt / 'source-files.json')

STILLS = [('ios', 'iphone-alarm-v2-full.png'), ('ipad', 'ipad-alarm-v2-full.png'), ('tv', 'appletv-alarm-v2-full.png'), ('watch', 'watch-alarm-v2-full.png')]

def still_inputs(root):
    return [root / platform / name for platform, name in STILLS]

def approve(root, inputs):
    approval = json.loads((root / 'privacy-review.json').read_text())
    actual = {str(p.relative_to(root)): digest(p) for p in inputs}
    if approval.get('result') != 'PASS' or approval.get('sha256') != actual or not approval.get('reviewer'):
        raise SystemExit('Privacy review must approve every exact input hash; STOP on private data')
    r = json.loads((root / 'receipt.json').read_text())
    if not r.get('source_snapshot_sha256') or not all(p.get('actual_os') for p in r['platforms']):
        raise SystemExit('Populate source snapshot and actual runtimes first')
    return r

def publish_stills(args):
    root, assets = args.receipt.resolve(), args.assets.resolve()
    inputs = still_inputs(root)
    r = approve(root, inputs)
    outputs = [assets / 'shots' / p.name for p in inputs]
    if any(p.exists() for p in outputs): raise SystemExit('Refusing to overwrite v2 still')
    records, captures, commands = [], {}, []
    # Preflight every input before writing any site asset.
    for (platform, _), source in zip(STILLS, inputs):
        cap = json.loads((root / platform / 'capture.json').read_text())
        if cap.get('demo') is not True or cap.get('state') != 'alarm' or cap.get('ambient') != 'still':
            raise SystemExit('Expected validated Demo alarm still with still Ambient')
        captures[platform] = cap
        header = source.read_bytes()[:24]
        if header[:8] != b'\x89PNG\r\n\x1a\n' or header[12:16] != b'IHDR':
            raise SystemExit('Invalid PNG header')
        width, height = struct.unpack('>II', header[16:24])
        records.append({'sha256': digest(source), 'bytes': source.stat().st_size,
                        'width': width, 'height': height, 'duration': None, 'codec': 'png'})
    for source, dest, record in zip(inputs, outputs, records):
        dest.parent.mkdir(parents=True, exist_ok=True)
        with dest.open('xb') as out, source.open('rb') as inp: shutil.copyfileobj(inp, out)
        record['path'] = str(dest)
        commands.append(shlex.join(['cp', '-n', str(source), str(dest)]))
    r.update(status='stills-published-awaiting-final-visual-review', outputs=records, capture=captures,
             frame_count=4, fps=None, commands=commands, trim='none', crop='none; native full-screen PNG',
             label='Real app · sample data')
    save(root / 'receipt.json', r)
    (root / 'publish-commands.txt').write_text('\n'.join(commands) + '\n')
    print(json.dumps(records, indent=2))


p = argparse.ArgumentParser(description=__doc__)
p.add_argument('action', choices=['snapshot', 'publish-stills', 'privacy-manifest'])
p.add_argument('--receipt', type=pathlib.Path, required=True)
p.add_argument('--source', type=pathlib.Path)
p.add_argument('--assets', type=pathlib.Path)
a = p.parse_args()
if a.action == 'snapshot':
    if not a.source: p.error('--source required')
    a.receipt.mkdir(parents=True, exist_ok=True)
    print(snapshot(a.source.resolve(), a.receipt.resolve()))
elif a.action == 'privacy-manifest':
    paths = still_inputs(a.receipt)
    # This is only a checklist. A human/agent must inspect ALL images before changing to PASS.
    dest = a.receipt / 'privacy-review.json'
    if dest.exists(): raise SystemExit('Refusing to overwrite privacy review')
    save(dest, {'result': 'PENDING', 'reviewer': None, 'instruction': 'Inspect every listed original PNG. STOP on house names, addresses or private data.', 'sha256': {str(q.relative_to(a.receipt)): digest(q) for q in paths}})
else:
    if not a.assets: p.error('--assets required')
    publish_stills(a)
