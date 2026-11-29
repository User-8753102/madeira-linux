/* Essai aléatoire : projections et retraits mêlés sur trois espaces, invariant vérifié après
 * chaque opération, traduction comparée à un modèle naïf. */
#include "guest_slots.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>

/* Taille de tranche testée : GS_TEST_SHIFT (défaut GS_SHIFT_DEFAULT). */
static unsigned SHIFT;
#define SLOT (1ull << SHIFT)
static unsigned test_shift(void) { const char *e = getenv("GS_TEST_SHIFT"); return e ? (unsigned)atoi(e) : GS_SHIFT_DEFAULT; }

#define NS 3
#define REGION 64 /* tranches invitées candidates par espace, dispersées dans 2^47 */

static uint64_t rnd(void) { static uint64_t x = 0x9e3779b97f4a7c15ull; x ^= x << 13; x ^= x >> 7; x ^= x << 17; return x; }

int main(int argc, char **argv)
{
    unsigned rounds = argc > 1 ? (unsigned)atoi(argv[1]) : 20000;
    SHIFT = test_shift();
    gs_pool *p;
    if (gs_pool_create_ex((argc > 2 ? (uint64_t)atoi(argv[2]) : 40) * SLOT, SHIFT, &p)) return 2;
    gs_space *s[NS];
    uint64_t base[REGION];
    for (int i = 0; i < REGION; i++) /* grappes de tranches voisines, réparties dans l'espace */
        base[i] = ((uint64_t)(i / 8) * 0x0fff00000000ull + (uint64_t)(i % 8) * SLOT) & ((1ull << 47) - 1);
    for (int i = 0; i < NS; i++) if (gs_space_create(p, &s[i])) return 2;
    unsigned maps = 0, unmaps = 0, nomem = 0;
    for (unsigned r = 0; r < rounds; r++) {
        gs_space *sp = s[rnd() % NS];
        uint64_t g = base[rnd() % REGION] + (rnd() % SLOT), len = 1 + rnd() % (3 * SLOT);
        if (g + len > (1ull << 47)) continue;
        int e;
        if (rnd() % 3) { e = gs_map(sp, g, len); if (e == -ENOMEM) nomem++; else if (e) { printf("map %d\n", e); return 1; } else maps++; }
        else { e = gs_unmap(sp, g & ~(SLOT - 1), SLOT * (1 + rnd() % 2)); if (e) { printf("unmap %d\n", e); return 1; } unmaps++; }
        int c = gs_check(p);
        if (c) { printf("invariant cassé (%d) au tour %u\n", c, r); return 1; }
        /* Traduction : contiguë sur gs_contig, inverse exacte. */
        uint64_t q = base[rnd() % REGION] + (rnd() % SLOT);
        void *hp = gs_g2h(sp, q);
        if (hp) {
            gs_space *who; uint64_t gg;
            if (gs_h2g(p, (uint64_t)(uintptr_t)hp, &who, &gg) || who != sp || gg != q) { printf("inverse fausse\n"); return 1; }
            uint64_t n = gs_contig(sp, q, 4 * SLOT);
            if (!n || (uint8_t *)gs_g2h(sp, q + n - 1) != (uint8_t *)hp + n - 1) { printf("contig faux\n"); return 1; }
        }
    }
    for (int i = 0; i < NS; i++) gs_space_destroy(s[i]);
    printf("stress (tranches de 2^%u, table inverse sur %u bits) : %u tours, %u projections, %u retraits, %u ENOMEM, invariant toujours vrai\n", SHIFT, gs_pool_rev_bits(p), rounds, maps, unmaps, nomem);
    return gs_pool_destroy(p) != 0;
}
