#!/usr/bin/env python3
"""Measurement build (Madeira 0.2.183, 2 Dec 2026): pull and compare Wine Linux metrics.

  compare-metrics.py pull DIR [--device UDID] [--bundle ID]   copy Documents/logs from the iPhone into DIR
  compare-metrics.py DIR_OR_CSV...                            one summary line per run (*.metrics.csv)

Each run is one obelisk-linux-game-<UUID>.metrics.csv written by Madeira once a second during a
Wine Linux game. Its header says the swap, donated memory and memory guard of that run.
Only the CSV files are read: the engine logs are copied too but not parsed here.
"""
import csv, statistics, subprocess, sys
from pathlib import Path

def pull(dest, device, bundle):
    Path(dest).mkdir(parents=True, exist_ok=True)
    cmd = ["xcrun", "devicectl", "device", "copy", "from", "--domain-type", "appDataContainer",
           "--domain-identifier", bundle, "--source", "Documents/logs", "--destination", dest]
    if device: cmd[4:4] = ["--device", device]
    subprocess.run(cmd, check=True)
    print(f"copied to {dest}")

THERMAL = {"nominal": 0, "fair": 1, "serious": 2, "critical": 3}

def num(row, key):
    try: return float(row[key])
    except (KeyError, ValueError, TypeError): return None

def pct(values, p):
    v = sorted(x for x in values if x is not None)
    return v[min(len(v) - 1, int((len(v) - 1) * p + 0.5))] if v else None

def summary(path):
    header, rows = {}, []
    with open(path, newline="") as f:
        lines = f.read().splitlines()
    guard = None
    for line in lines:
        if line.startswith("# memory guard"): guard = line[2:]
        elif line.startswith("# "):
            for item in line[2:].split():
                if "=" in item: k, v = item.split("=", 1); header[k] = v
    body = [l for l in lines if not l.startswith("#")]
    rows = list(csv.DictReader(body))
    # Only seconds where the game shows frames: the loading screens are not the comparison.
    play = [r for r in rows if (num(r, "fps_game") or 0) > 1]
    col = lambda rs, k: [num(r, k) for r in rs if num(r, k) is not None]
    def fmt(v, d=0): return "-" if v is None else f"{v:.{d}f}"
    dur = num(rows[-1], "t_s") if rows else 0
    read = sum(col(rows, "disk_read_mib_s")); written = sum(col(rows, "disk_written_mib_s"))
    hitch = sum(1 for r in play if (num(r, "frame_max_ms") or 0) > 50)
    return {
        "fichier": Path(path).name[:30],
        "swap": header.get("swap_mib", "?"), "donneur": header.get("donor_granted_mib", "?"),
        "garde": header.get("memory_guard_mib", "?"),
        "durée_s": fmt(dur), "jeu_s": str(len(play)),
        "empreinte_max": fmt(max(col(rows, "footprint_mib"), default=None)),
        "dispo_min": fmt(min(col(rows, "available_mib"), default=None)),
        "libre_min": fmt(min(col(rows, "free_mib"), default=None)),
        "donneur_pic": fmt(max(col(rows, "donor_peak_mib"), default=None)),
        "swap_fichier_max": fmt(max(col(rows, "swap_file_mib"), default=None)),
        "disque_lu_mib": fmt(read), "disque_écrit_mib": fmt(written),
        "fps_méd": fmt(pct(col(play, "fps_game"), 0.5), 1),
        "fps_bas5%": fmt(pct(col(play, "fps_game"), 0.05), 1),
        "p99_méd_ms": fmt(pct(col(play, "frame_p99_ms"), 0.5), 1),
        "s_avec_image>50ms": f"{hitch}/{len(play)}",
        "images>100ms": str(int(sum(col(play, "frames_over_100ms")))),
        "pire_image_ms": fmt(max(col(play, "frame_max_ms"), default=None)),
        "thermique_max": max((r.get("thermal", "") for r in rows), key=lambda t: THERMAL.get(t, -1), default="-"),
        "batterie": f"{rows[0].get('battery_pct','?')}→{rows[-1].get('battery_pct','?')} {rows[-1].get('battery_state','')}" if rows else "-",
        "garde_déclenchée": "oui" if guard else "non",
    }

def main():
    args = sys.argv[1:]
    if args[:1] == ["pull"]:
        dest = args[1]; device = bundle = None
        if "--device" in args: device = args[args.index("--device") + 1]
        bundle = args[args.index("--bundle") + 1] if "--bundle" in args else "com.obelisk.madeira.integration"
        return pull(dest, device, bundle)
    files = []
    for a in args or ["."]:
        p = Path(a)
        files += sorted(p.rglob("*.metrics.csv")) if p.is_dir() else [p]
    if not files: sys.exit("no *.metrics.csv found")
    out = [summary(f) for f in files]
    keys = list(out[0])
    for k in keys:
        print(f"{k:>20} " + " ".join(f"{o[k]:>22}" for o in out))

if __name__ == "__main__":
    main()
