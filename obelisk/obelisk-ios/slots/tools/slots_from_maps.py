#!/usr/bin/env python3
"""Tranches nécessaires à un processus invité, d'après ses /proc/<pid>/maps (format Linux).

Usage : slots_from_maps.py maps.txt [maps2.txt ...]
Chaque fichier est l'instantané d'un processus invité (LKD sous Obelisk, ou Linux natif). Une
tranche est nécessaire dès qu'une projection accessible (r, w ou x) la touche : les
projections ---p (réserves de Wine) n'en prennent pas (ADR-0009). Plusieurs fichiers =
plusieurs processus dans la même réserve (mode mono) : les tranches s'additionnent.
Pour chaque taille de tranche : tranches, réserve hôte correspondante, adresses prises par
les tables (une par processus) et total, à comparer au budget iOS mesuré par VaProbe.
"""
import sys

GUEST_BITS = 47
SHIFTS = (21, 22, 24, 26, 28, 30)
REV_MIN, REV_MAX = 9, 20


def accessible_ranges(path):
    out = []
    with open(path) as f:
        for line in f:
            parts = line.split()
            if len(parts) < 2 or '-' not in parts[0]:
                continue
            lo, hi = (int(x, 16) for x in parts[0].split('-'))
            perms = parts[1]
            if hi <= lo or lo >> GUEST_BITS:
                continue  # [vsyscall] et autres adresses hors de l'espace invité
            if any(c in perms[:3] for c in 'rwx'):
                out.append((lo, min(hi, 1 << GUEST_BITS)))
    return out


def slots(ranges, shift):
    s = set()
    for lo, hi in ranges:
        s.update(range(lo >> shift, ((hi - 1) >> shift) + 1))
    return s


def gib(n):
    return f"{n / 2**30:.2f} Gio"


def main(paths):
    procs = [accessible_ranges(p) for p in paths]
    used = sum(hi - lo for r in procs for lo, hi in r)
    print(f"{len(paths)} processus, {gib(used)} de projections accessibles")
    print("shift | tranche | tranches | réserve | tables | total adresses")
    for sh in SHIFTS:
        n = sum(len(slots(r, sh)) for r in procs)
        rev = REV_MIN
        while (1 << rev) < n + 2 and rev < REV_MAX:
            rev += 1
        reserve = (n + 2) << sh  # + garde finale + marge d'alignement (gs_pool_create_ex)
        tables = len(procs) * ((8 << (GUEST_BITS - sh)) + (8 << rev))
        size = f"{(1 << sh) >> 20} Mio" if sh < 30 else "1 Gio"
        print(f"{sh:5} | {size:>7} | {n:8} | {gib(reserve):>10} | {gib(tables):>10} | {gib(reserve + tables)}")


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    main(sys.argv[1:])
