/* Tests de guest_slots (Linux ou macOS, x86-64 ou arm64). */
#include "guest_slots.h"

#include <errno.h>
#include <setjmp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

/* Donne l'accès à des pages hôtes neuves d'une tranche. Sur Darwin la réserve a une protection
 * maximale NONE : mprotect y échoue, il faut reprojeter (comme mm_host_protect de LKD). */
static int open_pages(uint64_t h, uint64_t len, int prot)
{
    void *r = mmap((void *)(uintptr_t)h, (size_t)len, prot, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0);
    return r == MAP_FAILED ? -1 : 0;
}

/* Taille de tranche testée : GS_TEST_SHIFT (défaut GS_SHIFT_DEFAULT). */
static unsigned SHIFT;
#define SLOT (1ull << SHIFT)
static unsigned test_shift(void) { const char *e = getenv("GS_TEST_SHIFT"); return e ? (unsigned)atoi(e) : GS_SHIFT_DEFAULT; }

static int fails;
#define CHECK(c) do { if (!(c)) { printf("ÉCHEC %s:%d %s\n", __FILE__, __LINE__, #c); fails++; } } while (0)

static uint64_t h(const gs_space *s, uint64_t g) { return (uint64_t)(uintptr_t)gs_g2h(s, g); }

static sigjmp_buf jb;
static volatile uintptr_t fault_addr;
static void on_fault(int sig, siginfo_t *si, void *uc) { (void)sig; (void)uc; fault_addr = (uintptr_t)si->si_addr; siglongjmp(jb, 1); }

/* Lit un octet à l'adresse hôte a. Renvoie 1 si la lecture faute. */
static int faults(uint64_t a)
{
    if (sigsetjmp(jb, 1)) return 1;
    volatile uint8_t v = *(volatile uint8_t *)(uintptr_t)a;
    (void)v;
    return 0;
}

