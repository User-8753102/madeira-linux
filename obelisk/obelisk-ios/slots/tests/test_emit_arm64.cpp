// Code émis par l'émetteur ARM de FEX (slots/fex/GuestSlots.h), exécuté sur arm64 (macOS,
// Linux natif ou qemu-aarch64) contre une vraie réserve guest_slots :
// 1. EmitTranslate est, mot pour mot, la séquence de test_xlate_arm64.c ;
// 2. EmitTranslate et EmitWalkCheck donnent les bons résultats et BRK aux bons endroits, pour
//    plusieurs tailles de tranche (géométrie lue dans la réserve, comme fexdarwin le fera).
#include "../fex/GuestSlots.h"
#include "../guest_slots.h"

#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sys/mman.h>
#include <vector>
#ifdef __APPLE__
#include <libkern/OSCacheControl.h>
#include <pthread.h>
#include <sys/ucontext.h>
#define UC_PC(Uc) ((Uc)->uc_mcontext->__ss.__pc)
#define UC_X(Uc, N) ((Uc)->uc_mcontext->__ss.__x[N])
#else
#include <ucontext.h>
#define UC_PC(Uc) ((Uc)->uc_mcontext.pc)
#define UC_X(Uc, N) ((Uc)->uc_mcontext.regs[N])
#endif

// L'émetteur alloue ses étiquettes via l'allocateur de FEXCore, absent de ce test.
namespace FEXCore::Allocator {
void* aligned_alloc(size_t a, size_t s) {
  return ::aligned_alloc(a, (s + a - 1) / a * a);
}
void aligned_free(void* p) {
  ::free(p);
}
} // namespace FEXCore::Allocator

namespace GS = FEXCore::CPU::GuestSlots;
static_assert(GS::GuestBits == GS_GUEST_BITS);
static_assert(GS::DefaultShift == GS_SHIFT_DEFAULT);
static_assert(GS::MinShift == GS_SHIFT_MIN && GS::MaxShift == GS_SHIFT_MAX);
static_assert(GS::MinRevBits == GS_REV_BITS_MIN && GS::MaxRevBits == GS_REV_BITS_MAX);

