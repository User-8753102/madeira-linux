# Obelisk iOS: full source

Every source file, build script and patch of the Obelisk iOS work (from the private obelisk-ios
repository, commit f94b883, 29 Nov 2026): the ObeliskHello app and its engine, the FexHello and probe
apps, the LKD swap/slots work (`slots/`), the patch series (`patches/`, `voile-patches/`), the Mac
bench and device tools (`tools/`). Design notes, measurements and device logs are not included.

Local paths, signing team IDs and temporary directories were replaced by placeholders
(`/path/to/`, `DEVELOPMENT_TEAM: ""`, `$SNAP_DIR`). Licence: GPL-3.0-only for Obelisk's own code
(see `THIRD-PARTY-NOTICES.md` for the code it derives from).

The exact inputs of the 0.2.180-eac binaries are listed in `../SOURCES.md`; the consolidated
patches there (`../patches/`) equal the cumulative effect of the series kept here.
`../build/ios.cross` is the Meson cross file used for Neptune and DXMT.
