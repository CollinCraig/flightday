#!/usr/bin/env python3
"""Original static scene illustrations. Run image encoding on a system with the image encoder installed.
No weather, star catalogue, map imagery, ISS or location observations are invented by these posters.
"""
import argparse
import hashlib
import json
from pathlib import Path
import random
import subprocess
import tempfile


def artwork(scene):
    defs = '''<defs>
    <linearGradient id="sky" x2="0" y2="1"><stop stop-color="#050912"/><stop offset="1" stop-color="#261b2c"/></linearGradient>
    <radialGradient id="earth" cx=".3" cy=".3"><stop stop-color="#263953"/><stop offset=".7" stop-color="#101b30"/><stop offset="1" stop-color="#03070e"/></radialGradient>
    <radialGradient id="sun"><stop stop-color="#78533a"/><stop offset="1" stop-color="#563321"/></radialGradient>
    <clipPath id="globe"><circle cx="1260" cy="490" r="320"/></clipPath>
    </defs>'''
    shapes = ['<rect width="1920" height="1080" fill="url(#sky)"/>']
    if scene == 'sky':
        shapes += ['<circle cx="1400" cy="700" r="50" fill="url(#sun)"/>']
        for x, y, w in [(230, 260, 760), (1120, 400, 650), (720, 580, 460)]:
            shapes += [f'<ellipse cx="{x}" cy="{y}" rx="{w/2}" ry="13" fill="#6d6173" opacity=".07"/>']
    elif scene in ('stars', 'night'):
        shapes = ['<rect width="1920" height="1080" fill="#000000"/>']
        rng = random.Random(15015)
        for _ in range(500):
            x, y, r = rng.randrange(1920), rng.randrange(1080), rng.choice([.6, .8, 1.1, 1.6])
            color = "#1e0c02" if scene == "night" else "#657083"
            shapes += [f'<circle cx="{x}" cy="{y}" r="{r}" fill="{color}"/>']
    elif scene == 'earth':
        shapes = ['<rect width="1920" height="1080" fill="#03050b"/>', '<circle cx="1260" cy="490" r="325" fill="#213044"/>', '<circle cx="1260" cy="490" r="320" fill="url(#earth)"/>', '<g clip-path="url(#globe)" stroke="#546379" fill="none" opacity=".18" stroke-width="1.5">']
        for r in [85, 170, 255]:
            shapes += [f'<ellipse cx="1260" cy="490" rx="{r}" ry="320"/>', f'<ellipse cx="1260" cy="490" rx="320" ry="{r/2}"/>']
        shapes += ['</g>']
    elif scene == 'weather':
        for x, y, w in [(400, 240, 850), (1230, 330, 960), (650, 470, 1000), (1520, 590, 700)]:
            shapes += [f'<ellipse cx="{x}" cy="{y}" rx="{w/2}" ry="80" fill="#444654" opacity=".12"/>']
    return '<svg xmlns="http://www.w3.org/2000/svg" width="1920" height="1080" viewBox="0 0 1920 1080">' + defs + ''.join(shapes) + '</svg>'


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    entries = {}
    with tempfile.TemporaryDirectory(prefix='flightday-posters-') as temp:
        for scene in ['sky', 'stars', 'earth', 'weather', 'night']:
            svg = Path(temp) / f'{scene}.svg'
            svg.write_text(artwork(scene))
            target = args.output / f'wallpaper-{scene}.webp'
            subprocess.run(['magick', '-background', 'black', str(svg), '-strip', '-quality', '76', str(target)], check=True)
            data = target.read_bytes()
            entries[target.name] = {'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest()}
    (args.output / 'poster-hashes.json').write_text(json.dumps(entries, indent=2) + '\n')
    print(json.dumps({'total_bytes': sum(e['bytes'] for e in entries.values()), 'files': entries}))


if __name__ == '__main__':
    main()
