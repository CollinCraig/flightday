#!/usr/bin/env python3
"""Copy only the canonical shared theme assets; never curate a platform fork."""
from pathlib import Path
import shutil
apple=Path(__file__).resolve().parents[1]
choices=[apple.parent/'omarchy-wall',apple.parent.parent]
source=next((p for p in choices if (p/'fixtures/on-this-day.json').is_file()),None)
if source is None: raise SystemExit('Canonical fixtures/on-this-day.json not found')
target=apple/'FlightDayCore/Sources/FlightDayUI/Resources'
for name,dest in [('on-this-day.json','on-this-day.json'),('audio/quindar.caf','quindar.caf'),('audio/quindar.m4a','quindar.m4a'),('audio/LICENSE.md','Quindar-LICENSE.md')]:
    src=source/'fixtures'/name;out=target/dest
    if not out.exists() or out.read_bytes()!=src.read_bytes(): shutil.copyfile(src,out)
print('Canonical theme assets prepared')
