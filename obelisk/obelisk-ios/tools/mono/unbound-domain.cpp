// SPDX-License-Identifier: MIT
#include "GuestRead.h"
#include <lkd/lkd.h>

#include <cstdlib>
#include <cerrno>
#include <cstdio>
#include <thread>

extern "C" void lkd_usermem_set_check_fn(int (*check)(uint64_t, size_t, int));

#define CHECK(condition) do { \
  if (!(condition)) { \
    std::fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); \
    std::abort(); \
  } \
} while (false)

int main() {
  char host = 'a';
  const auto address = reinterpret_cast<uintptr_t>(&host);
  lkd_usermem_set_check_fn([](uint64_t, size_t, int) { return 0; });

#ifdef LKD_MONO_PROCESS
  FEXCore::GuestBase = lkd_guest_base = address;
  FEXCore::GuestSize = lkd_guest_size = sizeof(host);
  CHECK(FEXCore::G2H(0) == &host);
  CHECK(lkd_g2h(0) == &host);
  CHECK(!FEXCore::GuestRangeValid(0, 2));
  CHECK(lkd_user_write(0, "b", 1) == 0);
  CHECK(host == 'b');
  char bound_value = 'x';
  CHECK(ReadGuest(0, &bound_value, 1));
  CHECK(bound_value == 'b');
  char crossing[2] {'x', 'y'};
  CHECK(!ReadGuest(0, crossing, sizeof crossing));
  CHECK(crossing[0] == 'x' && crossing[1] == 'y');

  std::thread unbound([&] {
    CHECK(!FEXCore::DomainActive());
    CHECK(!lkd_domain_active());
    CHECK(!FEXCore::GuestRangeValid(address));
    CHECK(!FEXCore::GuestRangeValid(0));
    CHECK(FEXCore::G2H(address) == nullptr);
    CHECK(FEXCore::H2G(&host) == UINT64_MAX);
    CHECK(lkd_g2h(address) == nullptr);
    char value = 'x';
    CHECK(!ReadGuest(address, &value, 1));
    CHECK(value == 'x');
    CHECK(lkd_user_read(address, &value, 1) == -EFAULT);
    CHECK(value == 'x');
    CHECK(lkd_user_write(address, &value, 1) == -EFAULT);
  });
  unbound.join();
  CHECK(host == 'b');
  CHECK(FEXCore::G2H(0) == &host);

  // Install the same configuration that BindMonoHost and ActivateGuestDomain use.
  char other = 'c';
  int64_t first_table[] {static_cast<int64_t>(address)};
  int64_t second_table[] {static_cast<int64_t>(reinterpret_cast<uintptr_t>(&other)), 0};
  const FEXCore::GuestSlotConfig first {
    .Table = reinterpret_cast<uint64_t>(first_table),
    .PoolBase = address,
    .HostToGuest = [](uint64_t host_address, uint64_t* guest_address) {
      if (host_address != FEXCore::GuestSlotPoolBase) return false;
      *guest_address = 0;
      return true;
    },
    .Shift = 25,
    .RevBits = 9,
  };
  const FEXCore::GuestSlotConfig second {
    .Table = reinterpret_cast<uint64_t>(second_table),
    .PoolBase = reinterpret_cast<uint64_t>(&other),
    .HostToGuest = first.HostToGuest,
    .Shift = 30,
    .RevBits = 10,
  };
  const auto install_slots = [](const FEXCore::GuestSlotConfig& config) {
    FEXCore::InstallGuestSlotConfig(config);
    lkd_guest_slot_table = reinterpret_cast<const int64_t*>(config.Table);
    lkd_guest_slot_shift = config.Shift;
  };
  install_slots(first);
  CHECK(FEXCore::G2H(0) == &host);
  CHECK(FEXCore::H2G(&host) == 0);
  std::thread another_domain([&] {
    CHECK(FEXCore::GuestSlotTable == 0 && FEXCore::GuestSlotH2G == nullptr);
    CHECK(lkd_guest_slot_table == nullptr);
    install_slots(second);
    CHECK(FEXCore::GuestSize == 0 && lkd_guest_size == 0);
    CHECK(FEXCore::DomainActive() && lkd_domain_active());
    CHECK(FEXCore::GuestRangeValid(0));
    CHECK(FEXCore::G2H(0) == &other);
    CHECK(lkd_g2h(0) == &other);
    CHECK(FEXCore::H2G(&other) == 0);
    CHECK(lkd_g2h(1ULL << 30) == nullptr);
    CHECK(!FEXCore::GuestRangeValid((1ULL << 30) - 1, 2));
    char crossing_slots[2] {'x', 'y'};
    CHECK(lkd_user_read((1ULL << 30) - 1, crossing_slots, 2) == -EFAULT);
    CHECK(crossing_slots[0] == 'x' && crossing_slots[1] == 'y');
    CHECK(FEXCore::GuestSlotShift == 30 && FEXCore::GuestSlotRevBits == 10);
    char value = 'x';
    CHECK(ReadGuest(0, &value, 1) && value == 'c');
    value = 'x';
    CHECK(lkd_user_read(0, &value, 1) == 0 && value == 'c');
    CHECK(lkd_user_write(0, "d", 1) == 0 && other == 'd');
    install_slots({});
    CHECK(!FEXCore::DomainActive() && !lkd_domain_active());
  });
  another_domain.join();
  CHECK(FEXCore::GuestSlotTable == first.Table);
  CHECK(FEXCore::GuestSlotShift == 25 && FEXCore::GuestSlotRevBits == 9);
  CHECK(FEXCore::G2H(0) == &host);
  install_slots(second);
  CHECK(FEXCore::G2H(0) == &other);
  CHECK(FEXCore::H2G(&other) == 0);
  install_slots({});
  CHECK(FEXCore::GuestSlotTable == 0 && lkd_guest_slot_table == nullptr);
  CHECK(FEXCore::G2H(0) == &host);
  std::puts("ON : table active sans taille, tables distinctes entre threads, commutation et retour au mode linéaire");
  std::puts("ON : thread non rattaché refusé, domaine du parent intact");
#else
  CHECK(FEXCore::DomainActive() && lkd_domain_active());
  CHECK(FEXCore::G2H(address) == &host);
  CHECK(lkd_g2h(address) == &host);
  char value = 'x';
  CHECK(ReadGuest(address, &value, 1));
  CHECK(value == 'a');
  CHECK(lkd_user_write(address, "b", 1) == 0);
  CHECK(host == 'b');
  std::puts("OFF : traduction identité et écriture historique conservées");
#endif
}
