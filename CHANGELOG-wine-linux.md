# Wine Linux changelog (madeira-linux)

## 0.2.183-eac (5 Dec 2026)

Tested on iPhone 18 Pro Max (iOS 27.2) with Rocket League and Easy Anti-Cheat, unmodified, in Linux mode, on a fresh
Linux prefix: menu in about 62 to 70 s, 120 FPS stable in the menu (peaks around 300 without the performance overlay),
60 FPS in Free Play. Not tested on other iPhones with this build.

The IPA was rebuilt on 8 Dec 2026 without the builder's personal build paths (home folder, volume name); same code.

### Wine Linux
- **Voile v26.3.0-26.** The runtime pin moves to Zagrios's v26.3.0-26. Madeira now keeps the release's own Linux Wine
  (`linux/wine`) and uses it as `/opt/wine`: it has the 32-bit Windows DLLs, so 32-bit programs start (WoW64), and its
  Neptune client matches the runtime's guest DLLs. `linux/guest` is mounted as `/opt/obelisk`.
- **Update the runtime in place.** Settings › Runtimes › Wine Linux shows "Update to Voile …" when the installed runtime
  is not the one this build works with. The new runtime is unpacked next to the old one, which is replaced only once the
  new one is complete. Game prefixes are kept. After the update, use Reset Linux prefix in the game's details.
- **SideStore installs** (MrBouza, #1): the guest files hold no symbolic links any more; a re-signer used to turn
  `wine/bin/wine` into a text file and every Wine Linux game stopped before its first window.

### Engine (Obelisk on voile-lkd)
- FEX moves to Zagrios's `2a17283` (FEXCore merged with FEX-Emu main, FS/GS selectors in 64-bit mode, spill slots freed
  at a system call), with the iOS JIT arena, recycling, single-process mode and slices carried over.
- voile-lkd moves to `6748f96`: up to 1,048,576 mappings per process, cheaper `getrusage(RUSAGE_THREAD)`, System V
  semaphores, exit hooks at a group exit, an ntsync fix, `int $0x80 set_thread_area` for Wine's WoW64, RF in fault
  frames.
- iOS fixes: LKD made shared records and eventfd regions with `shm_open`, which the app sandbox refuses: they are now an
  unlinked file in the app's temporary folder (this is what broke WoW64). RAM budget and path cache kept.
- Neptune render server `265be8af` (a queue wait is woken by its Signal instead of polling; a fence may wait more than
  30 s before device lost), DXMT `dxgi.maxFrameLatency`, Metal shader cache path, fullscreen size.
- The iOS display server handles `WINDOW_FULLSCREEN`.

### Madeira
- Touch controls: on-screen steering wheel drawn as one piece; slide a finger between controller buttons
  (`env.MADEIRA_PAD_SLIDE = 0` turns it off); optional four-finger gesture for the game menu.
- Performance overlay: donated memory, swap and total memory in Wine Linux sessions.
- Steam Big Picture menu beside + (0.2.182).
- 0.2.183 measurement build: Wine Linux metrics CSV at 1 Hz and a memory guard (Settings › Runtimes › Wine Linux).

### Sources
Every binary of this release can be rebuilt from public upstream commits and the patches in `obelisk/`
(see `obelisk/SOURCES.md`).
