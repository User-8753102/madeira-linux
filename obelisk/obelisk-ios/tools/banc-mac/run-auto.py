import importlib.util, json, os, re, selectors, subprocess, sys, time
from pathlib import Path

lab = Path(__file__).resolve().parent
mode = sys.argv[1]
duration = float(sys.argv[2])
extra = dict(a.split("=",1) for a in sys.argv[3:])
product = Path.home() / "Library/Application Support/com.zagrios.obelisk"
linux = product / "Voile/v26.3.0-25/linux"
wine = linux / "wine"
wine_dir = extra.get("BANC_WINE_DIR", os.environ.get("BANC_WINE_DIR"))
if wine_dir:
    wine = Path(wine_dir).expanduser().resolve()
    if any(separator in str(wine) for separator in (";", ":")):
        sys.exit("BANC_WINE_DIR contient un séparateur de FEXDARWIN_BIND (: ou ;)")
    if not all((wine / relative).is_file() for relative in (
        "bin/wine", "bin/wineserver", "lib/wine/x86_64-unix/ntdll.so"
    )):
        sys.exit(f"BANC_WINE_DIR ne contient pas une distribution Wine complète : {wine}")
run = lab / f"run-{mode}"
run.mkdir(mode=0o700)
home = run / "home"
home.mkdir(mode=0o700)
short = lab / f"s{mode}"  # AF_UNIX has a small path limit.
short.mkdir(mode=0o700)
game_id = "epic-52edd447ec86748fc2afecc6cd67acc7748a5461-Windows"
game = lab.parent.parent / "Application Support/Obelisk/Obelisk Games/Epic" / game_id
seed = product / "Prefixes" / (game_id+"-linux") / "prefix"
subprocess.run(["cp", "-cR", str(seed), str(home/"prefix")], check=True)
subprocess.run(["cp", str(lab/"rl-launch.sh"), str(home/"rl-launch.sh")], check=True)
# 16 nov. : BANC_USER_REG=fichier ajouté à la fin du user.reg de la copie du préfixe (traces Wine ciblées).
if os.environ.get("BANC_USER_REG"):
    with open(home/"prefix/user.reg", "a") as f:
        f.write("\n" + Path(os.environ["BANC_USER_REG"]).read_text())
# 16 nov. : réglages du jeu propres au banc (copie du préfixe seulement), BANC_INI="Clé=Valeur;..."
ini = home/"prefix/drive_c/users/crossover/Documents/My Games/Rocket League/TAGame/Config/TASystemSettings.ini"
for kv in filter(None, os.environ.get("BANC_INI", "").split(";")):
    k, v = kv.split("=", 1)
    text = ini.read_text()
    text = re.sub(rf"(?m)^{re.escape(k)}=.*$", f"{k}={v}", text)
    ini.write_text(text)
qual = lab.parent/"obelisk-claude-essai/tools/mono/run-epic-qualification.py"
spec = importlib.util.spec_from_file_location("qualification", qual)
q = importlib.util.module_from_spec(spec)
spec.loader.exec_module(q)
game_stream = q.prepare_game_stream(home)
host_stream = run/"engine.fifo"
os.mkfifo(host_stream, 0o600)
receipt = json.loads((game/".obelisk-install.json").read_text())
python = Path.home()/".local/pipx/venvs/legendary-gl/bin/python"
# 16 nov. : banc hors ligne par défaut (code vide, comme Madeira) pour ne pas solliciter Epic à chaque essai.
# Le nom d'affichage est gardé dans un fichier privé après le premier appel.
cache = lab/".nom-epic"
if os.environ.get("BANC_EN_LIGNE") == "1" or not cache.exists():
    name, code = q.legendary_credentials(python, receipt)
    cache.write_text(name); cache.chmod(0o600)
if os.environ.get("BANC_EN_LIGNE") != "1":
    name, code = cache.read_text(), ""
q.stage_epic_arguments(home, q.epic_arguments(receipt, name, code, "fr"))
command=[str(lab/"ObeliskBench.app/Contents/MacOS/ObeliskBench"), str(linux/"root"), str(host_stream), "8192", "/bin/sh", "/home/user/rl-launch.sh"]
env = dict(os.environ, OBH_WSD=str(short),
           OBH_DXMT=str(linux/"graphics/dxmt-native.framework/dxmt-native"),
           OBH_MAC_ARENA_MB="1152", OBH_MAC_CODE_CAP_MB="384",
           OBH_CONTEXT_CAPS="4", OBH_GAME_GENERATION="1", OBH_ARENA_CENSUS="1",
           OBH_JIT_PARK_FUTEX="1", LKD_RAM_BUDGET_MB="4500", LKD_SWAP_MIN_MB="1", LKD_FS_CACHE="1",
           OBH_ARENA_RETENTION="1", OBH_JIT_PARK_NTSYNC="1", OBH_JIT_PARK_LAZY="1", OBH_FEX_CONFIG="MULTIBLOCK=1",
           OBH_WSD_HZ="1000", OBH_WSD_SNAP=str(run),
           OBH_GUEST_ENV="VTEST_SOCKET_NAME=/run/obelisk/vtest.sock;NPT_DEBUG=force_vtest;WSD_SOCKET=/run/obelisk/wsd.sock",
           FEXDARWIN_ROOT_RO="1",
           FEXDARWIN_BIND=f"/opt/wine={wine}:ro;/home/user={home};/opt/game={game}:ro;/run/obelisk={short};/tmp={short}")
