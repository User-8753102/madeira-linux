#!/usr/bin/env python3
"""Turn a finished Xcode build of Madeira into a Nyxian project ("kit").

Nyxian (github.com/ProjectNyxian/Nyxian, AGPL-3.0 release 0.11.4) compiles
Swift, C and Objective-C and links on an iPhone or iPad. It cannot read an
Xcode project, and it cannot run Xcode's closed tools (actool, metal,
xcstringstool). This script reads the commands Xcode ran and writes:

  Madeira-Nyxian/
    Config/Project.plist       Nyxian project settings (flags, Info.plist)
    Config/Entitlements.plist  Nyxian's own entitlement set (defaults)
    Config/AppleEntitlements.plist  Madeira's real entitlements (for re-signing)
    src/...                    the app target's own sources + headers (editable)
    derived/...                Xcode-generated sources/headers
    Libraries/...              prebuilt static libraries and frameworks
    Resources/...              the built Madeira.app minus its executable:
                               Assets.car, metallibs, strings, PlugIns,
                               Frameworks, Wine runtime files
    NYXIAN-KIT-REPORT.txt      everything that was dropped or guessed

Nyxian copies Resources/ as the .app bundle, compiles every .swift/.c/.m/.mm/
.cpp outside Resources/ and Config/, and links with ld64.lld.

Usage: make-kit.py --root REPO --derived DERIVED --log XCODEBUILD_LOG
                   --app BUILT_APP --out OUTDIR [--target Madeira]
"""
import argparse
import os
import plistlib
import re
import shlex
import shutil
import sys

HEADER_EXTS = {".h", ".hh", ".hpp", ".hxx", ".inc", ".inl", ".def", ".ipp",
               ".tcc", ".modulemap", ".pch", ".gen"}
SOURCE_EXTS = {".swift", ".c", ".cc", ".cpp", ".cxx", ".m", ".mm"}
NEVER_COPY_EXTS = {".o", ".a", ".dylib", ".hmap", ".swiftmodule", ".d", ".dia",
                   ".resp", ".plist", ".json", ".txt", ".png", ".car"}

report = []


def note(msg):
    report.append(msg)


