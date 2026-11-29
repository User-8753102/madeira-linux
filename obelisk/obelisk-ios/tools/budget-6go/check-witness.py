#!/usr/bin/env python3
"""Reads one run of run-witness.sh and reports, at the moment the guest printed PASS, which code buffers were alive.

Usage: check-witness.py RUN_DIR [--expect-live N] [--expect-migrations]
Exit 0 when the guest passed and the expectations hold. Prints one JSON line.
"""
import json, re, sys
from pathlib import Path

d = Path(sys.argv[1])
args = sys.argv[2:]
expect_live = int(args[args.index('--expect-live') + 1]) if '--expect-live' in args else None
expect_migr = '--expect-migrations' in args

stdout = (d / 'stdout.txt').read_text()
rc = (d / 'rc.txt').read_text().strip()
m = re.search(r'pass_ms=(\d+)', stdout)
passed = 'PASS' in stdout and rc == 'rc=0' and m is not None
t_pass = int(m.group(1)) / 1000 if m else None

buffers, migrations, fills = {}, [], 0
for line in (d / 'jit.log').read_text().splitlines():
    f = line.split()
    if len(f) < 2:
        continue
    t, ev = float(f[0]), f[1]
    kv = dict(x.split('=', 1) for x in f[2:] if '=' in x)
    if ev == 'alloc':
        buffers.setdefault(kv['buf'], []).append([t, None, int(kv['size'])])
    elif ev == 'free':
        gens = buffers.get(kv['buf'])
        if gens and gens[-1][1] is None:
            gens[-1][1] = t
    elif ev == 'full':
        fills += 1
    elif ev == 'migrate':
        migrations.append({'t': t, 'buf': kv['buf'], 'holders': int(kv['holders'])})

live = []
if t_pass is not None:
    for buf, gens in buffers.items():
        for a, fr, size in gens:
            if a <= t_pass and (fr is None or fr > t_pass):
                live.append({'buf': buf, 'size_mib': size >> 20, 'age_s': round(t_pass - a, 3)})

ok = passed
if expect_live is not None:
    ok &= len(live) == expect_live
if expect_migr:
    ok &= len(migrations) > 0
print(json.dumps({'run': d.name, 'guest_pass': passed, 'fills': fills, 'migrations': len(migrations),
                  'migrate_holders': [x['holders'] for x in migrations], 'live_at_pass': len(live),
                  'live': live, 'ok': bool(ok)}))
sys.exit(0 if ok else 1)
