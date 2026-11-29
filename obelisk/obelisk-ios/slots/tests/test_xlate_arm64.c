/* Séquence de traduction du JIT (ADR-0009), instruction pour instruction, exécutée sur
 * arm64 (macOS, Linux natif ou qemu-aarch64). Registres : invité x1, destination x2, GUESTCHECK
 * x23, TABLE x24, comme dans le patch FEX. Vérifie : traduction, BRK 0x6000|1 sur tranche
 * sans hôte ou adresse >= 2^47, NZCV intact, faute hôte au débordement d'une tranche. */
#if !defined(__aarch64__)
#error "test arm64 seulement"
#endif
#define _GNU_SOURCE
#include "guest_slots.h"

#include <setjmp.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#ifdef __APPLE__
#include <sys/ucontext.h>
#define UC_PC(uc) ((uc)->uc_mcontext->__ss.__pc)
#define UC_X(uc, n) ((uc)->uc_mcontext->__ss.__x[n])
#else
#include <ucontext.h>
#define UC_PC(uc) ((uc)->uc_mcontext.pc)
#define UC_X(uc, n) ((uc)->uc_mcontext.regs[n])
#endif

#define BAD 0xbadbadbadbadull
#define SLOT (1ull << GS_SHIFT_DEFAULT) /* la séquence ci-dessous code lsr #26 */
_Static_assert(GS_SHIFT_DEFAULT == 26, "séquence écrite pour 26");

/* Donne l'accès à des pages hôtes neuves d'une tranche. Sur Darwin la réserve a une protection
 * maximale NONE : mprotect y échoue, il faut reprojeter (comme mm_host_protect de LKD). */
static int open_pages(uint64_t h, uint64_t len, int prot)
{
    void *r = mmap((void *)(uintptr_t)h, (size_t)len, prot, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0);
    return r == MAP_FAILED ? -1 : 0;
}

static int fails;
#define CHECK(c) do { if (!(c)) { printf("ÉCHEC %s:%d %s\n", __FILE__, __LINE__, #c); fails++; } } while (0)

static volatile unsigned brk_imm;
static void on_trap(int sig, siginfo_t *si, void *ucv)
{
    (void)sig; (void)si;
    ucontext_t *uc = ucv;
    uint32_t insn = *(uint32_t *)(uintptr_t)UC_PC(uc);
    brk_imm = (insn >> 5) & 0xffff;
    UC_X(uc, 2) = BAD;
    UC_PC(uc) += 4;
}

static sigjmp_buf jb;
static void on_fault(int sig, siginfo_t *si, void *uc) { (void)sig; (void)si; (void)uc; siglongjmp(jb, 1); }

/* Renvoie l'adresse hôte (ou BAD après BRK) et les NZCV observés après la séquence. */
static uint64_t xlate(uint64_t g, const int64_t *table, uint64_t nzcv_in, uint64_t *nzcv_out)
{
    register uint64_t x1 __asm__("x1") = g;
    register uint64_t x2 __asm__("x2") = 0;
    register const int64_t *x24 __asm__("x24") = table;
    uint64_t f;
    __asm__ volatile(
        "msr nzcv, %[in]\n"
        "lsr x23, x1, #47\n"
        "cbnz x23, 1f\n"
        "lsr x23, x1, #26\n"
        "ldr x23, [x24, x23, lsl #3]\n"
        "cbz x23, 1f\n"
        "add x2, x1, x23\n"
        "b 2f\n"
        "1: brk #0x6001\n"
        "2: mrs %[out], nzcv\n"
        : "+r"(x2), [out] "=r"(f)
        : "r"(x1), "r"(x24), [in] "r"(nzcv_in)
        : "x23", "cc", "memory");
    *nzcv_out = f;
    return x2;
}

static int load_faults(uint64_t h)
{
    if (sigsetjmp(jb, 1)) return 1;
    volatile uint64_t v = *(volatile uint64_t *)(uintptr_t)h;
    (void)v;
    return 0;
}

int main(void)
{
    struct sigaction sa = { 0 };
    sa.sa_flags = SA_SIGINFO;
    sa.sa_sigaction = on_trap;
    sigaction(SIGTRAP, &sa, NULL);
    sa.sa_sigaction = on_fault;
    sigaction(SIGSEGV, &sa, NULL);
    sigaction(SIGBUS, &sa, NULL);

    gs_pool *p;
    gs_space *s;
    CHECK(gs_pool_create(8 * SLOT, &p) == 0);
    CHECK(gs_space_create(p, &s) == 0);
    const int64_t *t = gs_space_table(s);
    const uint64_t g = 0x700100000000ull + 0x1238;
    CHECK(gs_map(s, g, 8) == 0);
    uint64_t hp = (uint64_t)(uintptr_t)gs_g2h(s, g);
    CHECK(open_pages((hp & ~0x3fffull), 0x4000, PROT_READ | PROT_WRITE) == 0);
    *(uint64_t *)(uintptr_t)hp = 0x1122334455667788ull;

    const uint64_t pattern[] = { 0, 0xf0000000ull, 0xa0000000ull, 0x50000000ull };
    for (unsigned i = 0; i < 4; i++) {
        uint64_t f;
        brk_imm = 0;
        uint64_t r = xlate(g, t, pattern[i], &f);
        CHECK(r == hp && brk_imm == 0);
        CHECK(f == pattern[i]);
        CHECK(*(uint64_t *)(uintptr_t)r == 0x1122334455667788ull);
        /* Tranche sans hôte : BRK, registre 1 (l'adresse invitée reste dans x1). */
        r = xlate(0x10000, t, pattern[i], &f);
        CHECK(r == BAD && brk_imm == 0x6001 && f == pattern[i]);
        /* Au-delà de 2^47 et moitié noyau. */
        brk_imm = 0;
        r = xlate(1ull << 47, t, pattern[i], &f);
        CHECK(r == BAD && brk_imm == 0x6001);
        brk_imm = 0;
        r = xlate(0xffff800000000000ull, t, pattern[i], &f);
        CHECK(r == BAD && brk_imm == 0x6001);
    }
    /* Dernier octet de la tranche : traduit ; huit octets lus de là débordent dans la garde. */
    uint64_t f, last = (g | (SLOT - 1)) - 3;
    uint64_t r = xlate(last, t, 0, &f);
    CHECK(r != BAD);
    CHECK(open_pages((r & ~0x3fffull), 0x4000, PROT_READ) == 0);
    CHECK(load_faults(r));
    gs_space *who; uint64_t gg;
    CHECK(gs_h2g(p, r + 4, &who, &gg) == 0 && who == s && gg == last + 4);

    gs_space_destroy(s);
    gs_pool_destroy(p);
    printf(fails ? "%d échec(s)\n" : "séquence JIT : tous les tests passent\n", fails);
    return fails != 0;
}
