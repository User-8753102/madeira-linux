#include "App/HelloGuest.h"

#include <cstdio>
#include <fstream>
#include <iterator>
#include <mach/mach.h>
#include <vector>

int main(int argc, char **argv) {
  if (argc != 2) {
    fprintf(stderr, "Usage : %s hello\n", argv[0]);
    return 2;
  }
  std::ifstream file(argv[1], std::ios::binary);
  const std::vector<char> elf(std::istreambuf_iterator<char> {file}, {});
  const size_t size = FH_HELLO_ARENA_SIZE;
  vm_address_t rx = 0;
  if (vm_allocate(mach_task_self(), &rx, size, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
    return 2;
  }
  if (vm_protect(mach_task_self(), rx, size, FALSE, VM_PROT_READ | VM_PROT_EXECUTE) != KERN_SUCCESS) {
    vm_deallocate(mach_task_self(), rx, size);
    return 2;
  }
  FHCodeArena arena {};
  if (const char *error = fh_arena_open_error(&arena, reinterpret_cast<void *>(rx), size, nullptr, 0)) {
    fprintf(stderr, "%s\n", error);
    return 2;
  }
  char output[512];
  int status = fh_run_hello(&arena, elf.data(), elf.size(), output, sizeof(output));
  fputs(output, status < 0 ? stderr : stdout);
  fh_arena_close(&arena);
  return status < 0 ? 2 : status;
}
