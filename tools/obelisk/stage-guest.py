#!/usr/bin/env python3
"""Stage an existing local Obelisk iOS guest runtime, without accounts/prefixes."""
import argparse
import hashlib
from pathlib import Path
import shutil

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--source", type=Path, required=True)
args = parser.parse_args()
root = Path(__file__).resolve().parents[2]
dest = root / "app/Madeira/obelisk-guestfiles"
source = args.source.resolve()
names = ["dash", "true", "uname", "cat", "libc.so.6", "ld-linux-x86-64.so.2",
         "libm.so.6", "libgcc_s.so.1", "libfreetype.so.6", "libz.so.1",
         "libbz2.so.1.0", "libpng16.so.16", "libbrotlidec.so.1", "libbrotlicommon.so.1",
         "wine", "PROVENANCE.txt"]
for name in names:
    if not (source / name).exists():
        parser.error(f"Missing guest input: {name}")
for name in ("bin/wine", "bin/wineserver", "lib/wine/x86_64-unix/ntdll.so"):
    if not (source / "wine" / name).is_file():
        parser.error(f"Missing Wine input: {name}")
stage = dest.with_name(dest.name + ".stage")
if stage.exists():
    shutil.rmtree(stage)
stage.mkdir()
for name in names:
    path = source / name
    if path.is_dir():
        shutil.copytree(path, stage / name, symlinks=True)
    else:
        shutil.copy2(path, stage / name, follow_symlinks=True)
digest = hashlib.sha256()
for path in sorted(stage.rglob("*")):
    digest.update(str(path.relative_to(stage)).encode() + b"\0")
    if path.is_symlink():
        target = path.readlink()
        if target.is_absolute() or not path.resolve().is_relative_to(stage.resolve()):
            raise SystemExit(f"Guest symlink leaves the runtime: {path.relative_to(stage)}")
        digest.update(str(target).encode())
    elif path.is_file():
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
(stage / "runtime-id.txt").write_text(digest.hexdigest() + "\n")
if dest.exists():
    shutil.rmtree(dest)
stage.rename(dest)
print(f"Staged Linux runtime {digest.hexdigest()} into {dest}")
