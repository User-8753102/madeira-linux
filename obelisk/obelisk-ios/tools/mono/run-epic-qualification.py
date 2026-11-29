#!/usr/bin/env python3
"""Pass Epic launch arguments to the qualification launcher without retaining raw logs."""

import argparse
import getpass
import json
import os
import re
import selectors
import shutil
import subprocess
import tempfile
import time
import warnings
from pathlib import Path

GUARD = re.compile(rb"^\[slots\] guard (access|walk) active-host=0x[0-9a-f]+ "
                   rb"active-guest=0x[0-9a-f]+ offset=0x[0-9a-f]+ guest=0x[0-9a-f]+ "
                   rb"(emulated|rebased|fatal)\s*$")
SWAP = re.compile(rb"^.*\bswap active: ([0-9]+) MiB, minimum ([0-9]+) MiB\s*$")
STATUS = re.compile(rb"^\[qualif\] (wineserver-start|wine|wineserver-wait)=([0-9]+)\s*$")
GAME_MARKERS = {
    "Startup_CreateViewport": "viewport",
    "failed to init LauncherCheck module": "launchercheck_failed",
    "VersionMismatch": "version_mismatch",
    "Failed to init online subsytem (OnlineSubsystemEOS": "eos_init_failed",
    "Login successful for player": "psynet_login",
    "EAC: Beginning protected session": "eac_protected_session",
    "EAC: Ended protected session": "eac_protected_session_ended",
}


def epic_arguments(receipt, name, code, locale):
    if not re.fullmatch(r"[A-Za-z0-9-]{1,64}", locale):
        raise ValueError("Locale Epic invalide")
    for field in ("app_name", "account_id", "namespace"):
        if not isinstance(receipt.get(field), str) or not receipt[field]:
            raise ValueError("Reçu Epic incomplet")
    args = [
        "-AUTH_LOGIN=unused",
        f"-AUTH_PASSWORD={code}",
        "-AUTH_TYPE=exchangecode",
        f"-epicapp={receipt['app_name']}",
        "-epicenv=Prod",
        "-EpicPortal",
        r"-ABSLOG=Z:\home\user\.obelisk-game-stream",
        f"-epicusername={name}",
        f"-epicuserid={receipt['account_id']}",
        f"-epiclocale={locale}",
        f"-epicsandboxid={receipt['namespace']}",
    ]
    if receipt.get("deployment_id"):
        args.append(f"-epicdeploymentid={receipt['deployment_id']}")
    return args


def terminal_credentials():
    with warnings.catch_warnings():
        warnings.simplefilter("error", getpass.GetPassWarning)
        name = getpass.getpass("Nom d’affichage Epic (saisie masquée) : ")
        code = getpass.getpass("Code d’échange Epic frais (saisie masquée) : ")
    return name, code


def legendary_credentials(python, receipt):
    # Use Legendary's normal host session and exchange endpoint. The game
    # installation is managed by Obelisk and need not be registered in Legendary.
    provider = """
import json
import sys
from legendary.core import LegendaryCore

core = LegendaryCore()
if not core.login():
    sys.exit(2)
account = core.lgd.userdata
if account["account_id"] != sys.argv[1]:
    sys.exit(3)
print(json.dumps([account["displayName"], core.egs.get_game_token()["code"]]))
"""
    result = subprocess.run(
        [str(python), "-c", provider, receipt["account_id"]],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True, timeout=90,
    )
    return json.loads(result.stdout)


