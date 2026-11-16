#!/usr/bin/env python3
"""Local release/capture configuration. Environment values always win."""
import json
import os
from pathlib import Path
import re
import shlex
import sys

ROOT = Path(__file__).resolve().parent.parent
NAMES = ('ASC_KEY_ID', 'ASC_ISSUER', 'ASC_APP_ID', 'ASC_KEY_PATH',
         'APPLE_DEVELOPMENT_TEAM', 'OMARCHY_HA_URL', 'OMARCHY_WALLHUB_URL')

def load(environ=None, root=ROOT):
    env = os.environ if environ is None else environ
    file = Path(root) / 'scripts/release.local.json'
    values = json.loads(file.read_text()) if file.exists() else {}
    if not isinstance(values, dict) or any(not isinstance(k, str) or not isinstance(v, str) for k, v in values.items()):
        raise ValueError('Local release config must contain string values')
    result = {k: env.get(k, values.get(k, '')) for k in NAMES}
    result['ASC_ISSUER'] = env.get('ASC_ISSUER') or env.get('ASC_ISSUER_ID') or result['ASC_ISSUER']
    if not result['APPLE_DEVELOPMENT_TEAM']:
        team_file = Path(root) / 'Config/Local.xcconfig'
        if team_file.exists():
            match = re.search(r'^\s*DEVELOPMENT_TEAM\s*=\s*([^/\s;]+)', team_file.read_text(), re.M)
            if match:
                result['APPLE_DEVELOPMENT_TEAM'] = match[1]
    return result

if __name__ == '__main__':
    config = load()
    if sys.argv[1:] == ['--shell']:
        for name, value in config.items():
            if value:
                print('export ' + name + '=' + shlex.quote(value))
    elif sys.argv[1:] == ['--team']:
        print(config['APPLE_DEVELOPMENT_TEAM'])
    elif sys.argv[1:] == ['--check']:
        required = ('ASC_KEY_ID', 'ASC_ISSUER', 'APPLE_DEVELOPMENT_TEAM')
        missing = [k for k in required if not config[k]]
        if missing:
            sys.exit('Missing settings: ' + ', '.join(missing))
        print('Local signing/release configuration is complete; values withheld')
    else:
        sys.exit('usage: local_config.py --check | --shell | --team')
