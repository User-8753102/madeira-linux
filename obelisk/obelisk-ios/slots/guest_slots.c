/* guest_slots.c : réserve et tables de tranches (ADR-0009, option C). Voir guest_slots.h. */
#include "guest_slots.h"

#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#ifdef __APPLE__
#include <mach/mach.h>
#endif

enum { ST_FREE = 0, ST_ACTIVE = 1, ST_RETIRED = 2 };

typedef struct {
    gs_space *sp;   /* espace propriétaire (actif ou retiré) */
    uint32_t gslot; /* tranche invitée, si actif */
    uint8_t st;
} owner_t;

struct gs_pool {
    pthread_mutex_t lock;
    unsigned shift;    /* tranche = 1 << shift */
    unsigned rev_bits; /* index de la table inverse */
    uint64_t slot;     /* 1 << shift */
    uint64_t entries;  /* entrées de table par espace, 1 << (47 - shift) */
    uint64_t rev_bytes, table_bytes;
    uint64_t base;   /* première tranche hôte, alignée sur slot */
    uint64_t n;      /* tranches attribuables ; la tranche n est la garde finale */
    uint64_t raw, raw_size; /* réservation brute, pour la libérer */
    uint64_t active;
    unsigned spaces;
    gs_space *head;  /* liste des espaces, pour gs_check */
    owner_t *own;    /* n + 1 entrées */
};

struct gs_space {
    gs_pool *pool;
    int64_t *rev;   /* pool->rev_bytes, juste sous table */
    int64_t *table;
    gs_space *next;
};

/* ---- hôte ---- */

/* Plage sans accès, protection maximale NONE : une seule entrée de carte noyau quelle que soit
 * la taille (lkd/src/mm/window.c, empty_range). */
