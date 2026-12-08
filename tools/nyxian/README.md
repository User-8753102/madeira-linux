# Build Madeira on iPhone or iPad with Nyxian

[Nyxian](https://github.com/ProjectNyxian/Nyxian) (release 0.11.4, AGPL-3.0) compiles
Swift, C and Objective-C and links on the device, then exports an IPA. It cannot read an
Xcode project or run Xcode's Mac-only tools (Metal compiler, asset catalog compiler,
string catalog compiler), and it cannot build Madeira's native layer (LLVM, FEX, Wine,
DXMT, FFmpeg, Rust pairing).

`make-kit.py` bridges that. After a normal Xcode build on the CI Mac, it reads the exact
compile and link commands from `dist/xcodebuild.log` and writes a Nyxian project:

| Folder | What it holds | Edited on the device? |
| --- | --- | --- |
| `src/` | the Madeira app target's Swift, ObjC, C, C++ sources and headers | yes |
| `derived/` | sources and headers Xcode generated (asset symbols etc.) | no |
| `Libraries/` | the prebuilt static libraries and frameworks the app links | no |
| `Resources/` | the built `Madeira.app` without its executable: Assets.car, metallibs, strings, app extensions, Wine runtime files | no |
| `Config/Project.plist` | Nyxian's compiler, Swift and linker flags, and Info.plist | rarely |

`NYXIAN-KIT-REPORT.txt` lists every flag that was dropped or changed.

## Making the kit

Actions, then **Build IPA**, then **Run workflow**, then tick **Also make the Nyxian kit**.
The run uploads `Madeira-Nyxian` (the zip) and `Madeira-Nyxian-report`.

## Known limits

- Changes to the native layer, the `.metal` shaders, `Assets.xcassets`, `Localizable.xcstrings`,
  the app extensions or `Info.plist` still need a new kit, because their outputs are prebuilt.
- Nyxian uses one set of C flags for every C/ObjC/C++ file. Files that Xcode built
  differently are listed in the report.
- Nyxian's Export does not carry Apple entitlements (JIT, increased memory limit).
  `Config/AppleEntitlements.plist` has them, for a signer that accepts an entitlements file.