class Mapper:
    """Maps Mac build paths to paths inside the kit, copying files as needed."""

    def __init__(self, root, derived, out, sdk):
        self.root = os.path.realpath(root)
        self.derived = os.path.realpath(derived)
        self.out = out
        self.sdk = os.path.realpath(sdk) if sdk else None
        self.copied_dirs = set()
        self.copied_files = set()

    def kit_rel(self, path):
        """Return the kit-relative location of a Mac path, or None."""
        p = os.path.realpath(path)
        if p == self.derived or p.startswith(self.derived + os.sep):
            return os.path.join("derived", os.path.relpath(p, self.derived))
        if p == self.root or p.startswith(self.root + os.sep):
            return os.path.join("src", os.path.relpath(p, self.root))
        return None

    def flag_path(self, path):
        """Path as written in Nyxian flags ($(SRCROOT)/... or $(SDKROOT)/...)."""
        if self.sdk:
            p = os.path.realpath(path)
            if p == self.sdk or p.startswith(self.sdk + os.sep):
                return "$(SDKROOT)" + p[len(self.sdk):]
        rel = self.kit_rel(path)
        if rel is None:
            return None
        return "$(SRCROOT)/" + rel

    def copy_file(self, path, rel=None):
        rel = rel or self.kit_rel(path)
        if rel is None or rel in self.copied_files:
            return rel
        dst = os.path.join(self.out, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy2(path, dst)
        self.copied_files.add(rel)
        return rel

    def copy_headers(self, directory):
        """Copy header-like files under directory (recursively) into the kit."""
        d = os.path.realpath(directory)
        if d in self.copied_dirs or not os.path.isdir(d):
            return
        self.copied_dirs.add(d)
        if self.kit_rel(d) is None:
            return
        count = 0
        for dirpath, dirnames, filenames in os.walk(d):
            dirnames[:] = [n for n in dirnames
                           if not n.startswith(".") and not n.endswith((".app", ".xcodeproj", ".dSYM"))]
            for name in filenames:
                ext = os.path.splitext(name)[1].lower()
                if ext in SOURCE_EXTS or ext in NEVER_COPY_EXTS:
                    continue
                if ext not in HEADER_EXTS and ext != "":
                    continue
                full = os.path.join(dirpath, name)
                if ext == "" and ("/include/" not in full or os.path.getsize(full) > 512 * 1024
                                  or os.access(full, os.X_OK)):
                    continue  # extensionless C++ headers under include/ only, not binaries
                self.copy_file(full)
                count += 1
        note(f"headers: copied {count} files from {d}")


def read_log_blocks(log_path):
    """Yield (title, command) for each build step in an xcodebuild log."""
    with open(log_path, errors="replace") as f:
        lines = f.read().splitlines()
    i = 0
    while i < len(lines):
        line = lines[i]
        if line and not line.startswith(" ") and "(in target '" in line:
            title = line
            j = i + 1
            cmd = None
            while j < len(lines) and lines[j].startswith("    "):
                text = lines[j].strip()
                if text.startswith("builtin-SwiftDriver"):
                    cmd = text
                elif not text.startswith(("cd ", "export ", "builtin-", "/usr/bin/touch", "write-file")):
                    cmd = text
                j += 1
            if cmd:
                yield title, cmd
            i = j
        else:
            i += 1


def target_of(title):
    m = re.search(r"\(in target '([^']+)'", title)
    return m.group(1) if m else None


def expand_args(args, depth=0):
    """Expand @response-file arguments (Xcode writes -common-args.resp files)."""
    out = []
    for a in args:
        if a.startswith("@") and depth < 4:
            path = a[1:]
            if os.path.isfile(path) and not path.endswith((".SwiftFileList", ".LinkFileList")):
                with open(path, errors="replace") as f:
                    out.extend(expand_args(shlex.split(f.read()), depth + 1))
                continue
        out.append(a)
    return out


def split_joined(args, i, flag):
    """Handle both '-Ifoo' and '-I foo'. Returns (value, next_index)."""
    a = args[i]
    if a == flag:
        return (args[i + 1] if i + 1 < len(args) else None), i + 2
    return a[len(flag):], i + 1


def handle_search_dir(mapper, flag, value, out_flags, what):
    if value.endswith(".hmap"):
        note(f"{what}: dropped header map {value} (replaced by plain -I dirs)")
        return
    fp = mapper.flag_path(value)
    if fp is None:
        note(f"{what}: dropped {flag} {value} (outside repo/DerivedData/SDK)")
        return
    if fp.startswith("$(SRCROOT)"):
        mapper.copy_headers(value)
    item = f"{flag}{fp}"
    if item not in out_flags:
        out_flags.append(item)


# ---------- Swift ----------

SWIFT_KEEP_WITH_VALUE = {"-swift-version", "-enable-upcoming-feature", "-enable-experimental-feature",
                         "-default-isolation", "-strict-concurrency", "-language-mode"}
SWIFT_KEEP_SINGLE = {"-Onone", "-O", "-Osize", "-enable-bare-slash-regex", "-warn-concurrency",
                     "-enable-actor-data-race-checks", "-application-extension"}


def parse_swift(cmd, mapper):
    args = expand_args(shlex.split(cmd))
    if "--" in args:
        args = args[args.index("--") + 1:]
    flags, sources = [], []
    i = 1
    while i < len(args):
        a = args[i]
        if a.startswith("@") and a.endswith(".SwiftFileList"):
            with open(a[1:], errors="replace") as f:
                sources.extend(l.strip().strip('"') for l in f if l.strip())
            i += 1
        elif a.endswith(".swift") and not a.startswith("-"):
            sources.append(a)
            i += 1
        elif a == "-D" or (a.startswith("-D") and len(a) > 2):
            v, i = split_joined(args, i, "-D")
            flags += ["-D", v]
        elif a == "-I" or (a.startswith("-I") and len(a) > 2):
            v, i = split_joined(args, i, "-I")
            tmp = []
            handle_search_dir(mapper, "-I", v, tmp, "swift")
            for t in tmp:
                flags += ["-I", t[2:]]
        elif a == "-F" or (a.startswith("-F") and len(a) > 2 and not a.startswith("-Fsystem")):
            v, i = split_joined(args, i, "-F")
            fp = mapper.flag_path(v)
            if fp:
                flags += ["-F", fp]
            else:
                note(f"swift: dropped -F {v}")
        elif a == "-import-objc-header":
            v = args[i + 1]
            fp = mapper.flag_path(v)
            if fp:
                mapper.copy_file(v)
                mapper.copy_headers(os.path.dirname(v))
                flags += ["-import-objc-header", fp]
            else:
                note(f"swift: bridging header outside the kit: {v}")
            i += 2
        elif a == "-Xcc":
            v = args[i + 1]
            i += 2
            if v in ("-I", "-iquote", "-isystem", "-F") and i + 1 < len(args) and args[i] == "-Xcc":
                v = v + args[i + 1]
                i += 2
            m = re.match(r"^(-I|-iquote|-isystem|-F)(.+)$", v)
            if m:
                tmp = []
                handle_search_dir(mapper, m.group(1), m.group(2), tmp, "swift -Xcc")
                for t in tmp:
                    flags += ["-Xcc", t]
            elif v.startswith("-D"):
                flags += ["-Xcc", v]
            elif v in ("-ivfsoverlay", "-working-directory", "-include") and i + 1 < len(args) and args[i] == "-Xcc":
                note(f"swift: dropped -Xcc {v} {args[i + 1]}")
                i += 2
            elif v.startswith(("-ivfsoverlay", "-working-directory", "-fmodule-map-file")):
                note(f"swift: dropped -Xcc {v}")
            else:
                note(f"swift: dropped -Xcc {v} (not needed or unknown)")
        elif a in SWIFT_KEEP_WITH_VALUE:
            flags += [a, args[i + 1]]
            i += 2
        elif a.startswith("-strict-concurrency=") or a.startswith("-default-isolation="):
            flags.append(a)
            i += 1
        elif a in SWIFT_KEEP_SINGLE:
            flags.append(a)
            i += 1
        else:
            i += 1
    return flags, sources


# ---------- clang compile ----------

CLANG_VALUE_FLAGS_KEEP = {"-include"}
CLANG_SINGLE_KEEP_PREFIX = ("-fobjc-arc", "-fobjc-weak", "-fblocks", "-fmodules", "-fno-objc-arc",
                            "-fno-exceptions", "-fexceptions", "-fno-rtti", "-fcxx-exceptions",
                            "-funsigned-char", "-fno-strict-aliasing", "-fvisibility=",
                            "-fno-common", "-fwrapv", "-ffp-contract=", "-fno-math-errno")
CLANG_DROP_VALUE = {"-target", "-isysroot", "-o", "-x", "-MF", "-MT", "-MQ", "-arch",
                    "--serialize-diagnostics", "-ivfsoverlay", "-index-store-path",
                    "-fmodules-cache-path", "-index-unit-output-path", "-Xclang"}


def parse_clang(cmd, mapper):
    args = expand_args(shlex.split(cmd))
    lang, src = None, None
    flags = []
    i = 1
    while i < len(args):
        a = args[i]
        if a == "-x":
            lang = args[i + 1]
            i += 2
        elif a == "-c":
            src = args[i + 1]
            i += 2
        elif a in CLANG_DROP_VALUE:
            i += 2
        elif re.match(r"^-(I|iquote|isystem|F)", a) and not a.startswith("-isysroot"):
            m = re.match(r"^(-I|-iquote|-isystem|-F)(.*)$", a)
            flag = m.group(1)
            if m.group(2):
                v, i = m.group(2), i + 1
            else:
                v, i = args[i + 1], i + 2
            handle_search_dir(mapper, flag, v, flags, "clang")
        elif a.startswith("-D") or a.startswith("-U"):
            if a in ("-D", "-U"):
                flags.append(a + args[i + 1])
                i += 2
            else:
                flags.append(a)
                i += 1
        elif a in CLANG_VALUE_FLAGS_KEEP:
            v = args[i + 1]
            fp = mapper.flag_path(v)
            if fp:
                mapper.copy_file(v)
                flags += [a, fp]
            else:
                note(f"clang: dropped {a} {v}")
            i += 2
        elif a.startswith("-std="):
            flags.append(a)
            i += 1
        elif a.startswith(CLANG_SINGLE_KEEP_PREFIX):
            flags.append(a)
            i += 1
        else:
            i += 1
    return lang, src, flags


# ---------- link ----------

LD_DROP_WITH_VALUE = {"-dependency_info", "-object_path_lto", "-add_ast_path", "-final_output",
                      "-debug_variant", "-filelist", "-o", "-arch", "-target", "-isysroot",
                      "-platform_version", "-syslibroot", "-index-store-path", "-objc_abi_version"}
LD_DROP_SINGLE = {"-no_adhoc_codesign", "-no_deduplicate", "-reproducible", "-fobjc-link-runtime", "-fobjc-arc",
                  "-fprofile-instr-generate", "-nostdlib", "-dynamic", "-g", "-Onone"}


def parse_link(cmd, mapper, out):
    args = expand_args(shlex.split(cmd))
    # Unwrap -Xlinker X and -Wl,a,b
    flat = []
    i = 1
    while i < len(args):
        a = args[i]
        if a == "-Xlinker":
            flat.append(("ld", args[i + 1]))
            i += 2
        elif a.startswith("-Wl,"):
            for part in a[4:].split(","):
                flat.append(("ld", part))
            i += 1
        else:
            flat.append(("drv", a))
            i += 1

    libdirs, fwdirs = [], []
    for idx, (kind, a) in enumerate(flat):
        if a.startswith("-L") and len(a) > 2:
            libdirs.append(a[2:])
        elif a == "-L" and idx + 1 < len(flat):
            libdirs.append(flat[idx + 1][1])
        elif a.startswith("-F") and len(a) > 2:
            fwdirs.append(a[2:])
        elif a == "-F" and idx + 1 < len(flat):
            fwdirs.append(flat[idx + 1][1])

    ld = []
    libs_dir = os.path.join(out, "Libraries")
    fw_dir = os.path.join(libs_dir, "Frameworks")
    added_fw_search = False

    def copy_lib(path):
        os.makedirs(libs_dir, exist_ok=True)
        name = os.path.basename(path)
        dst = os.path.join(libs_dir, name)
        if not os.path.exists(dst):
            shutil.copy2(path, dst)
        return "$(SRCROOT)/Libraries/" + name

    i = 0
    while i < len(flat):
        kind, a = flat[i]
        nxt = flat[i + 1][1] if i + 1 < len(flat) else None
        if a in LD_DROP_WITH_VALUE:
            i += 2
            continue
        if a in LD_DROP_SINGLE or a.startswith(("-mios", "-miphoneos", "-O", "-std=", "-stdlib=")):
            i += 1
            continue
        if a in ("-L", "-F"):
            i += 2
            continue
        if a.startswith(("-L", "-F")):
            i += 1
            continue
        if a.startswith("-l") and len(a) > 2:
            name = a[2:]
            found = None
            for d in libdirs:
                cand = os.path.join(d, f"lib{name}.a")
                if os.path.isfile(cand) and mapper.kit_rel(cand) is not None:
                    found = cand
                    break
            if found:
                ld.append(copy_lib(found))
            elif name.startswith("swift"):
                note(f"link: dropped {a} (Nyxian links the Swift runtime itself)")
            else:
                ld.append(a)
            i += 1
            continue
        if a in ("-framework", "-weak_framework") and nxt:
            found = None
            for d in fwdirs:
                cand = os.path.join(d, nxt + ".framework")
                if os.path.isdir(cand) and mapper.kit_rel(cand) is not None:
                    found = cand
                    break
            if found:
                dst = os.path.join(fw_dir, nxt + ".framework")
                if not os.path.exists(dst):
                    shutil.copytree(found, dst, symlinks=True)
                if not added_fw_search:
                    ld.insert(0, "-F$(SRCROOT)/Libraries/Frameworks")
                    added_fw_search = True
            ld += [a, nxt]
            i += 2
            continue
        if not a.startswith("-") and os.path.splitext(a)[1] in (".a", ".o", ".tbd", ".dylib"):
            if os.path.isfile(a) and mapper.kit_rel(a) is not None:
                if a.endswith(".o"):
                    note(f"link: dropped object {a} (target objects are rebuilt on the device)")
                else:
                    ld.append(copy_lib(a))
            else:
                note(f"link: dropped input {a}")
            i += 1
            continue
        if a in ("-rpath", "-sectcreate", "-exported_symbols_list", "-u", "-stack_size",
                 "-pagezero_size", "-segprot", "-alias", "-sectalign", "-image_base",
                 "-reexport_library", "-force_load", "-needed_library"):
            # value-carrying linker options; -sectcreate takes 3 values, -segprot 3, -alias 2, -sectalign 3
            n = {"-sectcreate": 3, "-segprot": 3, "-alias": 2, "-sectalign": 3}.get(a, 1)
            vals = [flat[i + k][1] for k in range(1, n + 1) if i + k < len(flat)]
            mapped = []
            for v in vals:
                if os.path.isabs(v) and os.path.exists(v):
                    if mapper.kit_rel(v) is not None and os.path.isfile(v):
                        if v.endswith(".a"):
                            mapped.append(copy_lib(v))
                        else:
                            rel = mapper.copy_file(v)
                            mapped.append("$(SRCROOT)/" + rel)
                    else:
                        mapped.append(v)
                        note(f"link: {a} uses a Mac path {v}; fix by hand")
                else:
                    mapped.append(v)
            ld += [a] + mapped
            i += 1 + n
            continue
        if a in ("-dead_strip", "-ObjC", "-all_load", "-export_dynamic", "-bind_at_load"):
            if a not in ld:
                ld.append(a)
            i += 1
            continue
        if kind == "ld":
            ld.append(a)
            note(f"link: kept linker flag {a} (check that ld64.lld accepts it)")
        elif a.startswith("-"):
            note(f"link: dropped driver flag {a}")
        i += 1
    return ld


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True)
    ap.add_argument("--derived", required=True)
    ap.add_argument("--log", required=True)
    ap.add_argument("--app", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--target", default="Madeira")
    ap.add_argument("--sdk", default=os.environ.get("SDKROOT_IPHONEOS", ""))
    ap.add_argument("--entitlements", default="")
    ap.add_argument("--deployment-target", default="18.0")
    opt = ap.parse_args()

    out = os.path.abspath(opt.out)
    if os.path.exists(out):
        shutil.rmtree(out)
    os.makedirs(os.path.join(out, "Config"))
    mapper = Mapper(opt.root, opt.derived, out, opt.sdk)

    swift_flags, swift_sources = [], []
    clang_flags_by_lang = {}
    clang_sources = []
    per_file_flags = {}
    link_cmd = None
    for title, cmd in read_log_blocks(opt.log):
        if target_of(title) != opt.target:
            continue
        step = title.split(" ", 1)[0]
        if step == "SwiftDriver" and "swiftc" in cmd and not swift_flags:
            swift_flags, swift_sources = parse_swift(cmd, mapper)
        elif step == "CompileC":
            lang, src, flags = parse_clang(cmd, mapper)
            if src:
                clang_sources.append(src)
                clang_flags_by_lang.setdefault(lang, []).append(flags)
                per_file_flags[src] = flags
        elif step == "Ld" and " -o " in cmd and "/Madeira.app/" in cmd:
            link_cmd = cmd

    if not swift_sources and not clang_sources:
        sys.exit("make-kit: found no compile steps for target %r in %s" % (opt.target, opt.log))

    # Sources
    for s in swift_sources + clang_sources:
        if mapper.kit_rel(s) is None:
            note(f"source outside repo/DerivedData skipped: {s}")
            continue
        mapper.copy_file(s)
        mapper.copy_headers(os.path.dirname(s))

    # Clang flags: Nyxian has one flag list for every C/ObjC/C++ file.
    all_lists = [f for lists in clang_flags_by_lang.values() for f in lists]
    common = []
    if all_lists:
        common = [f for f in all_lists[0] if all(f in l for l in all_lists[1:])]
    union = []
    for l in all_lists:
        for f in l:
            if f not in union:
                union.append(f)
    clang_flags = []
    for f in union:
        if f.startswith("-std="):
            continue  # cannot be shared between C and C++; see report
        if f == "-fno-objc-arc":
            continue
        clang_flags.append(f)
    stds = sorted({f for f in union if f.startswith("-std=")})
    if stds:
        note("clang: -std flags not shared across languages, left to Nyxian defaults: " + " ".join(stds))
    arc_off = [s for s, fl in per_file_flags.items() if "-fno-objc-arc" in fl]
    if arc_off:
        note("clang: these files were built WITHOUT ARC in Xcode but Nyxian uses one flag set: " + ", ".join(arc_off))
    only_some = [f for f in union if f not in common and not f.startswith(("-I", "-iquote", "-isystem", "-F"))]
    if only_some:
        note("clang: flags used by only some files, now applied to all: " + " ".join(only_some))
    # every directory holding a target source or header is an include dir (replaces header maps)
    for s in swift_sources + clang_sources:
        rel = mapper.kit_rel(os.path.dirname(s))
        if rel:
            item = "-I$(SRCROOT)/" + rel
            if item not in clang_flags:
                clang_flags.append(item)
    if "-fobjc-arc" not in clang_flags and any(l in ("objective-c", "objective-c++") for l in clang_flags_by_lang):
        clang_flags.append("-fobjc-arc")

    # Drop search dirs that ended up empty in the kit (Mac-only product dirs).
    def kit_dir_exists(flagval):
        if not flagval.startswith("$(SRCROOT)/"):
            return True
        return os.path.isdir(os.path.join(out, flagval[len("$(SRCROOT)/"):]))
    clang_flags = [f for f in clang_flags
                   if not (re.match(r"^-(I|iquote|isystem|F)\$\(SRCROOT\)", f)
                           and not kit_dir_exists(re.sub(r"^-(I|iquote|isystem|F)", "", f)))]
    cleaned = []
    j = 0
    while j < len(swift_flags):
        if swift_flags[j] in ("-I", "-F") and j + 1 < len(swift_flags) and not kit_dir_exists(swift_flags[j + 1]):
            note(f"swift: dropped empty search dir {swift_flags[j + 1]}")
            j += 2
            continue
        cleaned.append(swift_flags[j])
        j += 1
    swift_flags = cleaned

    # Swift also needs the same include dirs for the bridging header's imports.
    for f in clang_flags:
        if f.startswith("-I") and f[2:] not in swift_flags:
            swift_flags += ["-Xcc", f]

    # Link
    linker_flags = parse_link(link_cmd, mapper, out) if link_cmd else []
    if not link_cmd:
        note("link: no Ld step found for the app; linker flags are empty")
    if os.path.isdir(os.path.join(out, "Libraries", "Frameworks")):
        swift_flags += ["-F", "$(SRCROOT)/Libraries/Frameworks"]
        clang_flags.append("-F$(SRCROOT)/Libraries/Frameworks")

    # Resources = built app minus the main executable and its signature
    res = os.path.join(out, "Resources")
    shutil.copytree(opt.app, res, symlinks=True)
    for junk in ("Madeira", "_CodeSignature", "embedded.mobileprovision", "Madeira.debug.dylib", "__preview.dylib"):
        p = os.path.join(res, junk)
        if os.path.isdir(p):
            shutil.rmtree(p)
        elif os.path.exists(p):
            os.remove(p)
    with open(os.path.join(opt.app, "Info.plist"), "rb") as f:
        info = plistlib.load(f)
    os.remove(os.path.join(res, "Info.plist"))
    info["CFBundleExecutable"] = "$(NXExecutable)"
    info["CFBundleIdentifier"] = "$(NXBundleIdentifier)"
    info["MinimumOSVersion"] = "$(NXDeploymentTarget)"
    with open(os.path.join(opt.app, "Info.plist"), "rb") as f:
        bundle_id = plistlib.load(f).get("CFBundleIdentifier", "com.example.madeira")

    project = {
        "NXProjectFormat": "NXAvixR2",
        "NXProjectScheme": "Application",
        "NXExecutable": opt.target,
        "NXDisplayName": opt.target,
        "NXOrganizationPrefix": "",
        "NXBundleIdentifier": bundle_id,
        "NXDeploymentTarget": opt.deployment_target,
        "NXBundleVersion": str(info.get("CFBundleVersion", "1")),
        "NXBundleShortVersion": str(info.get("CFBundleShortVersionString", "1.0")),
        "NXBundleInfo": info,
        "NXOutputPath": "$(CACHEROOT)/Payload/$(NXDisplayName).app/$(NXExecutable)",
        "NXClangFlags": clang_flags,
        "NXSwiftFlags": swift_flags,
        "NXLinkerFlags": linker_flags,
        "NXSignMachOWithNyxianEntitlements": True,
    }
    # Nyxian's own defaults for a new app project (NXCodeTemplate.m, 0.11.4) go first.
    project["NXClangFlags"] = ["-target", "arm64-apple-ios$(NXDeploymentTarget)", "-isysroot", "$(SDKROOT)",
                               "-resource-dir", "$(BSROOT)/Include", "-L$(BSROOT)/lib", "-lclang_rt.ios",
                               "-fmodules", "-framework", "Foundation", "-framework", "UIKit"] + clang_flags
    project["NXSwiftFlags"] = ["-target", "arm64-apple-ios$(NXDeploymentTarget)", "-Xllvm", "-aarch64-use-tbi",
                               "-Xfrontend", "-enable-objc-interop", "-sdk", "$(SDKROOT)",
                               "-resource-dir", "$(BSROOT)/swift", "-module-cache-path", "$(BSROOT)/ModuleCache",
                               "-parse-as-library"] + swift_flags
    with open(os.path.join(out, "Config", "Entitlements.plist"), "wb") as f:
        plistlib.dump({}, f)  # Nyxian-internal (NXT2) entitlements: none needed for Export
    with open(os.path.join(out, "Config", "Project.plist"), "wb") as f:
        plistlib.dump(project, f)
    if opt.entitlements and os.path.isfile(opt.entitlements):
        shutil.copy2(opt.entitlements, os.path.join(out, "Config", "AppleEntitlements.plist"))

    with open(os.path.join(out, "NYXIAN-KIT-REPORT.txt"), "w") as f:
        f.write(f"Swift sources: {len(swift_sources)}  C/ObjC/C++ sources: {len(clang_sources)}\n")
        f.write(f"Languages: {sorted(k for k in clang_flags_by_lang if k)}\n")
        f.write(f"Swift flags: {shlex.join(swift_flags)}\n\n")
        f.write(f"Clang flags: {shlex.join(clang_flags)}\n\n")
        f.write(f"Linker flags: {shlex.join(linker_flags)}\n\n")
        f.write("\n".join(report) + "\n")
    print(f"make-kit: {len(swift_sources)} Swift, {len(clang_sources)} C/ObjC files; report in NYXIAN-KIT-REPORT.txt")


if __name__ == "__main__":
    main()
