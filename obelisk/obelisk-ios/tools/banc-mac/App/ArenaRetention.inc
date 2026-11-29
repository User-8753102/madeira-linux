struct RetentionThread {
  uintptr_t current = 0;
  std::vector<uintptr_t> signals;
  mach_port_t port = MACH_PORT_NULL;
  uint64_t entered = 0, lastExit = 0, nr = 0, operation = 0;
  bool timeout = false, inSyscall = false;
  int tid = 0;
  std::string name = "?";
};
std::map<const void*, RetentionThread> retentionThreads;

extern "C" bool obh_retention_enabled() {
  static const bool enabled = [] {
    const char *value = getenv("OBH_ARENA_RETENTION");
    return censusOn() && value && strcmp(value, "1") == 0;
  }();
  return enabled;
}

extern "C" void obh_retention_held(const void *thread, const void *current,
                                   const void *const *signals, size_t count) {
  std::lock_guard<std::mutex> lock(arenaLock);
  auto &entry = retentionThreads[thread];
  entry.current = reinterpret_cast<uintptr_t>(current);
  entry.signals.clear();
  for (size_t i = 0; i < count; ++i)
    entry.signals.push_back(reinterpret_cast<uintptr_t>(signals[i]));
}

extern "C" void obh_retention_end(const void *thread) {
  std::lock_guard<std::mutex> lock(arenaLock);
  const auto it = retentionThreads.find(thread);
  if (it == retentionThreads.end()) return;
  if (it->second.port) mach_port_deallocate(mach_task_self(), it->second.port);
  retentionThreads.erase(it);
}

extern "C" void obh_retention_syscall(const void *thread, int tid, const char *name,
                                      uint64_t nr, uint64_t operation, bool timeout, bool enter) {
  const uint64_t now = retentionNow();
  std::lock_guard<std::mutex> lock(arenaLock);
  auto &entry = retentionThreads[thread];
  entry.inSyscall = enter;
  if (!enter) {
    entry.lastExit = now;
    return;
  }
  if (!entry.port) entry.port = mach_thread_self();
  entry.tid = tid;
  if (name && *name) entry.name = name;
  entry.nr = nr;
  entry.operation = operation;
  entry.timeout = timeout;
  entry.entered = now;
}

void retentionSnapshot(double elapsed) {
  struct Sample {
    RetentionThread thread;
    std::vector<std::pair<uintptr_t, const char*>> held;
  };
  std::vector<Sample> samples;
  std::map<uintptr_t, CensusBlock> retired;
  std::vector<std::pair<uintptr_t, size_t>> generations;
  const uint64_t now = retentionNow();
  {
    std::lock_guard<std::mutex> lock(arenaLock);
    for (const auto &[address, block] : censusOwners) {
      const auto &name = censusByContext.at(block.owner).name;
      if (name == "RocketLeague.exe" || name == "RocketLeague.ex") {
        generations.emplace_back(address, block.size);
        if (block.retiredNs) retired.emplace(address, block);
      }
    }
    for (const auto &[identity, entry] : retentionThreads) {
      Sample sample {entry, {}};
      if (retired.contains(entry.current)) sample.held.emplace_back(entry.current, "current");
      for (uintptr_t address : entry.signals)
        if (retired.contains(address)) sample.held.emplace_back(address, "signal");
      if (sample.held.empty()) continue;
      if (entry.port &&
          mach_port_mod_refs(mach_task_self(), entry.port, MACH_PORT_RIGHT_SEND, 1) != KERN_SUCCESS)
        sample.thread.port = MACH_PORT_NULL;
      samples.push_back(std::move(sample));
    }
  }
  for (const auto &[address, block] : retired)
    fprintf(stderr, "[jit-retired] t=%.3f base=%lx owner=%llu bytes=%zu age=%.6f\n",
            elapsed, (unsigned long)address, (unsigned long long)block.owner, block.size,
            static_cast<double>(now >= block.retiredNs ? now - block.retiredNs : 0) / 1e9);
  for (const auto &sample : samples) {
    const auto &entry = sample.thread;
    uintptr_t pc = 0, pcGeneration = 0;
    if (entry.port) {
      arm_thread_state64_t regs {};
      mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
      if (thread_get_state(entry.port, ARM_THREAD_STATE64, reinterpret_cast<thread_state_t>(&regs), &count) == KERN_SUCCESS)
        pc = arm_thread_state64_get_pc(regs);
      mach_port_deallocate(mach_task_self(), entry.port);
    }
    for (const auto &[address, size] : generations)
      if (pc >= address && pc - address < size) { pcGeneration = address; break; }
    const char *state = entry.inSyscall ? "syscall" : pcGeneration ? "jit" : pc ? "host" : "unknown";
    const uint64_t from = entry.inSyscall ? entry.entered : entry.lastExit;
    const double delay = from && now >= from ? static_cast<double>(now - from) / 1e9 : -1;
    for (const auto &[address, kind] : sample.held)
      fprintf(stderr, "[jit-holder] t=%.3f base=%lx ref=%s tid=%d state=%s nr=%llu op=%llu timeout=%d delay=%.6f current=%lx pc=%lx pcgen=%lx name=%s\n",
              elapsed, (unsigned long)address, kind, entry.tid, state, (unsigned long long)entry.nr,
              (unsigned long long)entry.operation, entry.timeout, delay, (unsigned long)entry.current,
              (unsigned long)pc, (unsigned long)pcGeneration, entry.name.c_str());
  }
}
