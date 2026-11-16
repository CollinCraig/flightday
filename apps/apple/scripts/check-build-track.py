#!/usr/bin/env python3
"""Read-only artifact check; never print URLs, token data or matched file contents."""
from pathlib import Path
import argparse,json,plistlib,re
p=argparse.ArgumentParser();p.add_argument('artifact',type=Path);p.add_argument('--track',choices=['public','house'],required=True);a=p.parse_args()
if not a.artifact.is_dir():raise SystemExit('Artifact directory missing')
private=[];lan=[];plists=0;roles=[];track_values=[];bad_defaults=[];house_mismatch=[]
expected={}
if a.track=='house':
 local=Path('Config/Local.xcconfig').read_text()
 for key,setting in [('FlightDayDefaultHAURL','FLIGHTDAY_DEFAULT_HA_URL'),('FlightDayDefaultHubURL','FLIGHTDAY_DEFAULT_HUB_URL')]:
  match=re.search(r'^'+setting+r'\s*=\s*(.*?)\s*$',local,re.M)
  if not match:raise SystemExit('FAIL: House private endpoint setting missing (value withheld)')
  expected[key]=match[1].replace('$()','')
for file in a.artifact.rglob('*'):
 if file.is_symlink():continue
 if not file.is_file():continue
 if 'house-roles.private' in file.name:roles.append(file)
 if '.private.' in file.name:private.append(file)
 data=file.read_bytes()
 if any(v in data for v in [b'house-roles', 'house-roles'.encode('utf-16-le'), 'house-roles'.encode('utf-16-be')]) and file not in private:private.append(file)
 if any(v in data for v in [b'192.168.', '192.168.'.encode('utf-16-le'), '192.168.'.encode('utf-16-be')]):lan.append(file)
 if file.name=='Info.plist':
  try:info=plistlib.loads(data)
  except Exception:continue
  default_keys=[key for key in info if key.startswith('FlightDayDefault') and key.endswith('URL')]
  if default_keys:
   plists+=1
   if any(info.get(key) not in ['',None] for key in default_keys):bad_defaults.append(file)
   if a.track=='house' and any(info.get(key)!=value for key,value in expected.items()):house_mismatch.append(file)
  if 'FlightDayBuildTrack' in info:track_values.append(info['FlightDayBuildTrack'])
if a.track=='public' and (private or roles or lan or bad_defaults):raise SystemExit('FAIL: Public contains private resources or LAN/default data (values withheld)')
if house_mismatch:raise SystemExit('FAIL: House endpoint defaults differ from private config (values withheld)')
if a.track=='house' and not roles:raise SystemExit('FAIL: House private role resource missing')
if not plists:raise SystemExit('FAIL: No app default settings plists found')
if not track_values or any(v!=a.track for v in track_values):raise SystemExit('FAIL: Build track stamp missing or incorrect')
print(json.dumps({'track':a.track,'checkedDefaultPlists':plists,'privateResourceCount':len(private),'roleResourceCount':len(roles),'lanFileCount':len(lan),'status':'PASS'}))
