#!/usr/bin/env python3
"""Analyse d'un journal .profil d'ObeliskHello : profil plat par thread, par fenêtre de temps."""
import sys, subprocess, collections, re
path, binary = sys.argv[1], sys.argv[2]
t0, t1 = (float(sys.argv[3]), float(sys.argv[4])) if len(sys.argv) > 4 else (0, 1e9)
images, names, samples = {}, {}, []
for line in open(path, errors='replace'):
    line = line.rstrip('\n')
    if line.startswith('I '):
        _, i, base, p = line.split(' ', 3); images[i] = (int(base, 16), p)
    elif line.startswith('N '):
        parts = line.split(' ', 2); names[parts[1]] = parts[2] if len(parts) > 2 else ''
    elif line.startswith('S '):
        head, _, fr = line.partition('|')
        _, t, th = head.split()[:3]
        t = float(t)
        if t0 <= t <= t1: samples.append((t, th, fr.split()))
main = [i for i, (b, p) in images.items() if p.endswith('/ObeliskHello')]
addrs = set()
for _, _, fr in samples:
    for f in fr[:6]:
        m = re.match(r'(\d+)\+([0-9a-f]+)$', f)
        if m and m.group(1) in main: addrs.add(int(m.group(2), 16))
sym = {}
if main and addrs:
    base = images[main[0]][0]; addrs = sorted(addrs)
    for k in range(0, len(addrs), 2000):
        chunk = addrs[k:k+2000]
        out = subprocess.run(['atos', '-o', binary, '-l', hex(base)] + [hex(base + a) for a in chunk], capture_output=True, text=True).stdout.splitlines()
        for a, s in zip(chunk, out): sym[a] = re.sub(r' \(in ObeliskHello\)', '', s)[:110]
def name(f):
    if f == 'J': return 'JIT (code invité traduit)'
    m = re.match(r'(\d+)\+([0-9a-f]+)$', f)
    if not m: return f
    i, off = m.group(1), int(m.group(2), 16)
    if i in main: return sym.get(off, hex(off))
    return images.get(i, (0, '?'))[1].rsplit('/', 1)[-1] + '+' + hex(off) if images.get(i, (0, ''))[1].rsplit('/',1)[-1].startswith('libsystem_kernel') else images.get(i, (0, '?'))[1].rsplit('/', 1)[-1]
by_thread = collections.Counter(th for _, th, _ in samples)
print(f'{len(samples)} échantillons entre {t0} et {t1} s')
for th, n in by_thread.most_common(4):
    print(f'\n== thread {th} « {names.get(th, "")} » : {n} échantillons ({n/100:.0f} s de CPU environ)')
    top = collections.Counter(); caller = collections.Counter(); cats = collections.Counter()
    for _, t2, fr in samples:
        if t2 != th or not fr: continue
        top[name(fr[0])] += 1
        cats['JIT' if fr[0] == 'J' else 'hors JIT'] += 1
        # premier cadre hors JIT et hors libsystem : qui a appelé
        for f in fr[1:]:
            n2 = name(f)
            if f != 'J': caller[n2] += 1; break
    print('  ', dict(cats))
    for s, c in top.most_common(25): print(f'  {100*c/n:5.1f} %  {s}')
    print('  -- premier appelant hors JIT --')
    for s, c in caller.most_common(12): print(f'  {100*c/n:5.1f} %  {s}')
