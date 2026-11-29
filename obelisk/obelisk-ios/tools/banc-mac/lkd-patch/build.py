# Remplace des objets de liblkd.a (Mac et iOS) par les sources de lkd-patch/src. Usage : build.py <base.a> <sortie.a> <mac|ios>
import shlex, subprocess, shutil, sys
from pathlib import Path
here = Path(__file__).resolve().parent
base, out, plat = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
tree = Path("/path/to/obelisk-hello-src/build") / f"lkd-{plat}"
tmp = here / f"obj-{plat}"; tmp.mkdir(exist_ok=True)
shutil.copyfile(base, out)
objs = []
for src in sorted((here/"src").rglob("*.c")):
    rel = src.relative_to(here/"src")
    target = f"CMakeFiles/lkd.dir/src/{rel}.o"
    cmd = subprocess.check_output(["ninja", "-C", str(tree), "-t", "commands", target], text=True).splitlines()[-1]
    args = shlex.split(cmd)
    obj = tmp / (rel.name + ".o")
    args[1:1] = ["-I", str(Path("/path/to/obelisk-hello-src/voile/lkd/src") / rel.parent)]
    for opt, val in {"-MT": obj, "-MF": tmp/(rel.name+".d"), "-o": obj, "-c": src}.items():
        args[args.index(opt) + 1] = str(val)
    subprocess.run(args, check=True)
    objs.append(str(obj))
subprocess.run(["ar", "-r", str(out), *objs], check=True)
subprocess.run(["ranlib", str(out)], check=True)
print("ok", out, len(objs))