static int fails;
#define CHECK(c)                                                         \
  do {                                                                   \
    if (!(c)) {                                                          \
      std::printf("ÉCHEC %s:%d %s\n", __FILE__, __LINE__, #c);           \
      fails++;                                                           \
    }                                                                    \
  } while (0)

extern "C" const uint32_t ref_begin[], ref_end[];
#ifdef __APPLE__
#define SYM(N) "_" #N // Mach-O : symboles C préfixés par _
#else
#define SYM(N) #N
#endif
__asm__(".text\n.p2align 2\n.globl " SYM(ref_begin) "\n.globl " SYM(ref_end) "\n" SYM(ref_begin) ":\n"
        "lsr x23, x1, #47\ncbnz x23, 1f\nlsr x23, x1, #26\nldr x23, [x24, x23, lsl #3]\n"
        "cbz x23, 1f\nadd x2, x1, x23\nb 2f\n1: brk #0x6001\n2:\n" SYM(ref_end) ":\n");

constexpr uint64_t BAD = 0xbadbadbadbadull;
static volatile unsigned BrkImm;
static void OnTrap(int, siginfo_t*, void* UcV) {
  auto* Uc = static_cast<ucontext_t*>(UcV);
  BrkImm = (*reinterpret_cast<uint32_t*>(UC_PC(Uc)) >> 5) & 0xffff;
  UC_X(Uc, 2) = BAD;
  UC_PC(Uc) += 4;
}

using Fn = uint64_t (*)(uint64_t, const int64_t*);

// Enveloppe : x0 = argument, x1 = table ; sauve x23/x24 (callee-saved), met la table dans x24,
// l'argument dans x1, émet Body, rend x2 (BAD après un BRK).
template<typename F>
static Fn Build(uint8_t* Mem, size_t Size, F Body) {
  using namespace ARMEmitter;
#ifdef __APPLE__
  pthread_jit_write_protect_np(0); // page MAP_JIT : écriture pour ce thread
#endif
  Emitter E(Mem, Size);
  E.stp<IndexType::PRE>(XReg::x23, XReg::x24, XReg::rsp, -16);
  E.mov(Size::i64Bit, XReg::x24, XReg::x1);
  E.mov(Size::i64Bit, XReg::x1, XReg::x0);
  E.mov(Size::i64Bit, XReg::x2, XReg::x0); // par défaut : x2 = argument
  Body(E);
  E.mov(Size::i64Bit, XReg::x0, XReg::x2);
  E.ldp<IndexType::POST>(XReg::x23, XReg::x24, XReg::rsp, 16);
  E.ret();
#ifdef __APPLE__
  pthread_jit_write_protect_np(1);
  sys_icache_invalidate(Mem, E.GetCursorOffset());
#else
  __builtin___clear_cache(reinterpret_cast<char*>(Mem), reinterpret_cast<char*>(Mem + E.GetCursorOffset()));
#endif
  return reinterpret_cast<Fn>(Mem);
}

// Réserve en tranches de 2^Shift, géométrie passée à l'émetteur depuis la réserve.
static void Run(unsigned Shift, uint64_t Slots) {
  using namespace ARMEmitter;
  const uint64_t Slot = 1ull << Shift;
  gs_pool* P;
  gs_space *A, *B;
  CHECK(gs_pool_create_ex(Slots * Slot, Shift, &P) == 0);
  const GS::Layout L {gs_pool_shift(P), gs_pool_rev_bits(P)};
  CHECK(L.Valid());
  CHECK(gs_space_create(P, &A) == 0);
  CHECK(gs_space_create(P, &B) == 0);
  CHECK((const char*)gs_space_table(A) - (const char*)gs_space_rev(A) == (ptrdiff_t)L.RevBytes());
  const uint64_t Hi = 0x700100000000ull;
  CHECK(gs_map(A, Hi, 2 * Slot) == 0); // deux tranches contiguës côté hôte
  CHECK(gs_map(B, 0x10000, 1) == 0);

#ifdef __APPLE__
  constexpr int JitFlag = MAP_JIT; // RWX refusé sur macOS arm64 sans MAP_JIT
#else
  constexpr int JitFlag = 0;
#endif
  auto* Mem = static_cast<uint8_t*>(mmap(nullptr, 65536, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | JitFlag, -1, 0));
  CHECK(Mem != MAP_FAILED);
  const uint64_t Pool = gs_pool_base(P);

  // 2a. Traduction émise.
  Fn Tr = Build(Mem, 4096, [L](Emitter& E) { GS::EmitTranslate(E, XReg::x2, XReg::x1, XReg::x24, XReg::x23, L, 0x6001); });
  BrkImm = 0;
  CHECK(Tr(Hi + 5, gs_space_table(A)) == (uint64_t)(uintptr_t)gs_g2h(A, Hi + 5) && BrkImm == 0);
  CHECK(Tr(Hi + 2 * Slot - 1, gs_space_table(A)) == (uint64_t)(uintptr_t)gs_g2h(A, Hi + 2 * Slot - 1) && BrkImm == 0);
  CHECK(Tr(Hi + 2 * Slot, gs_space_table(A)) == BAD && BrkImm == 0x6001); // tranche suivante, sans hôte
  BrkImm = 0;
  CHECK(Tr(0x10000, gs_space_table(A)) == BAD && BrkImm == 0x6001);       // tranche de B, pas de A
  CHECK(Tr(0x10000, gs_space_table(B)) == (uint64_t)(uintptr_t)gs_g2h(B, 0x10000));
  BrkImm = 0;
  CHECK(Tr(1ull << 47, gs_space_table(A)) == BAD && BrkImm == 0x6001);

  // 2b. Contrôle d'un pointeur hôte qui avance (forward, écriture).
  Fn Wk = Build(Mem + 8192, 4096, [Pool, L](Emitter& E) { GS::EmitWalkCheck(E, XReg::x1, XReg::x24, XReg::x23, Pool, L, true, false); });
  const uint64_t H0 = (uint64_t)(uintptr_t)gs_g2h(A, Hi);
  const uint64_t HEnd = (uint64_t)(uintptr_t)gs_g2h(A, Hi + 2 * Slot - 1) + 1; // juste après la suite
  BrkImm = 0;
  CHECK(Wk(H0, gs_space_table(A)) == H0 && BrkImm == 0);
  CHECK(Wk(HEnd - 1, gs_space_table(A)) == HEnd - 1 && BrkImm == 0);
  CHECK(Wk(H0 + Slot, gs_space_table(A)) == H0 + Slot && BrkImm == 0); // deuxième tranche de la suite
  CHECK(Wk(HEnd, gs_space_table(A)) == BAD && BrkImm == (0x6200 | 0x20 | 1));  // sortie de la suite
  BrkImm = 0;
  const uint64_t HB = (uint64_t)(uintptr_t)gs_g2h(B, 0x10000);
  CHECK(Wk(HB, gs_space_table(A)) == BAD && BrkImm == (0x6200 | 0x20 | 1)); // tranche active d'un autre espace
  BrkImm = 0;
  CHECK(Wk(HB, gs_space_table(B)) == HB && BrkImm == 0);
  BrkImm = 0;
  CHECK(Wk(Pool - 8, gs_space_table(A)) == BAD && BrkImm != 0);              // sous la réserve
  BrkImm = 0;
  CHECK(Wk(Pool + (gs_pool_slots(P) << Shift), gs_space_table(A)) == BAD && BrkImm != 0); // garde finale
  BrkImm = 0;
  CHECK(Wk(0x1000, gs_space_table(A)) == BAD && BrkImm != 0);                // loin de la réserve

  // Variante pas négatif : seul l'immédiat change.
  Fn WkB = Build(Mem + 16384, 4096, [Pool, L](Emitter& E) { GS::EmitWalkCheck(E, XReg::x1, XReg::x24, XReg::x23, Pool, L, false, true); });
  BrkImm = 0;
  CHECK(WkB(H0 - 1, gs_space_table(A)) == BAD && BrkImm == (0x6200 | 0x100 | 1));

  munmap(Mem, 65536);
  gs_space_destroy(A);
  gs_space_destroy(B);
  CHECK(gs_pool_destroy(P) == 0);
  std::printf("émetteur FEX, tranches de 2^%u (table inverse sur %u bits) : %s\n", L.Shift, L.RevBits, fails ? "ÉCHEC" : "correct");
}

int main() {
  // 1. Mot pour mot, géométrie par défaut.
  {
    std::vector<uint8_t> Buf(4096);
    ARMEmitter::Emitter E(Buf.data(), Buf.size());
    using namespace ARMEmitter;
    GS::EmitTranslate(E, XReg::x2, XReg::x1, XReg::x24, XReg::x23, GS::Layout {}, 0x6001);
    const size_t N = (size_t)(ref_end - ref_begin) * 4;
    CHECK(E.GetCursorOffset() == N && std::memcmp(Buf.data(), ref_begin, N) == 0);
  }

  struct sigaction Sa {};
  Sa.sa_flags = SA_SIGINFO;
  Sa.sa_sigaction = OnTrap;
  sigaction(SIGTRAP, &Sa, nullptr);

  // Tailles de tranche aux bornes et au défaut ; une réserve plus grande élargit la table inverse.
  Run(GS_SHIFT_MIN, 32);
  Run(24, 3000);
  Run(GS_SHIFT_DEFAULT, 32);
  Run(GS_SHIFT_DEFAULT, 600);
  Run(GS_SHIFT_MAX, 32);
  std::printf(fails ? "%d échec(s)\n" : "émetteur FEX : séquences identiques et exécutées correctement\n", fails);
  return fails != 0;
}
