#include "HelloGuest.h"

#include <FEXCore/Config/Config.h>
#include <FEXCore/Core/Context.h>
#include <FEXCore/Core/HostFeatures.h>
#include <FEXCore/Core/CoreState.h>
#include <FEXCore/Core/X86Enums.h>
#include <FEXCore/HLE/SyscallHandler.h>
#include <FEXCore/Utils/CodeArena.h>
#include <FEXCore/Utils/GuestBase.h>

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <span>
#include <sys/mman.h>
#include <unistd.h>
#include <vector>

namespace {
constexpr size_t GuestSize = 4 * 1024 * 1024;
constexpr size_t StackSize = 64 * 1024;

struct ElfHeader {
  unsigned char ident[16];
  uint16_t type, machine;
  uint32_t version;
  uint64_t entry, phoff, shoff;
  uint32_t flags;
  uint16_t ehsize, phentsize, phnum, shentsize, shnum, shstrndx;
};
struct ProgramHeader {
  uint32_t type, flags;
  uint64_t offset, vaddr, paddr, filesz, memsz, align;
};
static_assert(sizeof(ElfHeader) == 64 && sizeof(ProgramHeader) == 56);

bool contains(uint64_t offset, uint64_t length, uint64_t size) {
  return offset <= size && length <= size - offset;
}

class GuestMemory {
public:
  char *base = static_cast<char *>(mmap(nullptr, GuestSize, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0));
  uint64_t entry {};
  std::vector<ProgramHeader> segments;

  ~GuestMemory() {
    if (base != MAP_FAILED) {
      munmap(base, GuestSize);
    }
  }

  const ProgramHeader *find(uint64_t address, uint64_t size, uint32_t flag) const {
    for (const auto &segment : segments) {
      if ((segment.flags & flag) && address >= segment.vaddr &&
          contains(address - segment.vaddr, size, segment.memsz)) {
        return &segment;
      }
    }
    return nullptr;
  }

  bool load(const void *bytes, size_t length) {
    if (base == MAP_FAILED || !bytes || length < sizeof(ElfHeader)) {
      return false;
    }
    ElfHeader header;
    memcpy(&header, bytes, sizeof(header));
    if (memcmp(header.ident, "\x7f" "ELF\x02\x01\x01", 7) || header.type != 2 ||
        header.machine != 62 || header.version != 1 || header.ehsize != sizeof(header) ||
        header.phentsize != sizeof(ProgramHeader) ||
        !contains(header.phoff, size_t(header.phnum) * sizeof(ProgramHeader), length)) {
      return false;
    }

    const auto *file = static_cast<const char *>(bytes);
    const size_t page = getpagesize();
    for (unsigned i = 0; i < header.phnum; ++i) {
      ProgramHeader segment;
      memcpy(&segment, file + header.phoff + i * sizeof(segment), sizeof(segment));
      if (segment.type == 2 || segment.type == 3) { // PT_DYNAMIC, PT_INTERP
        return false;
      }
      if (segment.type != 1 || !segment.memsz) { // PT_LOAD
        continue;
      }
      if (!(segment.flags & 4) || ((segment.flags & 3) == 3) || segment.vaddr < page ||
          segment.filesz > segment.memsz ||
          !contains(segment.offset, segment.filesz, length) ||
          !contains(segment.vaddr, segment.memsz, GuestSize - StackSize - page)) {
        return false;
      }
      const auto firstPage = segment.vaddr & ~(page - 1);
      const auto endPage = (segment.vaddr + segment.memsz + page - 1) & ~(page - 1);
      for (const auto &previous : segments) {
        const auto previousFirst = previous.vaddr & ~(page - 1);
        const auto previousEnd = (previous.vaddr + previous.memsz + page - 1) & ~(page - 1);
        if (firstPage < previousEnd && previousFirst < endPage) {
          return false;
        }
      }
      char *destination = base + firstPage;
      const size_t rounded = endPage - firstPage;
      if (mprotect(destination, rounded, PROT_READ | PROT_WRITE) != 0) {
        return false;
      }
      memcpy(base + segment.vaddr, file + segment.offset, segment.filesz);
      if (!(segment.flags & 2) && mprotect(destination, rounded, PROT_READ) != 0) {
        return false;
      }
      segments.push_back(segment);
    }
    entry = header.entry;
    return find(entry, 1, 1) && mprotect(base + GuestSize - StackSize, StackSize, PROT_READ | PROT_WRITE) == 0;
  }
};

class HelloSyscalls final : public FEXCore::HLE::SyscallHandler {
public:
  HelloSyscalls(const GuestMemory &memory, std::span<char> output) : memory(memory), output(output) {}

  void HandleSyscall(FEXCore::Core::CpuStateFrame *frame) override {
    using namespace FEXCore::X86State;
    auto &regs = frame->State.gregs;
    // Le traducteur livre RIP sur SYSCALL et RCX sur l’instruction suivante.
    frame->State.rip = regs[REG_RCX];
    switch (regs[REG_RAX]) {
    case 1: {
      const uint64_t address = regs[REG_RSI], count = regs[REG_RDX];
      if (regs[REG_RDI] != 1) {
        regs[REG_RAX] = -EBADF;
      } else if (count && !memory.find(address, count, 4)) {
        regs[REG_RAX] = -EFAULT;
      } else {
        const size_t written = std::min<uint64_t>(count, output.size() - used - 1);
        if (written) {
          memcpy(output.data() + used, memory.base + address, written);
        }
        used += written;
        output[used] = '\0';
        regs[REG_RAX] = written;
      }
      return;
    }
    case 60:
      status = regs[REG_RDI] & 255;
      frame->State.rip = 0;
      return;
    default:
      regs[REG_RAX] = -ENOSYS;
    }
  }

