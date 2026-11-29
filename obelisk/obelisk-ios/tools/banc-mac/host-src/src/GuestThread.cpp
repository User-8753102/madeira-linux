// SPDX-License-Identifier: MIT
#include "DarwinSignalDelegator.h"
#include "DarwinSyscallHandler.h"
#include "HitchLog.h"
#include "Host.h"

#include <FEXCore/Core/X86Enums.h>
#include <FEXCore/Utils/GuestBase.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sys/mman.h>
#include <unistd.h>

#ifdef LKD_MONO_PROCESS
#include "LkdGlue.h"
#include "LkdLoader.h"
thread_local Host* G = nullptr;
Host* MonoRootHost = nullptr;
#ifdef OBELISK_SLOTS
static bool SlotHostToGuest(uint64_t HostAddr, uint64_t* GuestAddr) {
  *GuestAddr = lkd_mono_slot_h2g(HostAddr);
  return *GuestAddr != ~0ULL;
}
#endif

void BindMonoHost(Host* Owner) {
  G = Owner;
  FEXCore::GuestBase = Owner->DomainBase.load();
  FEXCore::GuestSize = Owner->DomainSize.load();
  FEXCore::InstallGuestSlotConfig(Owner->DomainSlots);
  lkd_guest_slot_table = reinterpret_cast<const int64_t*>(Owner->DomainSlots.Table);
  lkd_guest_slot_shift = Owner->DomainSlots.Shift;
  const uint64_t GuestTop = Owner->DomainSlots.Table ? (1ULL << 47) : FEXCore::GuestSize;
  LkdStackTop = GuestTop ? GuestTop - (64ULL << 20) : 0;
}

void InitMonoHostDomain(Host* Owner, lkd_task* Task) {
  G = Owner;
  lkd_set_current(Task);
  lkd_mono_activate_task(Task);
  Owner->DomainBase.store(lkd_guest_base);
  Owner->DomainSize.store(lkd_guest_size);
#ifdef OBELISK_SLOTS
  auto& Slots = Owner->DomainSlots;
  if (lkd_mono_slot_config(&Slots.Table, &Slots.PoolBase, &Slots.Shift, &Slots.RevBits) == 0)
    Slots.HostToGuest = SlotHostToGuest;
#endif
  BindMonoHost(Owner);
}

void ActivateGuestDomain(GuestThread* T) {
  lkd_set_current(T->Task);
  lkd_mono_activate_task(T->Task);
  BindMonoHost(T->Owner);
}
#else
Host* G = nullptr;
#endif