int main(void)
{
    struct sigaction sa = { 0 };
    sa.sa_sigaction = on_fault;
    sa.sa_flags = SA_SIGINFO;
    sigaction(SIGSEGV, &sa, NULL);
    sigaction(SIGBUS, &sa, NULL);

    SHIFT = test_shift();
    gs_pool *p;
    /* Paramètres : bornes de shift, largeur de la table inverse. */
    CHECK(gs_pool_create_ex(16ull << GS_SHIFT_MIN, GS_SHIFT_MIN - 1, &p) == -EINVAL);
    CHECK(gs_pool_create_ex(16ull << GS_SHIFT_MAX, GS_SHIFT_MAX + 1, &p) == -EINVAL);
    CHECK(gs_pool_create_ex(1ull << SHIFT, SHIFT, &p) == -EINVAL);
    CHECK(gs_pool_create_ex(600 * SLOT, SHIFT, &p) == 0);
    CHECK(gs_pool_rev_bits(p) == 10 && gs_pool_slots(p) == 600);
    CHECK(gs_pool_destroy(p) == 0);
    CHECK(gs_pool_create_ex(16 * SLOT, SHIFT, &p) == 0);
    CHECK(gs_pool_slots(p) == 16 && gs_pool_shift(p) == SHIFT && gs_pool_rev_bits(p) == GS_REV_BITS_MIN);
    CHECK(gs_space_bytes(p) == (8ull << GS_REV_BITS_MIN) + (8ull << (GS_GUEST_BITS - SHIFT)));
    CHECK((gs_pool_base(p) & (SLOT - 1)) == 0);

    gs_space *a, *b;
    CHECK(gs_space_create(p, &a) == 0);
    CHECK(gs_space_create(p, &b) == 0);
    CHECK((const char *)gs_space_table(a) - (const char *)gs_space_rev(a) == (8 << GS_REV_BITS_MIN));

    /* Rien n'est projeté : aucune traduction. */
    CHECK(gs_g2h(a, 0x10000) == NULL);
    CHECK(gs_g2h(a, 1ull << 47) == NULL);
    CHECK(gs_g2h(a, ~0ull) == NULL);

    /* Adresses hautes du bootstrapper EAC et basses de Wine. */
    const uint64_t hi = 0x700100000000ull, lo = 0x140000000ull;
    CHECK(gs_map(a, hi, 0x10000) == 0);
    CHECK(gs_map(a, lo, 3 * SLOT) == 0);  /* 3 tranches, peut-être 4 selon l'alignement */
    CHECK(h(a, hi) && h(a, hi + 0xffff) == h(a, hi) + 0xffff);
    CHECK(gs_contig(a, lo, 3 * SLOT) == 3 * SLOT); /* une suite contiguë côté hôte */
    CHECK(gs_next_hosted(a, 0) == (lo & ~(SLOT - 1)));
    CHECK(gs_next_hosted(a, lo + 5) == lo + 5);
    CHECK(gs_next_hosted(a, lo + 4 * SLOT) == (hi & ~(SLOT - 1)));
    CHECK(gs_next_hosted(a, hi + SLOT) == 1ull << 47);
    CHECK(gs_next_hosted(b, 0) == 1ull << 47);
    CHECK(gs_check(p) == 0);

    /* Inverse, y compris le débordement dans la tranche hôte suivante. */
    gs_space *who; uint64_t g;
    CHECK(gs_h2g(p, h(a, hi + 0x1234), &who, &g) == 0 && who == a && g == hi + 0x1234);
    uint64_t end = (hi | (SLOT - 1)) + 1; /* première adresse de la tranche invitée suivante */
    CHECK(gs_g2h(a, end) == NULL);
    CHECK(gs_h2g(p, h(a, end - 1) + 1 + 8, &who, &g) == 0 && who == a && g == end + 8);

    /* Un autre espace ne peut jamais se poser juste après une tranche de a (invariant). */
    for (int i = 0; i < 40; i++) {
        int e = gs_map(b, (uint64_t)i * 3 * SLOT, 1);
        if (e) { CHECK(e == -ENOMEM); break; }
    }
    CHECK(gs_check(p) == 0);

    /* Les tranches hôtes sont vides (sans accès) : une lecture faute. */
    CHECK(faults(h(a, hi)));
    /* L'appelant (LKD) donne l'accès page par page. */
    CHECK(open_pages(h(a, hi), 0x4000, PROT_READ | PROT_WRITE) == 0);
    *(volatile uint32_t *)(uintptr_t)h(a, hi) = 0xdeadbeef;
    CHECK(!faults(h(a, hi)));

    /* Retrait : l'entrée disparaît, la tranche est vidée, l'invariant tient. */
    uint64_t old = h(a, hi);
    CHECK(gs_unmap(a, hi & ~(SLOT - 1), SLOT) == 0);
    CHECK(gs_g2h(a, hi) == NULL);
    CHECK(faults(old));
    CHECK(gs_check(p) == 0);
    /* La tranche retirée revient au même espace, avec des données à zéro. */
    CHECK(gs_map(a, hi, 1) == 0);
    /* mprotect garde le contenu (vérifie que la tranche a bien été vidée) ; sous Darwin il échoue
     * sur la réserve à protection maximale NONE, et la reprojection donne de toute façon des zéros. */
    CHECK(mprotect((void *)(uintptr_t)h(a, hi), 0x4000, PROT_READ) == 0 || open_pages(h(a, hi), 0x4000, PROT_READ) == 0);
    CHECK(*(volatile uint32_t *)(uintptr_t)h(a, hi) == 0);

    /* Tout ou rien quand la réserve manque. */
    uint64_t before = gs_pool_active(p);
    CHECK(gs_map(a, 0x200000000000ull, 64 * SLOT) == -ENOMEM);
    CHECK(gs_pool_active(p) == before);
    CHECK(gs_check(p) == 0);

    /* Bornes. */
    CHECK(gs_map(a, (1ull << 47) - 1, 2) == -EINVAL);
    CHECK(gs_map(a, 0, 0) == -EINVAL);

    gs_space_destroy(b);
    CHECK(gs_pool_destroy(p) == -EBUSY);
    gs_space_destroy(a);
    CHECK(gs_pool_active(p) == 0);
    CHECK(gs_pool_destroy(p) == 0);

    printf(fails ? "%d échec(s)\n" : "slots (tranches de 2^%u) : tous les tests passent\n", fails ? (unsigned)fails : SHIFT);
    return fails != 0;
}
