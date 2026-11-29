import re, subprocess, sys, tempfile, time, json, os, signal
from pathlib import Path
out, W = Path(sys.argv[1]), Path(sys.argv[2])
t0 = time.time()
loadmap = re.compile(r'^\[[0-9.]+\] Log: LoadMap: ([A-Za-z0-9_]+)(\?Game=[A-Za-z_.]+)?(.*GameTags=([A-Za-z]+))?')
def launchlog():
    for home in Path(tempfile.gettempdir()).glob('obelisk-epic-*'):
        for p in home.glob('prefix/drive_c/users/*/Documents/My Games/Rocket League/TAGame/Logs/Launch.log'):
            if p.stat().st_mtime >= t0: return p
start = None
maps = []
while True:
    p = launchlog()
    if p:
        with p.open(errors='replace') as f:
            found = [m.group(1) + ('?' + m.group(4) if m.group(4) else '') for m in map(loadmap.match, f) if m]
        for name in found[len(maps):]:
            maps.append(name)
            (out / 'cartes.txt').open('a').write(f'{time.time():.3f} {name}\n')
            print(time.strftime('%H:%M:%S'), 'carte', name, flush=True)
        if start is None and maps and maps[-1].endswith('?Freeplay'):
            start = time.time()
            (out / 'freeplay-start').write_text(f'{start:.3f}\n')
            print(time.strftime('%H:%M:%S'), 'Free Play', flush=True)
    if start and time.time() - start >= 120:
        # Suite 12 : les réglages que le jeu utilise vraiment, dans le préfixe cloné (supprimé en fin d'essai).
        ini = p.parent.parent / 'Config' / 'TASystemSettings.ini' if p else Path('/nonexistent')
        if ini.exists() and not (out / 'TASystemSettings.ini').exists():
            (out / 'TASystemSettings.ini').write_bytes(ini.read_bytes())
        rows = [json.loads(l) for l in (W / 'on-process.jsonl').read_text().splitlines()]
        pid = rows[-1]['processes'][0][0]
        rend = [g for g in rows[-1]['graphics'] if rows[-1]['names'][str(g[0])] == 'virgl_render_server']
        for label, q in [('moteur', pid)] + ([('rendu', max(rend, key=lambda g: g[4])[0])] if rend else []):
            r = subprocess.run(['footprint', '-p', str(q), '--swapped', '--format', 'bytes'], capture_output=True, text=True, timeout=60)
            keep = [l for l in r.stdout.splitlines() if not re.search(r'AUTH_PASSWORD|access_token|exchange.?code|Bearer', l, re.I)]
            keep = [l for l in keep if re.match(r'^\s*[\d.,]|.*[Ff]ootprint|.*TOTAL|.*Dirty', l)]
            (out / f'{label}-fin.footprint').write_text('\n'.join(keep) + '\n')
            r = subprocess.run(['vmmap', '--summary', str(q)], capture_output=True, text=True, timeout=60)
            keep = [l for l in r.stdout.splitlines() if not re.search(r'AUTH_PASSWORD|access_token|exchange.?code|Bearer|/Users/', l, re.I)]
            (out / f'{label}-fin.vmmap').write_text('\n'.join(keep) + '\n')
        r = subprocess.run(['vmmap', '-wide', '-interleaved', str(pid)], capture_output=True, text=True, timeout=120)
        (out / 'moteur-fin.rwx').write_text('\n'.join(l for l in r.stdout.splitlines() if ' rwx/' in l) + '\n')
        (out / 'freeplay-end').write_text(f'{time.time():.3f}\n')
        print(time.strftime('%H:%M:%S'), 'fin des 120 s, arrêt', flush=True)
        ps = subprocess.run(['ps', '-axo', 'pid=,command='], capture_output=True, text=True).stdout.splitlines()
        for line in ps:
            pid_s, cmd = line.strip().split(None, 1)
            if cmd.startswith('perl -e') and str(W / 'launch-baseline.sh') in cmd:
                os.kill(int(pid_s), signal.SIGALRM)
        break
    time.sleep(2)