def stage_epic_arguments(home, args):
    if any(not arg or any(ch in arg for ch in "\n\r\0") for arg in args):
        raise ValueError("Argument Epic invalide")
    shutil.copyfile(Path(__file__).with_name("epic-guest-launch.sh"), home / ".obelisk-epic-launch")
    fd = os.open(home / ".obelisk-epic-args", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as stream:
        stream.write("\n".join(args) + "\n")


def prepare_game_stream(home):
    # A game build can ignore ABSLOG. Block the normal log directory in the
    # disposable Wine prefix too, so there is no fallback file on disk.
    prefix = (home / "prefix").resolve()
    documents_dirs = list((prefix / "drive_c/users").glob("*/Documents"))
    if not documents_dirs:
        raise ValueError("Aucun dossier Documents dans le préfixe de qualification")
    stream = home / ".obelisk-game-stream"
    os.mkfifo(stream, 0o600)
    for documents in documents_dirs:
        logs = (documents / "My Games/Rocket League/TAGame/Logs").resolve()
        if not logs.is_relative_to(prefix):
            raise ValueError("Le dossier de journaux Wine sort du préfixe temporaire")
        logs.mkdir(parents=True, exist_ok=True)
        for path in logs.iterdir():
            if path.is_file() or path.is_symlink():
                path.unlink()
        os.link(stream, logs / "Launch.log")
        logs.chmod(0o500)
    return stream


def run(command, home, summary, game_stream, seconds=600):
    # The game repeats its Windows argv. Read its log from a pipe, keeping
    # fixed markers only. The host's output is filtered the same way.
    env = dict(os.environ, OBELISK_QUALIF_HOME=str(home), RL_SECONDS=str(seconds))
    for key in ("BASH_ENV", "ENV", "SHELLOPTS", "FEXDARWIN_DUMP_DIR", "LKD_TRACE", "WINEDEBUG"):
        env.pop(key, None)
    started = time.monotonic()
    pipe = os.open(game_stream, os.O_RDWR | os.O_NONBLOCK)
    try:
        with subprocess.Popen(command, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE) as process:
            with selectors.DefaultSelector() as selector:
                selector.register(process.stderr, selectors.EVENT_READ, "host")
                selector.register(pipe, selectors.EVENT_READ, "game")
                pending = {"host": b"", "game": b""}
                while True:
                    events = selector.select(0.25)
                    if not events and process.poll() is not None:
                        break
                    for key, _ in events:
                        chunk = os.read(key.fd, 65536)
                        if not chunk:
                            selector.unregister(key.fileobj)
                            continue
                        source = key.data
                        lines = (pending[source] + chunk).split(b"\n")
                        pending[source] = lines.pop()[-65536:]
                        for line in lines:
                            if source == "game":
                                for marker, field in GAME_MARKERS.items():
                                    if marker.encode() in line and not summary.get(field):
                                        summary[field] = True
                                        print(f"Marqueur jeu : {field}", flush=True)
                            else:
                                if match := GUARD.fullmatch(line):
                                    field = match[2].decode("ascii")
                                    summary["guard"][field] += 1
                                if match := SWAP.fullmatch(line):
                                    summary["swap_mib"] = int(match[1])
                                    summary["swap_min_mib"] = int(match[2])
                                if match := STATUS.fullmatch(line):
                                    summary[match[1].decode("ascii")] = int(match[2])
                                if line.startswith(b"neptune: guest swapchain: created "):
                                    summary["swapchain"] = True
            summary["exit"] = process.wait()
    finally:
        os.close(pipe)
    summary["seconds"] = round(time.monotonic() - started, 2)


def collect_guest_markers(home, summary):
    for log in home.glob("prefix/drive_c/users/*/AppData/Roaming/EasyAntiCheat/*/*/anticheatlauncher.log"):
        if "301, 'Easy Anti-Cheat successfully loaded in-game'" in log.read_text(errors="replace"):
            summary["eac_301"] = True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--prefix", type=Path, required=True)
    parser.add_argument("--locale", default="en")
    parser.add_argument("--legendary-python", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--seconds", type=int, default=600)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    opts = parser.parse_args()
    if opts.seconds < 1:
        parser.error("--seconds doit être positif")
    if len(opts.command) < 2 or opts.command[0] != "--":
        parser.error("indiquer le lanceur après --")
    try:
        receipt = json.loads(opts.receipt.read_text())
        if opts.legendary_python is None:
            name, code = terminal_credentials()
        else:
            name, code = legendary_credentials(opts.legendary_python, receipt)
        if not name or not re.fullmatch(r"[A-Za-z0-9_-]{8,512}", code):
            raise ValueError("Saisie Epic incomplète")
        args = epic_arguments(receipt, name, code, opts.locale)
    except (OSError, ValueError, KeyError, EOFError, getpass.GetPassWarning, subprocess.SubprocessError):
        parser.exit(2, "Reçu Epic ou authentification locale indisponible.\n")

    os.umask(0o077)
    summary = {"guard": {"emulated": 0, "rebased": 0, "fatal": 0}}
    summary.update(dict.fromkeys((*GAME_MARKERS.values(), "swapchain", "eac_301"), False))
    try:
        with tempfile.TemporaryDirectory(prefix="obelisk-epic-") as private:
            home = Path(private)
            # Start with a fresh pair of logs. The prefix may include sessions
            # from an earlier run that would otherwise count towards this one.
            subprocess.run(
                ["cp", "-cR", str(opts.prefix.resolve()), str(home / "prefix")],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True,
            )
            for pattern in (
                "prefix/drive_c/users/*/Documents/My Games/Rocket League/TAGame/Logs/Launch.log",
                "prefix/drive_c/users/*/AppData/Roaming/EasyAntiCheat/*/*/anticheatlauncher.log",
            ):
                for log in home.glob(pattern):
                    log.unlink()
            game_stream = prepare_game_stream(home)
            stage_epic_arguments(home, args)
            run(opts.command[1:], home, summary, game_stream, opts.seconds)
            collect_guest_markers(home, summary)
        opts.output.write_text(json.dumps(summary, indent=2) + "\n")
    except (OSError, ValueError, subprocess.CalledProcessError):
        parser.exit(1, "Le lanceur ou la collecte a échoué.\n")
    print(f"Qualification terminée (sortie {summary['exit']}, {summary['seconds']} s).")


if __name__ == "__main__":
    main()
