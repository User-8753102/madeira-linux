#!/usr/bin/env python3
"""Lists the services and drivers a Wine prefix declares (System\\ControlSet001\\Services in system.reg). Read only.

Usage: wine-services.py PREFIX/system.reg [--json]
Prints, for each service with a Type: name, kind, start mode, group, image path. Wine's services.exe starts at boot the
services and drivers whose Start is 0, 1 or 2 (boot, system, auto); a driver runs in a winedevice.exe of its group.
"""
import json, re, sys

path = sys.argv[1]
raw = open(path, 'rb').read()
text = raw.decode('utf-16') if raw[:2] == b'\xff\xfe' else raw.decode('utf-8', 'replace')

KINDS = {1: 'kernel', 2: 'fs', 16: 'own', 32: 'share', 272: 'own+interactive', 288: 'share+interactive'}
STARTS = {0: 'boot', 1: 'system', 2: 'auto', 3: 'demand', 4: 'disabled'}
services = {}
current = None
for line in text.splitlines():
    if line.startswith('['):
        m = re.match(r'\[System\\\\ControlSet001\\\\Services\\\\([^\\\]]+)\]', line)
        current = services.setdefault(m.group(1), {}) if m else None
        continue
    if current is None:
        continue
    m = re.match(r'"([^"]+)"=(.*)', line)
    if m:
        current[m.group(1)] = m.group(2)


def dword(v):
    return int(v.split(':', 1)[1], 16) if v and v.startswith('dword:') else None


def string(v):
    if not v:
        return ''
    if v.startswith('str(2):'):
        v = v[7:]
    return v.strip('"').replace('\\\\', '\\')


rows = []
for name, v in sorted(services.items(), key=lambda x: x[0].lower()):
    t = dword(v.get('Type'))
    if t is None:
        continue
    s = dword(v.get('Start'))
    rows.append({'name': name, 'kind': KINDS.get(t, t), 'start': STARTS.get(s, s), 'group': string(v.get('Group')),
                 'image': string(v.get('ImagePath'))})
if '--json' in sys.argv:
    print(json.dumps(rows, indent=1))
else:
    for r in rows:
        print('\t'.join(str(r[k]) for k in ('name', 'kind', 'start', 'group', 'image')))
