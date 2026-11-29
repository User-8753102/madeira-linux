#!/usr/bin/env python3
"""Copie par câble, dans le conteneur d'ObeliskHello (com.obelisk.hello), ce dont Rocket League a besoin
en plus du jeu : le rootfs Linux d'Obelisk et une copie du préfixe Wine du jeu sans ses journaux.

Chaque copie est encadrée par un fichier d'état : « en cours » d'abord, « complète » seulement après
comparaison du nombre de fichiers et des tailles entre le Mac et l'iPhone. L'app refuse de lancer le jeu
tant que l'état n'est pas « complète ». Une copie interrompue se refait en relançant ce script.
Le jeu lui-même (déjà copié, 41,2 Gio) n'est ni recopié ni modifié.

    install-rocket-league.py [--device UDID] [--only root|prefix]
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

BUNDLE = "com.obelisk.hello"
LINUX = Path.home() / "Library/Application Support/com.zagrios.obelisk/Voile/v26.3.0-24/linux"
PREFIX = (Path.home() / "Library/Application Support/com.zagrios.obelisk/Prefixes"
          / "epic-52edd447ec86748fc2afecc6cd67acc7748a5461-Windows-linux/prefix")
TARGETS = {
    "root": ("Library/Application Support/linux-root", "Library/Application Support/linux-root.etat"),
    "prefix": ("Library/Application Support/home-rl/prefix", "Library/Application Support/home-rl/prefix.etat"),
}


def devicectl(*args, json_out=False):
    cmd = ["xcrun", "devicectl", *args]
    if not json_out:
        subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)
        return None
    with tempfile.NamedTemporaryFile(suffix=".json") as out:
        subprocess.run(cmd + ["--json-output", out.name], check=True, stdout=subprocess.DEVNULL)
        return json.load(open(out.name))


def first_iphone():
    data = devicectl("list", "devices", json_out=True)
    for d in data["result"]["devices"]:
        props = d.get("hardwareProperties", {})
        if props.get("platform") == "iOS" and props.get("reality") == "physical" and \
                d.get("connectionProperties", {}).get("tunnelState") != "unavailable":
            return d["identifier"]
    raise SystemExit("Aucun iPhone connecté.")


def write_state(device, remote, text):
    with tempfile.TemporaryDirectory() as tmp:
        f = Path(tmp) / "etat"
        f.write_text(text + "\n")
        devicectl("device", "copy", "to", "--device", device, "--domain-type", "appDataContainer",
                  "--domain-identifier", BUNDLE, "--source", str(f), "--destination", remote)


def local_inventory(root):
    files = {}
    for dirpath, dirnames, filenames in os.walk(root):
        for name in filenames + [d for d in dirnames if os.path.islink(os.path.join(dirpath, d))]:
            p = Path(dirpath) / name
            rel = str(p.relative_to(root))
            files[rel] = None if p.is_symlink() else p.stat().st_size
    return files


def remote_inventory(device, remote):
    data = devicectl("device", "info", "files", "--device", device, "--domain-type", "appDataContainer",
                     "--domain-identifier", BUNDLE, "--subdirectory", remote, json_out=True)
    files = {}

    # Entrées de la forme {relativePath, metadata: {size}, resources: {isDirectory, isSymbolicLink}}.
    for entry in data["result"]["files"]:
        res = entry.get("resources", {})
        if res.get("isDirectory") and not res.get("isSymbolicLink"):
            continue
        files[entry["relativePath"]] = None if res.get("isSymbolicLink") else entry["metadata"]["size"]
    return files


def verify(device, local_root, remote):
    want = local_inventory(local_root)
    got = remote_inventory(device, remote)
    # Les chemins renvoyés par devicectl sont relatifs au sous-dossier demandé, ou au conteneur.
    prefix = remote.rstrip("/") + "/"
    got = {k[len(prefix):] if k.startswith(prefix) else k: v for k, v in got.items()}
    missing = [k for k in want if k not in got]
    wrong = [k for k, size in want.items() if size is not None and k in got
             and isinstance(got[k], int) and got[k] != size]
    regular = [k for k, s in want.items() if s is not None]
    return len(want), missing, wrong, sum(want[k] for k in regular)


def strip_links(root):
    # devicectl refuse les liens dont la cible contient « .. » (rootfs Debian, dosdevices de Wine) :
    # la copie part sans liens, et l'app les recrée depuis .obelisk-liens (chemin TAB cible par ligne).
    lines = []
    for dirpath, dirnames, filenames in os.walk(root):
        for name in filenames + dirnames:
            p = Path(dirpath) / name
            if p.is_symlink():
                target = os.readlink(p)
                rel = str(p.relative_to(root))
                if "\t" in rel + target or "\n" in rel + target:
                    raise SystemExit(f"Lien inattendu : {rel}")
                lines.append(f"{rel}\t{target}")
                p.unlink()
        dirnames[:] = [d for d in dirnames if not (Path(dirpath) / d).is_symlink() and (Path(dirpath) / d).exists()]
    (Path(root) / ".obelisk-liens").write_text("\n".join(sorted(lines)) + "\n")
    print(f"{len(lines)} liens retirés de la copie, recréés par l'app.", flush=True)


def copy(device, what, source):
    remote, state = TARGETS[what]
    stamp = time.strftime("%Y-%m-%dT%H:%M:%S")
    write_state(device, state, f"en cours {stamp}")
    print(f"{what} : copie de {source} vers {remote}…", flush=True)
    devicectl("device", "copy", "to", "--device", device, "--domain-type", "appDataContainer",
              "--domain-identifier", BUNDLE, "--source", str(source), "--destination", remote)
    count, missing, wrong, total = verify(device, source, remote)
    if missing or wrong:
        print(f"{what} : vérification échouée, {len(missing)} absents, {len(wrong)} de taille différente "
              f"(ex. {(missing + wrong)[:3]}). État laissé « en cours » : relancer le script.", flush=True)
        return False
    write_state(device, state, f"complète {stamp} {count} entrées {total} octets")
    print(f"{what} : complète, {count} entrées, {total / 2**20:.0f} Mio vérifiés.", flush=True)
    return True


def staged_prefix(tmp):
    # Copie du préfixe sans les journaux : Launch.log répète l'argv Windows (code d'échange Epic).
    dest = Path(tmp) / "prefix"
    subprocess.run(["cp", "-cR", str(PREFIX), str(dest)], check=True)
    removed = 0
    for pattern in ("drive_c/users/*/Documents/My Games/Rocket League/TAGame/Logs/*.log",
                    "drive_c/users/*/AppData/Roaming/EasyAntiCheat/*/*/anticheatlauncher*.log"):
        for log in dest.glob(pattern):
            log.unlink()
            removed += 1
    print(f"prefix : {removed} journaux retirés de la copie.", flush=True)
    strip_links(dest)
    return dest


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--device")
    ap.add_argument("--only", choices=TARGETS)
    opts = ap.parse_args()
    device = opts.device or first_iphone()
    ok = True
    if opts.only in (None, "root"):
        with tempfile.TemporaryDirectory(prefix="obelisk-root-") as tmp:
            dest = Path(tmp) / "root"
            subprocess.run(["cp", "-cR", str(LINUX / "root"), str(dest)], check=True)
            strip_links(dest)
            ok &= copy(device, "root", dest)
    if opts.only in (None, "prefix"):
        with tempfile.TemporaryDirectory(prefix="obelisk-prefix-") as tmp:
            ok &= copy(device, "prefix", staged_prefix(tmp))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
