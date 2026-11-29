#pragma once
#include <stddef.h>

typedef void *(*obh_rx_prepare_fn)(void *address, size_t bytes);
int obh_probe_jit(const char *log_path, obh_rx_prepare_fn prepare);
