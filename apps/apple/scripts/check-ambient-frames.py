#!/usr/bin/env python3
"""Compare one device/orientation's ambientClock JSON captures across all modes/times."""
import json
import math
import sys
from pathlib import Path

paths = [Path(p) for p in sys.argv[1:]]
if len(paths) < 16:
    raise SystemExit('Pass at least 16 *-clock.json files: 4 times x 4 Background modes, one screen.')
origin = json.loads(paths[0].read_text())
for path in paths:
    frame = json.loads(path.read_text())
    assert math.hypot(frame['x']-origin['x'], frame['y']-origin['y']) <= 3, path
    for key in ['width', 'height']:
        assert abs(frame[key]-origin[key]) < .01, (path, key)
print(f'PASS: {len(paths)} clock capture frames within 3 px; constant size')