static int host_reserve(uint64_t size, uint64_t *out)
{
#ifdef __APPLE__
    vm_address_t a = 0;
    if (vm_map(mach_task_self(), &a, (vm_size_t)size, 0, VM_FLAGS_ANYWHERE, MEMORY_OBJECT_NULL, 0, FALSE,
               VM_PROT_NONE, VM_PROT_NONE, VM_INHERIT_NONE) != KERN_SUCCESS)
        return -ENOMEM;
    *out = (uint64_t)a;
#else
    void *p = mmap(NULL, (size_t)size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
    if (p == MAP_FAILED) return -errno;
    *out = (uint64_t)(uintptr_t)p;
#endif
    return 0;
}

static void host_release(uint64_t a, uint64_t size)
{
#ifdef __APPLE__
    vm_deallocate(mach_task_self(), (vm_address_t)a, (vm_size_t)size);
#else
    munmap((void *)(uintptr_t)a, (size_t)size);
#endif
}

/* Vide une tranche hôte : plus aucune donnée, plus aucun accès. */
static int host_empty(uint64_t a, uint64_t size)
{
#ifdef __APPLE__
    vm_address_t x = (vm_address_t)a;
    return vm_map(mach_task_self(), &x, (vm_size_t)size, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, MEMORY_OBJECT_NULL, 0,
                  FALSE, VM_PROT_NONE, VM_PROT_NONE, VM_INHERIT_NONE) == KERN_SUCCESS ? 0 : -ENOMEM;
#else
    void *p = mmap((void *)(uintptr_t)a, (size_t)size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE | MAP_FIXED, -1, 0);
    return p == MAP_FAILED ? -errno : 0;
#endif
}

/* ---- réserve ---- */

int gs_pool_create_ex(uint64_t bytes, unsigned shift, gs_pool **out)
{
    if (shift < GS_SHIFT_MIN || shift > GS_SHIFT_MAX) return -EINVAL;
    uint64_t n = bytes >> shift;
    if (n < 2) return -EINVAL;
    if (n > GS_POOL_MAX_SLOTS) n = GS_POOL_MAX_SLOTS;
    unsigned rb = GS_REV_BITS_MIN;
    while ((1ull << rb) < n + 2) rb++;
    gs_pool *p = calloc(1, sizeof *p);
    if (!p) return -ENOMEM;
    p->shift = shift;
    p->rev_bits = rb;
    p->slot = 1ull << shift;
    p->entries = 1ull << (GS_GUEST_BITS - shift);
    p->rev_bytes = 8ull << rb;
    p->table_bytes = 8 * p->entries;
    p->own = calloc(n + 1, sizeof *p->own);
    if (!p->own) { free(p); return -ENOMEM; }
    /* n tranches, la garde finale, et une tranche de marge pour aligner la base. */
    p->raw_size = (n + 2) << shift;
    int e = host_reserve(p->raw_size, &p->raw);
    if (e) { free(p->own); free(p); return e; }
    p->base = (p->raw + p->slot - 1) & ~(p->slot - 1);
    p->n = n;
    pthread_mutex_init(&p->lock, NULL);
    *out = p;
    return 0;
}

int gs_pool_create(uint64_t bytes, gs_pool **out) { return gs_pool_create_ex(bytes, GS_SHIFT_DEFAULT, out); }

int gs_pool_destroy(gs_pool *p)
{
    if (!p) return 0;
    if (p->spaces) return -EBUSY;
    host_release(p->raw, p->raw_size);
    pthread_mutex_destroy(&p->lock);
    free(p->own);
    free(p);
    return 0;
}

uint64_t gs_pool_base(const gs_pool *p) { return p->base; }
uint64_t gs_pool_slots(const gs_pool *p) { return p->n; }
uint64_t gs_pool_active(const gs_pool *p) { return __atomic_load_n(&p->active, __ATOMIC_RELAXED); }
unsigned gs_pool_shift(const gs_pool *p) { return p->shift; }
unsigned gs_pool_rev_bits(const gs_pool *p) { return p->rev_bits; }
uint64_t gs_space_bytes(const gs_pool *p) { return p->rev_bytes + p->table_bytes; }

/* ---- espaces ---- */

int gs_space_create(gs_pool *p, gs_space **out)
{
    gs_space *s = calloc(1, sizeof *s);
    if (!s) return -ENOMEM;
    /* Pages à zéro non touchées : seules les pages lues de la table coûtent de la RAM. */
    void *t = mmap(NULL, gs_space_bytes(p), PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (t == MAP_FAILED) { free(s); return -ENOMEM; }
    s->pool = p;
    s->rev = t;
    s->table = (int64_t *)((char *)t + p->rev_bytes);
    pthread_mutex_lock(&p->lock);
    p->spaces++;
    s->next = p->head;
    p->head = s;
    pthread_mutex_unlock(&p->lock);
    *out = s;
    return 0;
}

const int64_t *gs_space_table(const gs_space *s) { return s->table; }
const int64_t *gs_space_rev(const gs_space *s) { return s->rev; }

static uint64_t host_of(const gs_pool *p, uint64_t h) { return p->base + (h << p->shift); }

static bool active(const gs_pool *p, uint64_t h) { return h < p->n && p->own[h].st == ST_ACTIVE; }

static bool is(const gs_pool *p, uint64_t h, const gs_space *s, uint64_t gslot)
{
    return active(p, h) && p->own[h].sp == s && p->own[h].gslot == gslot;
}

/* Index hôte de la tranche invitée gslot, ou UINT64_MAX. */
static uint64_t index_of(const gs_space *s, uint64_t gslot)
{
    const gs_pool *p = s->pool;
    if (gslot >= p->entries) return UINT64_MAX;
    int64_t d = s->table[gslot];
    if (!d) return UINT64_MAX;
    uint64_t h = (gslot << p->shift) + (uint64_t)d;
    return (h - p->base) >> p->shift;
}

/* h peut-il recevoir la tranche invitée gslot de s sans casser l'invariant ? */
static bool fits(const gs_pool *p, const gs_space *s, uint64_t h, uint64_t gslot)
{
    if (h >= p->n) return false;
    const owner_t *o = &p->own[h];
    if (o->st == ST_ACTIVE) return false;
    if (o->st == ST_RETIRED && o->sp != s) return false;
    if (host_of(p, h) == gslot << p->shift) return false; /* décalage nul = « pas d'hôte » */
    if (h > 0 && active(p, h - 1) && !is(p, h - 1, s, gslot - 1)) return false;
    if (active(p, h + 1) && !is(p, h + 1, s, gslot + 1)) return false;
    return true;
}

static uint64_t pick(gs_pool *p, gs_space *s, uint64_t gslot)
{
    uint64_t h;
    /* Prolonger une suite : voisine invitée de gauche, puis de droite. */
    if (gslot > 0 && (h = index_of(s, gslot - 1)) != UINT64_MAX && fits(p, s, h + 1, gslot)) return h + 1;
    if ((h = index_of(s, gslot + 1)) != UINT64_MAX && h > 0 && fits(p, s, h - 1, gslot)) return h - 1;
    /* Une tranche retirée du même espace. */
    for (h = 0; h < p->n; h++)
        if (p->own[h].st == ST_RETIRED && p->own[h].sp == s && fits(p, s, h, gslot)) return h;
    /* Une tranche libre avec des voisines libres, pour laisser la suite grandir. */
    for (h = 1; h + 1 < p->n; h++)
        if (p->own[h - 1].st == ST_FREE && p->own[h].st == ST_FREE && p->own[h + 1].st == ST_FREE &&
            fits(p, s, h, gslot))
            return h;
    for (h = 0; h < p->n; h++)
        if (p->own[h].st == ST_FREE && fits(p, s, h, gslot)) return h;
    return UINT64_MAX;
}

/* Pose (d != 0, tranche hôte h) ou efface (d == 0) l'entrée de gslot et l'entrée inverse. */
static void set_entry(gs_space *s, uint64_t gslot, int64_t d, uint64_t h)
{
    __atomic_store_n(&s->rev[h], d, __ATOMIC_RELEASE);
    __atomic_store_n(&s->table[gslot], d, __ATOMIC_RELEASE);
}

static int range(const gs_pool *p, uint64_t g, uint64_t len, uint64_t *first, uint64_t *last)
{
    if (!len || g >> GS_GUEST_BITS || len > (1ull << GS_GUEST_BITS) - g) return -EINVAL;
    *first = g >> p->shift;
    *last = (g + len - 1) >> p->shift;
    return 0;
}

int gs_map(gs_space *s, uint64_t g, uint64_t len)
{
    gs_pool *p = s->pool;
    uint64_t first, last;
    int e = range(p, g, len, &first, &last);
    if (e) return e;
    /* Tranches ajoutées par cet appel, pour défaire en cas d'échec (tout ou rien). */
    uint64_t cap = 0, nadd = 0, *added = NULL;
    pthread_mutex_lock(&p->lock);
    for (uint64_t i = first; i <= last; i++) {
        if (s->table[i]) continue;
        uint64_t h = pick(p, s, i);
        if (h == UINT64_MAX) { e = -ENOMEM; break; }
        if (nadd == cap) {
            uint64_t c = cap ? cap * 2 : 16;
            uint64_t *a = realloc(added, c * sizeof *a);
            if (!a) { e = -ENOMEM; break; }
            added = a;
            cap = c;
        }
        added[nadd++] = i;
        p->own[h] = (owner_t) { .sp = s, .gslot = (uint32_t)i, .st = ST_ACTIVE };
        p->active++;
        set_entry(s, i, (int64_t)(host_of(p, h) - (i << p->shift)), h);
    }
    if (e) {
        /* Défaire les tranches ajoutées. Elles sont encore vides (l'appelant n'a rien
         * protégé), mais un thread invité a pu lire leur entrée entre-temps : on les garde
         * retirées dans cet espace plutôt que libres, comme gs_unmap. */
        while (nadd) {
            uint64_t i = added[--nadd], h = index_of(s, i);
            set_entry(s, i, 0, h);
            p->own[h] = (owner_t) { .sp = s, .gslot = 0, .st = ST_RETIRED };
            p->active--;
        }
    }
    free(added);
    pthread_mutex_unlock(&p->lock);
    return e;
}

int gs_unmap(gs_space *s, uint64_t g, uint64_t len)
{
    gs_pool *p = s->pool;
    uint64_t first, last;
    int e = range(p, g, len, &first, &last);
    if (e) return e;
    /* Seulement les tranches entièrement couvertes. */
    if (g & (p->slot - 1)) first++;
    if ((g + len) & (p->slot - 1)) { if (last == 0) return 0; last--; }
    pthread_mutex_lock(&p->lock);
    for (uint64_t i = first; i <= last && i < p->entries; i++) {
        uint64_t h = index_of(s, i);
        if (h == UINT64_MAX) continue;
        set_entry(s, i, 0, h);
        int he = host_empty(host_of(p, h), p->slot);
        if (he && !e) e = he;
        p->own[h] = (owner_t) { .sp = s, .gslot = 0, .st = ST_RETIRED };
        p->active--;
    }
    pthread_mutex_unlock(&p->lock);
    return e;
}

void gs_space_destroy(gs_space *s)
{
    if (!s) return;
    gs_pool *p = s->pool;
    pthread_mutex_lock(&p->lock);
    for (uint64_t h = 0; h < p->n; h++) {
        if (p->own[h].sp != s) continue;
        if (p->own[h].st == ST_ACTIVE) {
            p->active--;
            host_empty(host_of(p, h), p->slot);
        }
        p->own[h] = (owner_t) { 0 };
    }
    p->spaces--;
    for (gs_space **q = &p->head; *q; q = &(*q)->next)
        if (*q == s) { *q = s->next; break; }
    pthread_mutex_unlock(&p->lock);
    munmap(s->rev, gs_space_bytes(p));
    free(s);
}

void *gs_g2h(const gs_space *s, uint64_t g)
{
    if (g >> GS_GUEST_BITS) return NULL;
    int64_t d = __atomic_load_n(&s->table[g >> s->pool->shift], __ATOMIC_ACQUIRE);
    return d ? (void *)(uintptr_t)(g + (uint64_t)d) : NULL;
}

uint64_t gs_contig(const gs_space *s, uint64_t g, uint64_t len)
{
    const gs_pool *p = s->pool;
    if (!len || g >> GS_GUEST_BITS) return 0;
    uint64_t i = g >> p->shift;
    int64_t d = __atomic_load_n(&s->table[i], __ATOMIC_ACQUIRE);
    if (!d) return 0;
    uint64_t end = (i + 1) << p->shift; /* fin de la suite connue */
    while (end - g < len && (end >> p->shift) < p->entries &&
           __atomic_load_n(&s->table[end >> p->shift], __ATOMIC_ACQUIRE) == d)
        end += p->slot;
    uint64_t n = end - g;
    return n < len ? n : len;
}

uint64_t gs_next_hosted(const gs_space *s, uint64_t g)
{
    gs_pool *p = s->pool;
    uint64_t top = 1ull << GS_GUEST_BITS;
    if (g >= top) return top;
    uint64_t first = g >> p->shift, best = p->entries;
    /* Parcours des n tranches hôtes (quelques centaines) au lieu de la table (2^21 entrées) : ne touche
     * aucune page de table non écrite. */
    pthread_mutex_lock(&p->lock);
    for (uint64_t h = 0; h < p->n; h++)
        if (p->own[h].st == ST_ACTIVE && p->own[h].sp == s && p->own[h].gslot >= first && p->own[h].gslot < best)
            best = p->own[h].gslot;
    pthread_mutex_unlock(&p->lock);
    if (best == p->entries) return top;
    uint64_t r = best << p->shift;
    return r > g ? r : g;
}

int gs_h2g(gs_pool *p, uint64_t h, gs_space **space, uint64_t *g)
{
    if (h < p->base) return -ENOENT;
    uint64_t i = (h - p->base) >> p->shift, off = (h - p->base) & (p->slot - 1);
    if (i > p->n) return -ENOENT;
    int e = -ENOENT;
    pthread_mutex_lock(&p->lock);
    if (active(p, i)) {
        *space = p->own[i].sp;
        *g = ((uint64_t)p->own[i].gslot << p->shift) + off;
        e = 0;
    } else if (i > 0 && active(p, i - 1) && (uint64_t)p->own[i - 1].gslot + 1 < p->entries) {
        /* Débordement depuis la fin de la tranche précédente. */
        *space = p->own[i - 1].sp;
        *g = ((uint64_t)(p->own[i - 1].gslot + 1) << p->shift) + off;
        e = 0;
    }
    pthread_mutex_unlock(&p->lock);
    return e;
}

int gs_check(gs_pool *p)
{
    int bad = 0;
    pthread_mutex_lock(&p->lock);
    if (p->own[p->n].st != ST_FREE) bad = 1;
    uint64_t count = 0;
    for (uint64_t h = 0; h < p->n && !bad; h++) {
        const owner_t *o = &p->own[h];
        if (o->st != ST_ACTIVE) continue;
        count++;
        int64_t d = o->sp->table[o->gslot];
        if (!d || ((uint64_t)o->gslot << p->shift) + (uint64_t)d != host_of(p, h)) bad = 2;
        if (o->sp->rev[h] != d) bad = 5;
        if (active(p, h + 1) && !is(p, h + 1, o->sp, (uint64_t)o->gslot + 1)) bad = 3;
    }
    if (!bad && count != p->active) bad = 4;
    /* Table inverse : non nulle exactement sur les tranches actives de l'espace. */
    for (const gs_space *sp = p->head; sp && !bad; sp = sp->next)
        for (uint64_t h = 0; h < (1ull << p->rev_bits) && !bad; h++) {
            bool mine = h < p->n && p->own[h].st == ST_ACTIVE && p->own[h].sp == sp;
            if ((sp->rev[h] != 0) != mine) bad = 6;
        }
    pthread_mutex_unlock(&p->lock);
    return bad;
}
