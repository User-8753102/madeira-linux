// SPDX-License-Identifier: MIT
#pragma once
#include <pthread.h>

constexpr size_t GuestWorkerStackBytes = 8UL << 20;
constexpr size_t HostHelperStackBytes = 512UL << 10;

inline int CreateHostThread(pthread_t* Thread, size_t StackBytes, void* (*Entry)(void*), void* Arg) {
  pthread_attr_t Attr;
  int Error = pthread_attr_init(&Attr);
  if (Error) return Error;
  Error = pthread_attr_setstacksize(&Attr, StackBytes);
  if (!Error) Error = pthread_create(Thread, &Attr, Entry, Arg);
  pthread_attr_destroy(&Attr);
  return Error;
}