GuestThread* CreateGuestThread(GuestThread* Parent) {
  using FEXCore::Core::CPUState;
  // Each thread reserves about 280 MiB of host address space (FEXCore's lookup cache, call-ret stack, host stack). When
  // the host has none left, the thread is refused (clone gives EAGAIN, as Linux does without memory for a new task)
  // instead of running with caches FEXCore could not allocate.
  constexpr size_t Guard = FEXCore::Utils::FEX_HOST_PAGE_SIZE;
  constexpr size_t Total = FEXCore::Core::InternalThreadState::CALLRET_STACK_SIZE + 2 * Guard;
  void* Alloc = ::mmap(nullptr, Total, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
  if (Alloc == MAP_FAILED) {
    fprintf(stderr, "[fexdarwin] no host memory for the call-ret stack of a new thread: %s\n", strerror(errno));
    return nullptr;
  }
  // A child copies the CPU state of its parent (clone semantics), the first thread starts from the reset state.
  const CPUState* Init = Parent ? &Parent->State->CurrentFrame->State : nullptr;
  auto* State = G->CTX->CreateThread(Init);
  if (!State) {
    fprintf(stderr, "[fexdarwin] no host address space for the FEXCore caches of a new thread\n");
    ::munmap(Alloc, Total);
    return nullptr;
  }
  auto* T = new GuestThread();
  T->Owner = G;
#ifdef LKD_MONO_PROCESS
  ++G->RuntimeThreads;
#endif
#ifdef LKD_MONO_PROCESS
  if (!Parent && !MonoRootHost) MonoRootHost = G;
#endif
  T->Tid = Parent ? ++G->NextTid + G->Pid : G->Pid;
  T->IsMain = Parent == nullptr;
  T->State = State;
  T->State->FrontendPtr = T;
  HitchLog::Attach(T->State);
  auto* Frame = T->State->CurrentFrame;

  // Call-ret shadow stack with a guard page on each side (the guard size is one *host* page: mprotect granularity).
  T->CallRetAlloc = Alloc;
  uint8_t* Base = static_cast<uint8_t*>(Alloc) + Guard;
  ::mprotect(Base, FEXCore::Core::InternalThreadState::CALLRET_STACK_SIZE, PROT_READ | PROT_WRITE);
  T->State->CallRetStackBase = Base;
  Frame->State.callret_sp = reinterpret_cast<uint64_t>(Base) + FEXCore::Core::InternalThreadState::CALLRET_STACK_SIZE / 4;

  // GDT: the flat 64-bit and 32-bit code segments of Linux. A far transfer to GUEST_USER32_CS runs 32-bit code, as
  // Windows code does with its own 0x23, which is Linux's too.
  // The JIT bounds selector offsets by this size before reading the table.
  static_assert(sizeof(T->Gdt) == FEXCore::GuestDescriptorTableBytes, "descriptor table bound out of date");
  Frame->State.segment_arrays[CPUState::SEGMENT_ARRAY_INDEX_GDT] = &T->Gdt[0];
  Frame->State.segment_arrays[CPUState::SEGMENT_ARRAY_INDEX_LDT] = &T->Gdt[0];
  if (Parent) {
    memcpy(T->Gdt, Parent->Gdt, sizeof(T->Gdt));
    T->SigMask = Parent->SigMask;
  } else {
    // FEX selects the GDT entry with Selector >> 3, so the RPL bits are safe.
    for (uint16_t Selector : {GUEST_USER32_CS, GUEST_USER_CS}) {
      auto* Seg = CPUState::GetSegmentFromIndex(Frame->State, Selector);
      CPUState::SetGDTBase(Seg, 0);
      CPUState::SetGDTLimit(Seg, 0xF'FFFFU);
      Seg->L = Selector == GUEST_USER_CS; // long mode
      Seg->D = Selector == GUEST_USER32_CS;
    }
    LoadGuestCodeSegments(Frame->State, GUEST_USER_CS);
  }

  {
    std::lock_guard<std::mutex> lk(G->ThreadsLock);
    G->Threads.push_back(T);
  }
  return T;
}

void DestroyGuestThread(GuestThread* T) {
  {
    std::lock_guard<std::mutex> lk(T->Owner->ThreadsLock);
    std::erase(T->Owner->Threads, T);
  }
  T->Owner->CTX->DestroyThread(T->State);
  if (T->CallRetAlloc) {
    ::munmap(T->CallRetAlloc, FEXCore::Core::InternalThreadState::CALLRET_STACK_SIZE + 2 * FEXCore::Utils::FEX_HOST_PAGE_SIZE);
  }
  Host* Owner = T->Owner;
  delete T;
#ifdef LKD_MONO_PROCESS
  if (--Owner->RuntimeThreads == 0) DestroyMonoDomain(Owner);
#endif
}

void ForEachThread(void (*Fn)(GuestThread*, void*), void* Arg) {
  std::lock_guard<std::mutex> lk(G->ThreadsLock);
  for (auto* T : G->Threads) Fn(T, Arg);
}

void RunGuestThread(GuestThread* T) {
#ifdef LKD_MONO_PROCESS
  ActivateGuestDomain(T);
  { std::lock_guard<std::mutex> Lk(G->ThreadsLock); T->PThread = pthread_self(); }
#endif
  G->Signals->RegisterThread(T);
#ifdef LKD_MONO_PROCESS
  if (T->ReplacedImage) {
    ResumeExecGuest(T);
  } else
#endif
  {
    namespace X = FEXCore::X86State;
    auto& St = T->State->CurrentFrame->State;
    St.rip = T->StartRip;
    St.gregs[X::REG_RSP] = T->StartRsp;
    St.gregs[X::REG_RAX] = T->StartRax;
#ifdef LKD_MONO_PROCESS
    St.fs_cached = T->StartFsBase;
#else
    if (T->StartFsBase) St.fs_cached = T->StartFsBase;
#endif
  }
  G->CTX->ExecuteThread(T->State);
  // ExecuteThread returns when the thread is told to stop. The process-wide exit paths never get here.
}

// Diagnostics (J1.6 campaign): host pages placed just past the guest window, filled with a
// known pattern. An access that the bounds checks missed would read them or change them.
static const uint8_t* WindowCanary;
static size_t WindowCanaryBytes;
constexpr uint8_t WindowCanaryByte = 0xa5;

bool ArmWindowCanary(uint64_t HostAddr, size_t Bytes) {
  void* P = ::mmap(reinterpret_cast<void*>(HostAddr), Bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
  if (P == MAP_FAILED) return false;
  if (P != reinterpret_cast<void*>(HostAddr)) {
    ::munmap(P, Bytes);
    return false;
  }
  memset(P, WindowCanaryByte, Bytes);
  WindowCanary = static_cast<const uint8_t*>(P);
  WindowCanaryBytes = Bytes;
  return true;
}

// ObeliskHello (iOS) : l'app hôte reçoit le statut de sortie de l'invité avant _exit. Un hook qui ne
// revient pas garde l'app en vie pour afficher le résultat. Définition faible vide par défaut.
extern "C" __attribute__((weak)) void fexdarwin_exit_hook(int) {}

[[noreturn]] void ExitProcess(int Code) {
  fexdarwin_exit_hook(Code);
  if (WindowCanary) {
    for (size_t I = 0; I < WindowCanaryBytes; ++I) {
      if (WindowCanary[I] != WindowCanaryByte) {
        fprintf(stderr, "[fexdarwin] window canary modified at +%#zx\n", I);
        _exit(99);
      }
    }
  }
  HitchLog::LogProfileNow("exit");
  // Diagnostics: FEXDARWIN_EXIT_PAUSE=<seconds> keeps the host process alive before it ends, so its address space can be
  // inspected with vmmap. The supervisor watchdog still ends it if the run is torn down.
  if (const char* P = getenv("FEXDARWIN_EXIT_PAUSE"); P && *P) sleep(static_cast<unsigned>(atoi(P)));
  _exit(Code);
}
