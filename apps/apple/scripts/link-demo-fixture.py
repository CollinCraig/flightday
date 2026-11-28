#!/usr/bin/env python3
"""Materialize ignored fixture folders for XcodeGen and SwiftPM; never edit canonical data."""
from pathlib import Path
import os
import hashlib
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
# Prepare canonical theme assets for both XcodeGen and direct SwiftPM builds.
import runpy
runpy.run_path(str(ROOT / "scripts/copy-theme-assets.py"), run_name="__main__")

def materialize(source, destination):
    source = source.resolve(strict=True)
    if not source.is_dir():
        raise ValueError('Fixture source must be a directory')
    destination.parent.mkdir(parents=True, exist_ok=True)
    # Refuse external links inside canonical data; copying stays inside this source.
    for item in source.rglob('*'):
        if item.is_symlink() and not item.resolve().is_relative_to(source):
            raise ValueError('Fixture link escapes canonical source')
    def fingerprint(folder):
        # Stage A exports contain repeated manifests and scripts, not runtime fixture data.
        return {str(p.relative_to(folder)): hashlib.sha256(p.read_bytes()).hexdigest()
                for p in folder.rglob('*') if p.is_file() and not any(part.startswith('stage-a-') or part == 'packages' for part in p.relative_to(folder).parts)}
    if destination.is_dir() and not destination.is_symlink() and not any(p.name.startswith('stage-a-') or p.name == 'packages' for p in destination.rglob('*')) and fingerprint(destination) == fingerprint(source):
        return
    temp = Path(tempfile.mkdtemp(prefix='.fixture-stage-', dir=destination.parent))
    try:
        shutil.copytree(source, temp / 'content', symlinks=False, ignore=shutil.ignore_patterns('stage-a-*', 'packages'))
        if destination.is_symlink():
            destination.unlink()
        elif destination.exists():
            shutil.rmtree(destination)
        os.replace(temp / 'content', destination)
    finally:
        shutil.rmtree(temp, ignore_errors=True)

def prepare(root=ROOT, source=None):
    root = Path(root)
    choices = [root / '../../fixtures/demo-house', root / '../omarchy-wall/fixtures/demo-house']
    canonical = Path(source) if source else next((p for p in choices if p.is_dir()), None)
    if canonical is None:
        raise ValueError('Canonical demo fixture missing; pass its path as the first argument')
    if not canonical.is_absolute():
        canonical = root / canonical
    materialize(canonical, root / 'FlightDayCore/Sources/FlightDayCore/Resources/DemoHouse')
    # Reference the single canonical HYG folder. Do not create another source-data copy.
    wallpaper = next((p for p in [root / '../../fixtures/wallpaper', root / '../omarchy-wall/fixtures/wallpaper'] if p.is_dir()), None)
    if wallpaper is None:
        raise ValueError('Canonical wallpaper fixture missing')
    wallpaper_link = root / 'FlightDayCore/Sources/FlightDayCore/Resources/wallpaper'
    if wallpaper_link.is_symlink():
        if wallpaper_link.resolve() != wallpaper.resolve():
            wallpaper_link.unlink()
    elif wallpaper_link.exists():
        raise ValueError('Wallpaper resource must reference the canonical folder, not a copied catalogue')
    if not wallpaper_link.is_symlink():
        wallpaper_link.symlink_to(os.path.relpath(wallpaper.resolve(), wallpaper_link.parent), target_is_directory=True)
    materialize(root / 'FlightDayCore/Tests/FlightDayCoreTests/Fixtures/ha-v3', root / 'FlightDayCore/Tests/Fixtures/ha-v3')

if __name__ == '__main__':
    prepare(source=sys.argv[1] if len(sys.argv) > 1 else None)
    print('Prepared canonical demo and recorded v3 fixture folders')