  FEXCore::HLE::ExecutableRangeInfo QueryGuestExecutableRange(FEXCore::Core::InternalThreadState *, uint64_t address) override {
    if (const auto *segment = memory.find(address, 1, 1)) {
      return {segment->vaddr, segment->memsz, false};
    }
    return {};
  }

  std::optional<FEXCore::ExecutableFileSectionInfo> LookupExecutableFileSection(FEXCore::Core::InternalThreadState *, uint64_t) override {
    return std::nullopt;
  }

  int status = -1;

private:
  const GuestMemory &memory;
  std::span<char> output;
  size_t used {};
};

std::mutex runMutex;
FHCodeArena *activeArena;
size_t publications;

void *allocateCode(size_t size) {
  FHCodeSlice slice {};
  return fh_arena_allocate(activeArena, size, getpagesize(), &slice) ? slice.rx : nullptr;
}

void *writableCode(const void *address, size_t size) {
  const auto rx = reinterpret_cast<uintptr_t>(address);
  if (rx < activeArena->rx || !contains(rx - activeArena->rx, size, activeArena->used)) {
    std::abort();
  }
  return reinterpret_cast<void *>(activeArena->rw + (rx - activeArena->rx));
}

void publishCode(void *rx, size_t size) {
  fh_slice_publish({rx, writableCode(rx, size), size});
  ++publications;
}

FEXCore::CodeArena::Hooks hooks {allocateCode, writableCode, publishCode, 128 * 1024};
}

int fh_run_hello(FHCodeArena *arena, const void *elf, size_t length, char *output, size_t capacity) {
  if (!output || !capacity) {
    return -1;
  }
  std::lock_guard lock(runMutex);
  output[0] = '\0';
  if (!arena || arena->used || arena->size < FH_HELLO_ARENA_SIZE || !arena->rx || !arena->rw) {
    snprintf(output, capacity, "Arène RX/RW insuffisante ou déjà utilisée.");
    return -1;
  }
  GuestMemory memory;
  if (!memory.load(elf, length)) {
    snprintf(output, capacity, "ELF statique invalide ou non pris en charge.");
    return -1;
  }

  activeArena = arena;
  publications = 0;
  FEXCore::CodeArena::Active = &hooks;
  FEXCore::GuestBase = reinterpret_cast<uintptr_t>(memory.base);
  FEXCore::GuestSize = GuestSize;
  FEXCore::Config::Initialize();
  FEXCore::Config::Set(FEXCore::Config::CONFIG_IS64BIT_MODE, "1");
  FEXCore::Config::Set(FEXCore::Config::CONFIG_ENABLECODECACHINGWIP, "0");
  FEXCore::Config::Set(FEXCore::Config::CONFIG_DISKCACHE, "0");
  FEXCore::Config::Set(FEXCore::Config::CONFIG_MONOHACKS, "0");

  HelloSyscalls syscalls(memory, {output, capacity});
  FEXCore::SignalDelegator signals;
  {
    FEXCore::HostFeatures features {};
    features.CPUMIDRs.assign(1, 0x61000000u);
    features.ProcessPID = getpid();
    auto context = FEXCore::Context::Context::CreateNewContext(features);
    context->SetSignalDelegator(&signals);
    context->SetSyscallHandler(&syscalls);
    if (context->InitCore()) {
      FEXCore::Core::CPUState state {};
      FEXCore::Core::CPUState::gdt_segment gdt[32] {};
      state.segment_arrays[FEXCore::Core::CPUState::SEGMENT_ARRAY_INDEX_GDT] = gdt;
      state.segment_arrays[FEXCore::Core::CPUState::SEGMENT_ARRAY_INDEX_LDT] = gdt;
      state.cs_idx = 0x33;
      auto *cs = FEXCore::Core::CPUState::GetSegmentFromIndex(state, state.cs_idx);
      cs->L = 1;
      FEXCore::Core::CPUState::SetGDTLimit(cs, 0xFFFFF);
      state.rip = memory.entry;
      state.gregs[FEXCore::X86State::REG_RSP] = GuestSize - 16;
      if (auto *thread = context->CreateThread(&state)) {
        context->ExecuteThread(thread);
        context->DestroyThread(thread);
      }
    }
  }
  fprintf(stderr, "FexHello: FEXCore, %zu publications RX/RW, statut invité %d\n", publications, syscalls.status);
  FEXCore::Config::Shutdown();
  FEXCore::GuestBase = 0;
  FEXCore::GuestSize = 0;
  FEXCore::CodeArena::Active = nullptr;
  activeArena = nullptr;

  if (syscalls.status < 0) {
    snprintf(output, capacity, "FEXCore a interrompu l’exécution (initialisation ou cache de code saturé).\n");
  }
  return syscalls.status;
}
