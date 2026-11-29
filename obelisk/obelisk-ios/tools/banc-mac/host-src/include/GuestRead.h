// SPDX-License-Identifier: MIT
#pragma once

#include <FEXCore/Utils/GuestBase.h>

#include <mach/mach.h>
#include <mach/mach_vm.h>

inline bool ReadGuest(uint64_t Gva, void* Out, size_t Len) {
  if (!FEXCore::GuestRangeValid(Gva, Len)) return false;
  const auto* Host = FEXCore::G2H(Gva);
  if (!Host) return false;

  mach_vm_size_t Got = 0;
  return mach_vm_read_overwrite(mach_task_self(), reinterpret_cast<mach_vm_address_t>(Host), Len,
                                reinterpret_cast<mach_vm_address_t>(Out), &Got) == KERN_SUCCESS &&
         Got == Len;
}
