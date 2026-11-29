# Code et fichiers de tiers

| Élément | Source | Licence | Usage |
| --- | --- | --- | --- |
| Protocole JIT StikDebug (`brk #0xf00d`, x16) | StikDebug/StikJIT, INTEGRATION.md | voir le dépôt StikDebug | Réécrit dans `ios/JitProbe/Sources/jit_helpers.c` (J2.1). |
| Approche RX préparé par le débogueur + alias RW | Madeira, `app/Madeira/JITAllocator.c` (github.com/willfaust/Madeira, révision 8b52c181 lue le 7 novembre 2026) | GPL-3.0-or-later | Comparaison seulement, aucune ligne reprise. Notre arène reste `ios/FexHello/App/CodeArena.c` (ADR-0017). |
| `ios/ObeliskHello/App/JitFootprintProbe.c` (essai d’exemption Mach) | Madeira, `app/Madeira/JITAllocator.c`, révision 8b52c181 (github.com/willfaust/Madeira) | GPL-3.0-or-later | Variantes de construction et de propriété de l’entrée Mach, adaptées pour une sonde isolée. |
| Idée du swap sur fichier | Madeira (PortHole), réglages « swap-mb » | GPL-3.0-or-later | Idée citée, aucun code repris (ADR-0013). |
| dash 0.5.12-12, coreutils 9.7-3 (true, uname, cat), glibc 2.41-12+deb13u4, libgcc-s1 (gcc 14.2.0-19) | Paquets Debian du rootfs Linux d'Obelisk | GPL-2.0+ / GPL-3.0+ / LGPL-2.1+ | Copiés dans l'app ObeliskHello à la construction, pas dans le dépôt. Sources : sources.debian.org. |
| FEX, voile-lkd | github.com/Zagrios/FEX (fa0eef3), github.com/Zagrios/voile-lkd (9a210e6) | MIT (FEX) / GPL-3.0 (voile-lkd) | Patches privés, usage éducatif, non proposés en amont. Liés dans ObeliskHello, qui reste sous GPL-3.0. |
| Wine 11.0 (build Linux x86-64 d'Obelisk) | Environnement Linux d'Obelisk (`Voile/v26.3.0-24/linux/wine`) | LGPL-2.1-or-later | Copié dans l'app ObeliskHello à la construction, pas dans le dépôt. Sources : winehq.org et Zagrios. |
| `ios/ObeliskHello/App/Madeira/GuestDisplay.swift` | Madeira, `app/Madeira/GuestDisplay.swift`, révision 8b52c181 (github.com/willfaust/Madeira) | GPL-3.0-or-later | Repris tel quel, avec un en-tête d'origine. |
| `ios/ObeliskHello/App/Madeira/HardwareInput.swift` | Madeira, `app/Madeira/HardwareInput.swift`, révision 8b52c181 (github.com/willfaust/Madeira) | GPL-3.0-or-later | Adaptation de `HardwareKeyMap`, `PasteText.key(for:)` et du raccordement `GCKeyboard` aux codes Mac du protocole wsd. |
| `ios/ObeliskHello/App/WsdServer.m` (protocole, import des tampons, shader) | voile-lkd `wsd/wsd.m` et `wsd/wsd_protocol.h` (Zagrios, 9a210e6) | GPL-3.0 | Adapté pour UIKit ; l'en-tête du protocole est inclus depuis le checkout voile. |
| `ios/ObeliskHello/render/dxmt-ios-native.patch`, conversion Managed → Shared dans `src/winemetal/winemetal.h` | Madeira DXMT, willfaust/dxmt, d7ffd08 | GPL-3.0-or-later | Remappage conservé dans la compilation iOS du DXMT natif. |
| `ios/ObeliskHello/render/dxmt-ios-native.patch`, seuil de soumission dans `src/dxmt/dxmt_resource_initializer.cpp/.hpp` | Madeira DXMT, willfaust/dxmt, e874a15 | GPL-3.0-or-later | Seuil de 64 Mio adapté au chemin natif Zagrios. |
| `ios/ObeliskHello/render/dxmt-ios-native.patch`, staging dans `src/dxmt/dxmt_staging.cpp/.hpp` et `src/d3d11/d3d11_context_imm.cpp` | Madeira DXMT, willfaust/dxmt, 51e74fe | GPL-3.0-or-later | Budget partagé et attente de la fin GPU adaptés à l’allocateur Zagrios. |
| `ios/ObeliskHello/render/neptune-embedded.patch` | Zagrios/neptune, b1bddb5, `virglrenderer/vtest/vtest_server.c`, `vtest_server.h`, `src/mesa/util/anon_file.c` | GPL-3.0 pour le dépôt, notices MIT des fichiers Mesa et virglrenderer conservées | Entrée embarquée et fichiers anonymes dans le conteneur. |
| DLL invitées `d3d11.dll` et `dxgi.dll` (Neptune) | Voile v26.3.0-24, `linux/windows`, Neptune 1b949fd | GPL-3.0 pour Neptune | Copiées à côté de `triangle.exe` dans le bundle de rendu. |
| libepoxy 1.5.10 | GNOME, tarball amont vérifié SHA-256 | MIT | Lié statiquement à Neptune dans la cible de rendu. |

| `ios/ObeliskHello/App/GamepadInput.m` | voile-lkd, `input/obelisk-input.c` et `input/obelisk_input_protocol.h` (Zagrios, 9a210e6) | GPL-3.0 | Transport et protocole adaptés pour GameController. L’en-tête est inclus depuis le checkout voile. |
| FreeType 2, libpng 1.6, zlib, bzip2, brotli (paquets Debian trixie) | Rootfs Linux d'Obelisk | FTL ou GPL-2.0, libpng, zlib, bzip2, MIT | Copiés dans l'app à la construction, pas dans le dépôt. |

Modules de Madeira examinés et non repris : Winios.m (pilote Wine natif), IOSDisplayShim.m (macdrv pour
winemetal), MetalBackedView (dépend de leur configuration, de leur entrée matérielle et de leur pilote),
GamepadInput et WiniosGamepad (XInput en mémoire partagée avec leur Wine natif), JITAllocator.c (même
protocole que CodeArena). Pour l'étape 2, les commits iOS du cœur de leur DXMT (willfaust/dxmt : d7ffd08,
ec30e12, 0e70244, 88fa753, e874a15, 51e74fe ; MIT pour l'upstream, GPL-3.0-or-later pour leurs
modifications) sont prévus en adaptation sur DXMT Zagrios.
