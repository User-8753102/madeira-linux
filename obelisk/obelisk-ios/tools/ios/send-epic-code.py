#!/usr/bin/env python3
"""Obtient un code d'échange Epic frais par Legendary (session Epic habituelle du Mac) et le transmet par câble
à ObeliskHello. Les arguments Epic sont écrits dans un fichier 0600 créé en exclusif dans un dossier privé,
copié dans Library/Caches/obelisk-epic-incoming du conteneur, puis supprimé du Mac. L'app le lit et le
supprime avant de lancer le jeu, et refuse un fichier de plus de 5 minutes.

Le code n'apparaît dans aucun argv, aucun journal ni aucune sortie de ce script. EAC et EOS ne sont pas modifiés.
À lancer juste avant de toucher « Rocket League » dans l'app.

    send-epic-code.py [--device UDID] [--locale fr]
"""

import argparse
import importlib.util
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

BUNDLE = "com.obelisk.hello"
RECEIPT = Path("/path/to/Obelisk Games/Epic/"
               "epic-52edd447ec86748fc2afecc6cd67acc7748a5461-Windows/.obelisk-install.json")
LEGENDARY = Path.home() / ".local/pipx/venvs/legendary-gl/bin/python"
REMOTE = "Library/Caches/obelisk-epic-incoming"


def qualification():
    # Mêmes arguments et même fournisseur Legendary que le lanceur Mac du lot 5 (ADR-0020).
    path = Path(__file__).resolve().parents[1] / "mono/run-epic-qualification.py"
    spec = importlib.util.spec_from_file_location("qualification", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def first_iphone():
    with tempfile.NamedTemporaryFile(suffix=".json") as out:
        subprocess.run(["xcrun", "devicectl", "list", "devices", "--json-output", out.name],
                       check=True, stdout=subprocess.DEVNULL)
        for d in json.load(open(out.name))["result"]["devices"]:
            p = d.get("hardwareProperties", {})
            if p.get("platform") == "iOS" and p.get("reality") == "physical":
                return d["identifier"]
    raise SystemExit("Aucun iPhone connecté.")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--device")
    ap.add_argument("--locale", default="en")
    ap.add_argument("--receipt", type=Path, default=RECEIPT)
    ap.add_argument("--legendary-python", type=Path, default=LEGENDARY)
    opts = ap.parse_args()
    device = opts.device or first_iphone()
    q = qualification()
    try:
        receipt = json.loads(opts.receipt.read_text())
        name, code = q.legendary_credentials(opts.legendary_python, receipt)
        if not name or not q.re.fullmatch(r"[A-Za-z0-9_-]{8,512}", code):
            raise ValueError
        # Sur iPhone, le journal du jeu reste à son emplacement habituel : l'app n'en garde que des marqueurs.
        args = [a for a in q.epic_arguments(receipt, name, code, opts.locale) if not a.startswith("-ABSLOG=")]
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        raise SystemExit("Reçu Epic ou session Legendary indisponible (lancer « legendary auth » si besoin).")
    finally:
        code = None
    if any(not a or any(c in a for c in "\n\r\0") for a in args):
        raise SystemExit("Argument Epic invalide.")

    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="obelisk-epic-ios-") as private:
        f = Path(private) / "obelisk-epic-incoming"
        fd = os.open(f, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            stream.write("\n".join(args) + "\n")
        args = None
        try:
            subprocess.run(["xcrun", "devicectl", "device", "copy", "to", "--device", device,
                            "--domain-type", "appDataContainer", "--domain-identifier", BUNDLE,
                            "--source", str(f), "--destination", REMOTE],
                           check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except subprocess.CalledProcessError:
            raise SystemExit("Copie vers l'iPhone refusée (iPhone déverrouillé et branché ?).")
        finally:
            f.unlink(missing_ok=True)
    print(f"Code envoyé à {time.strftime('%H:%M:%S')}. Touchez « Rocket League » dans l'app tout de suite "
          f"(l'app refuse un code de plus de 5 minutes).")


if __name__ == "__main__":
    main()
