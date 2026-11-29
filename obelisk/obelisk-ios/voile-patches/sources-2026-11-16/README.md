# Sources patchées du 16 novembre 2026, sous forme de correctifs

Ces correctifs reconstituent les arbres `sources/` de l'archive locale
`obelisk-ios-complet-2026-11-16.zip`. Cette archive a servi au jalon jouable
(Free Play à ~60 images/s sur iPhone). Les arbres complets pèsent plus de 120 Mo,
d'où le choix des correctifs contre une base épinglée.

| Correctif | Base | Contenu |
|---|---|---|
| `fex-ios.patch` | FEX `fa0eef3cb` (sous-module de voile-lkd `9a210e6`) | FEX iOS : tranches, mono, arène JIT, ADR-0029/0030/0032 (31 fichiers, `External/` exclu) |
| `voile-mac.patch` | voile-lkd `9a210e6` (Zagrios, GPL-3.0), sans `fex/` | état utilisé pour les builds Mac : LKD (budget RAM ADR-0026, cache FS ADR-0027), fexdarwin |
| `fexdarwin-ios.patch` | `fexdarwin/` de voile-lkd `9a210e6` | fexdarwin de la build iPhone (SMC mono, traduction hors ligne) |

Appliquer :

```sh
git clone https://github.com/Zagrios/voile-lkd.git voile && cd voile
git checkout 9a210e623bc38a67904b36a040304d0ae9ff72f2 && git submodule update --init fex
git apply --exclude='fexdarwin/*' ../voile-patches/sources-2026-11-16/voile-mac.patch   # LKD
git -C fex apply ../../voile-patches/sources-2026-11-16/fex-ios.patch
git apply --directory=fexdarwin ../voile-patches/sources-2026-11-16/fexdarwin-ios.patch  # iPhone
```

`voile-mac.patch` contient aussi l'état Mac de `fexdarwin/`. Pour l'iPhone, utiliser
`fexdarwin-ios.patch` à sa place. Vérifié le 22/11 : les trois correctifs passent `git apply --check`
sur leurs bases. [À TESTER] Une build iPhone à partir de ces sources n'a pas encore été rejouée.
