// Sonde de l'espace d'adressage, ADR-0009.
//
// Question : quelle fenêtre invitée un processus iOS peut-il réserver, et où ?
// voile-lkd réserve sur macOS une seule plage d'environ 127 Tio (fexdarwin/src/main.cpp) ;
// XNU borne l'espace d'un processus iOS bien plus bas (osfmk/mach/arm/vm_param.h). Ce
// fichier mesure au lieu de supposer.
//
// Toutes les réservations sont sans accès et libérées avant de passer à la suivante, sauf
// pendant le cumul glouton où elles sont gardées puis toutes libérées à la fin. Aucune page
// n'est touchée : la mémoire résidente ne bouge pas.
//
// Seuls les appels vm_* sont utilisés : mach_vm.h n'est pas dans le SDK iOS public.

#include "vaprobe.h"

#include <TargetConditionals.h>
#include <mach/mach.h>
#include <mach/mach_error.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <unistd.h>
#if TARGET_OS_IPHONE
#include <os/proc.h>
#endif

#define GIB (1ull << 30)
#define TIB (1ull << 40)
#define CAP (1ull << 47) // plus grande taille essayée : l'espace x86-64 Linux entier

typedef struct {
    char *buf;
    size_t len, cap;
} out_t;

static void say(out_t *o, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void say(out_t *o, const char *fmt, ...)
{
    if (!o->buf) return;
    for (;;) {
        va_list ap;
        va_start(ap, fmt);
        int n = vsnprintf(o->buf + o->len, o->cap - o->len, fmt, ap);
        va_end(ap);
        if (n < 0) return;
        if ((size_t)n < o->cap - o->len) {
            o->len += (size_t)n;
            return;
        }
        size_t cap = o->cap * 2 + (size_t)n;
        char *b = realloc(o->buf, cap);
        if (!b) {
            free(o->buf);
            o->buf = NULL;
            return;
        }
        o->buf = b;
        o->cap = cap;
    }
}

static uint64_t page(void) { return (uint64_t)vm_page_size; }

static void human(char *s, size_t n, uint64_t v)
{
    if (v >= TIB) snprintf(s, n, "%.2f Tio", (double)v / (double)TIB);
    else if (v >= GIB) snprintf(s, n, "%.2f Gio", (double)v / (double)GIB);
    else snprintf(s, n, "%.1f Mio", (double)v / (double)(1u << 20));
}

// Réservation vide : protection NONE, protection maximale `maxprot`. LKD utilise NONE/NONE
// pour une plage vide (lkd/src/mm/window.c, empty_range) ; RW est ce qu'une page invitée
// de données finira par demander.
static kern_return_t reserve(vm_address_t *a, uint64_t size, bool fixed, vm_prot_t maxprot)
{
    return vm_map(mach_task_self(), a, (vm_size_t)size, 0, fixed ? VM_FLAGS_FIXED : VM_FLAGS_ANYWHERE,
                  MEMORY_OBJECT_NULL, 0, FALSE, VM_PROT_NONE, maxprot, VM_INHERIT_NONE);
}

static bool release(vm_address_t a, uint64_t size)
{
    return vm_deallocate(mach_task_self(), a, (vm_size_t)size) == KERN_SUCCESS;
}

typedef enum { VIA_VM_MAP_NONE, VIA_VM_MAP_RW, VIA_MMAP } via_t;

static const char *via_name(via_t v)
{
    switch (v) {
    case VIA_VM_MAP_NONE: return "vm_map max=NONE";
    case VIA_VM_MAP_RW: return "vm_map max=RW";
    default: return "mmap PROT_NONE NORESERVE";
    }
}

// Réserve `size` n'importe où. Renvoie l'adresse (0 si échec) et laisse la plage réservée.
static uint64_t take(uint64_t size, via_t via)
{
    if (via == VIA_MMAP) {
        void *p = mmap(NULL, (size_t)size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
        return p == MAP_FAILED ? 0 : (uint64_t)(uintptr_t)p;
    }
    vm_address_t a = 0;
    kern_return_t k = reserve(&a, size, false, via == VIA_VM_MAP_NONE ? VM_PROT_NONE : VM_PROT_READ | VM_PROT_WRITE);
    return k == KERN_SUCCESS ? (uint64_t)a : 0;
}

static bool give(uint64_t a, uint64_t size, via_t via)
{
    if (via == VIA_MMAP) return munmap((void *)(uintptr_t)a, (size_t)size) == 0;
    return release((vm_address_t)a, size);
}

// Plus grande réservation d'un seul tenant, à la page près : doublement puis dichotomie.
// *where reçoit l'adresse obtenue pour cette taille. *leak passe à true si une libération
// échoue (les mesures suivantes seraient faussées).
static uint64_t largest(via_t via, uint64_t *where, bool *leak)
{
    const uint64_t pg = page();
    uint64_t lo = 0, hi = 0, s = 16 * 1024;
    if (s < pg) s = pg;
    *where = 0;
    for (;;) {
        uint64_t a = take(s, via);
        if (!a) { hi = s; break; }
        if (!give(a, s, via)) { *leak = true; return 0; }
        lo = s;
        *where = a;
        if (s >= CAP) return lo;
        s *= 2;
    }
    while (hi - lo > pg) {
        uint64_t mid = (lo + (hi - lo) / 2) & ~(pg - 1);
        if (mid <= lo) break;
        uint64_t a = take(mid, via);
        if (a) {
            if (!give(a, mid, via)) { *leak = true; return 0; }
            lo = mid;
            *where = a;
        } else {
            hi = mid;
        }
    }
    return lo;
}

static void section_device(out_t *o)
{
    char s[256];
    size_t n = sizeof s;
    say(o, "== appareil\n");
    if (sysctlbyname("hw.machine", s, &n, NULL, 0) == 0) say(o, "hw.machine: %.*s\n", (int)n, s);
    n = sizeof s;
    if (sysctlbyname("hw.model", s, &n, NULL, 0) == 0) say(o, "hw.model: %.*s\n", (int)n, s);
    n = sizeof s;
    if (sysctlbyname("kern.osversion", s, &n, NULL, 0) == 0) say(o, "kern.osversion: %.*s\n", (int)n, s);
    n = sizeof s;
    if (sysctlbyname("kern.osproductversion", s, &n, NULL, 0) == 0) say(o, "kern.osproductversion: %.*s\n", (int)n, s);
    uint64_t mem = 0;
    n = sizeof mem;
    if (sysctlbyname("hw.memsize", &mem, &n, NULL, 0) == 0) say(o, "hw.memsize: %llu\n", (unsigned long long)mem);
    say(o, "vm_page_size: %llu\n", (unsigned long long)page());
#if TARGET_OS_IPHONE
    say(o, "os_proc_available_memory: %zu\n", os_proc_available_memory());
#endif
}

// Carte du processus : vm_region_64 saute les trous et renvoie la région suivante.
static void section_map(out_t *o)
{
    char h1[32], h2[32];
    vm_address_t a = 0, prev_end = 0, gap_at = 0;
    uint64_t gap = 0, total = 0, big_gap_count = 0;
    unsigned regions = 0;
    say(o, "== carte (régions >= 256 Mio et trous >= 1 Gio)\n");
    for (;;) {
        vm_size_t sz = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;
        kern_return_t k = vm_region_64(mach_task_self(), &a, &sz, VM_REGION_BASIC_INFO_64,
                                       (vm_region_info_t)&info, &cnt, &obj);
        if (MACH_PORT_VALID(obj)) mach_port_deallocate(mach_task_self(), obj);
        if (k != KERN_SUCCESS) break;
        if (a > prev_end) {
            uint64_t g = (uint64_t)(a - prev_end);
            if (g > gap) { gap = g; gap_at = prev_end; }
            if (g >= GIB) {
                human(h1, sizeof h1, g);
                say(o, "trou 0x%llx..0x%llx %s\n", (unsigned long long)prev_end, (unsigned long long)a, h1);
                big_gap_count++;
            }
        }
        if ((uint64_t)sz >= (256ull << 20)) {
            human(h1, sizeof h1, sz);
            say(o, "région 0x%llx..0x%llx %s prot=%d max=%d partagée=%d\n", (unsigned long long)a,
                (unsigned long long)(a + sz), h1, info.protection, info.max_protection, info.shared);
        }
        total += sz;
        regions++;
        prev_end = a + sz;
        if (a + sz < a) break;
        a += sz;
    }
    human(h1, sizeof h1, total);
    human(h2, sizeof h2, gap);
    say(o, "régions: %u, total occupé %s, fin de la dernière région 0x%llx\n", regions, h1, (unsigned long long)prev_end);
    say(o, "plus grand trou entre régions: 0x%llx, %s (trous >= 1 Gio : %llu)\n", (unsigned long long)gap_at, h2,
        (unsigned long long)big_gap_count);
    say(o, "(l'espace libre au-delà de la dernière région n'apparaît pas dans cette carte)\n");
}

static bool section_largest(out_t *o)
{
    char h[32];
    bool leak = false;
    say(o, "== plus grande réservation d'un seul tenant (n'importe où)\n");
    for (via_t v = VIA_VM_MAP_NONE; v <= VIA_MMAP; v++) {
        uint64_t where = 0, s = largest(v, &where, &leak);
        if (leak) { say(o, "%s: ARRÊT, une libération a échoué\n", via_name(v)); return false; }
        human(h, sizeof h, s);
        say(o, "%s: %llu octets (%s) à 0x%llx..0x%llx\n", via_name(v), (unsigned long long)s, h,
            (unsigned long long)where, (unsigned long long)(where + s));
    }
    return true;
}

// Cumul glouton : prendre la plus grande plage, la garder, recommencer. Donne l'espace
// réservable total et sa fragmentation. Tout est libéré à la fin.
static bool section_total(out_t *o)
{
    enum { MAXC = 128 };
    uint64_t at[MAXC], sz[MAXC], sum = 0;
    unsigned n = 0;
    bool leak = false, ok = true;
    char h[32];
    say(o, "== cumul glouton (vm_map max=NONE, morceaux >= 1 Gio)\n");
    while (n < MAXC) {
        uint64_t where = 0, s = largest(VIA_VM_MAP_NONE, &where, &leak);
        if (leak) { ok = false; break; }
        if (s < GIB) break;
        uint64_t a = take(s, VIA_VM_MAP_NONE);
        if (!a) break; // course avec une autre allocation : on arrête là
        at[n] = a;
        sz[n] = s;
        sum += s;
        human(h, sizeof h, s);
        say(o, "morceau %u: 0x%llx..0x%llx %s\n", n, (unsigned long long)a, (unsigned long long)(a + s), h);
        n++;
    }
    for (unsigned i = 0; i < n; i++)
        if (!release((vm_address_t)at[i], sz[i])) ok = false;
    human(h, sizeof h, sum);
    say(o, "total réservable en morceaux >= 1 Gio: %llu octets (%s) en %u morceaux%s\n", (unsigned long long)sum, h, n,
        ok ? "" : " ; ATTENTION : une libération a échoué");
    return ok;
}

// Adresses fixes qui comptent pour le portage. FIXED sans OVERWRITE échoue au lieu de
// remplacer une région existante.
static void section_fixed(out_t *o)
{
    static const struct { uint64_t at, size; const char *why; } t[] = {
        { 0x0FC0000000ull - 0x4000, 0x4000, "juste sous 63 Gio (MACH_VM_MAX_ADDRESS iOS)" },
        { 0x1000000000ull, 0x4000, "64 Gio (début de la réserve GPU dans le schéma XNU)" },
        { 0x7000000000ull, 0x4000, "448 Gio (fin de la réserve GPU)" },
        { 0x8000000000ull, 0x4000, "512 Gio" },
        { 0x10000000000ull, 0x4000, "1 Tio (base de la fenêtre fexdarwin sur macOS)" },
        { 0x400000000000ull, 0x4000, "2^46 (fin de la fenêtre LKD par défaut)" },
        { 0x700100000000ull, 0x4000, "0x7001'0000'0000 (adresses fixes du bootstrapper, journal voile-lkd)" },
        { 0x7FFFFDFFC000ull, 0x4000, "dernière page sous 0x7ffffe000000 (haut de l'espace macOS)" },
    };
    say(o, "== réservations à adresse fixe (16 Kio, max=NONE)\n");
    for (size_t i = 0; i < sizeof t / sizeof t[0]; i++) {
        vm_address_t a = (vm_address_t)t[i].at;
        kern_return_t k = reserve(&a, t[i].size, true, VM_PROT_NONE);
        bool freed = k == KERN_SUCCESS ? release(a, t[i].size) : true;
        say(o, "0x%llx: %s (%d)%s · %s\n", (unsigned long long)t[i].at,
            k == KERN_SUCCESS ? "OK" : mach_error_string(k), k, freed ? "" : " NON LIBÉRÉE", t[i].why);
    }
}

char *vp_run_report(void)
{
    out_t o = { malloc(8192), 0, 8192 };
    if (!o.buf) return NULL;
    o.buf[0] = 0;
    say(&o, "VaProbe 1 · ADR-0009\n");
    section_device(&o);
    section_map(&o);
    if (section_largest(&o) && section_total(&o)) section_fixed(&o);
    else say(&o, "mesures suivantes sautées : une libération a échoué\n");
    say(&o, "== fin\n");
    return o.buf;
}