# 16 nov. : hors ligne comme Madeira (aucun DNS : le jeu passe par le CLUF hors ligne). Copie de /etc du rootfs
# avec un resolv.conf sans serveur joignable, montée par-dessus /etc.
if os.environ.get("BANC_EN_LIGNE") != "1":
    etc = run/"etc"
    subprocess.run(["cp", "-R", str(linux/"root/etc"), str(etc)], check=True)
    (etc/"resolv.conf").write_text("nameserver 127.0.0.1\noptions timeout:1 attempts:1\n")
    env["FEXDARWIN_BIND"] = env["FEXDARWIN_BIND"] + f";/etc={etc}:ro"
env.update(extra)
# Les variables Wine doivent passer dans l'environnement de l'invité LKD.
for key in ("WINE_EVENT_POOL", "WINEDEBUG"):
    if key in env:
        env["OBH_GUEST_ENV"] += f";{key}={env[key]}"
(run/"env-extra.json").write_text(json.dumps(extra)+"\n")
for key in ("OBH_UNCAPPED", "OBH_MAC_UNCAPPED", "OBH_NO_ARENA", "OBH_PROFILE", "LKD_TRACE", "FEXDARWIN_DUMP_DIR"):
    env.pop(key, None)
os.umask(0o077)
started=time.monotonic()
pending_keys=[(float(a.split(":",1)[0]), a.split(":",1)[1]) for a in filter(None, os.environ.get("BANC_TOUCHES","").split(";"))]
free_start=None
seen=set()
with (run/"host.log").open("w",buffering=1) as host_log, (run/"game-markers.log").open("w",buffering=1) as game_log, (run/"game.log").open("w",buffering=1) as full_game_log:
    host_fd=os.open(host_stream,os.O_RDWR|os.O_NONBLOCK)
    game_fd=os.open(game_stream,os.O_RDWR|os.O_NONBLOCK)
    process=subprocess.Popen(command, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, start_new_session=True, cwd=run)
    print(f"pid={process.pid}",flush=True)
    try:
        with selectors.DefaultSelector() as sel:
            for fd, typ in ((host_fd,"host"),(game_fd,"game"),(process.stderr,"host-pre")):
                sel.register(fd,selectors.EVENT_READ,typ)
            partial={key:b"" for key in ("host","host-pre","game")}
            while True:
                for key,_ in sel.select(0.25):
                    items=os.read(key.fd,65536)
                    if not items:
                        sel.unregister(key.fileobj)
                        continue
                    lines=(partial[key.data]+items).split(b"\n")
                    partial[key.data]=lines.pop()[-65536:]
                    for raw in lines:
                        line=raw.decode(errors="replace")
                        if (code and code in line) or re.search(r"(?i)AUTH_PASSWORD|epicuserid|epicusername|Bearer ",line):
                            continue
                        if key.data=="game":
                            full_game_log.write(line+"\n")
                        if key.data!="game":
                            host_log.write(line+"\n")
                            continue
                        if match:=re.search(r"LoadMap: ([A-Za-z0-9_]+)",line):
                            stage="freeplay" if "gametags=freeplay" in line.lower() else "map"
                            if stage=="freeplay" and free_start is None:
                                free_start=time.monotonic()
                            game_log.write(f"{time.monotonic()-started:.3f} {stage} {match[1]}\n")
                            print(stage,match[1],flush=True)
                        for marker, label in (
                            ("Startup_CreateViewport","viewport"),
                            ("Sending Eos login request","eos_request"),
                            ("EOS_Success","eos_success"),
                            ("EOS_Auth_ExchangeCodeNotFound","eos_expired"),
                            ("LauncherCheck module","launcher_check"),
                            ("EAC: Beginning protected session","eac_session")):
                            if marker in line and label not in seen:
                                seen.add(label)
                                game_log.write(f"{time.monotonic()-started:.3f} {label}\n")
                if free_start is None and (run/"freeplay-confirmed").exists():
                    free_start=time.monotonic()
                if process.poll() is not None:
                    break
                # 16 nov. : BANC_TOUCHES="t:codes;..." écrit des touches (hex, séparées par ,) dans run/keys à t secondes.
                for spec in list(pending_keys):
                    t_at, codes = spec
                    if time.monotonic()-started >= t_at and not (run/"keys").exists():
                        (run/"keys").write_text("\n".join(codes.split(","))+"\n")
                        pending_keys.remove(spec)
                if time.monotonic()-started >= duration:
                    print("durée atteinte",flush=True)
                    break
                if time.monotonic()-started >= 900:
                    print("Délai de mesure atteint",flush=True)
                    break
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=8)
        os.close(host_fd)
        os.close(game_fd)
        (home/".obelisk-epic-args").unlink(missing_ok=True)
        q.collect_guest_markers(home, summary := {})
        (run/"status.json").write_text(json.dumps({**summary,"status":process.returncode,"freeplay_seconds":
            round(time.monotonic()-free_start,2) if free_start is not None else 0})+"\n")
