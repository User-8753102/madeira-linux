// All state below is protected by arenaLock. Build a snapshot under the lock,
// then write it outside the lock so diagnostics do not serialize guest I/O.
struct CensusEntry {
  size_t live = 0, allocs = 0, allocBytes = 0, frees = 0;
  size_t generations = 0, retired = 0, generationFrees = 0;
  size_t latestGeneration = 0;
  unsigned pid = 0;
  bool ended = false;
  std::string name = "?";
  uint64_t lastActivity = 0;
  std::array<std::pair<uint64_t, uint64_t>, 60> emitted {};
};
struct CensusBlock {
  size_t size;
  uint64_t owner = 0;
  bool generation = false;
  uint64_t retiredNs = 0;
};
std::map<uintptr_t, CensusBlock> censusOwners;
std::map<uint64_t, CensusEntry> censusByContext;
std::map<const void *, uint64_t> censusContextIds;
uint64_t nextCensusId = 1;

bool censusOn() {
  static const bool on = [] { const char *e = getenv("OBH_ARENA_CENSUS"); return e && *e == '1'; }();
  return on;
}
uint64_t censusSecond() {
  return static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::seconds>(
    std::chrono::steady_clock::now().time_since_epoch()).count());
}
uint64_t censusId(const void *context) {
  auto [entry, added] = censusContextIds.try_emplace(context, nextCensusId);
  if (added) ++nextCensusId;
  return entry->second;
}

void censusAlloc(uintptr_t at, size_t size) {
  censusOwners.emplace(at, CensusBlock {size});
  auto &entry = censusByContext[0];
  entry.live += size;
  ++entry.allocs;
  entry.allocBytes += size;
}

void censusFree(uintptr_t at) {
  auto it = censusOwners.find(at);
  if (it == censusOwners.end()) return;
  auto &entry = censusByContext[it->second.owner];
  entry.live -= it->second.size;
  ++entry.frees;
  if (it->second.generation) ++entry.generationFrees;
  censusOwners.erase(it);
}

extern "C" void obh_census_generation(const void *context, const void *address) {
  if (!censusOn()) return;
  std::lock_guard<std::mutex> lock(arenaLock);
  auto found = censusOwners.find(reinterpret_cast<uintptr_t>(address));
  if (found == censusOwners.end()) return;
  auto &block = found->second;
  auto &unknown = censusByContext[0];
  unknown.live -= block.size;
  --unknown.allocs;
  unknown.allocBytes -= block.size;
  block.owner = censusId(context);
  block.generation = true;
  auto &owner = censusByContext[block.owner];
  owner.live += block.size;
  ++owner.allocs;
  owner.allocBytes += block.size;
  owner.latestGeneration = block.size;
  ++owner.generations;
}

uint64_t retentionNow() {
  return static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(
    std::chrono::steady_clock::now().time_since_epoch()).count());
}

extern "C" void obh_census_retire(const void *context, const void *address) {
  if (!censusOn()) return;
  std::lock_guard<std::mutex> lock(arenaLock);
  ++censusByContext[censusId(context)].retired;
  auto block = censusOwners.find(reinterpret_cast<uintptr_t>(address));
  if (block != censusOwners.end()) block->second.retiredNs = retentionNow();
}

extern "C" void obh_census_name(const void *context, const char *name, unsigned pid) {
  if (!censusOn()) return;
  std::lock_guard<std::mutex> lock(arenaLock);
  auto &entry = censusByContext[censusId(context)];
  if (pid) entry.pid = pid;
  if (name && *name && entry.name != "RocketLeague.exe") entry.name = name;
  entry.lastActivity = censusSecond();
}

extern "C" void obh_census_end(const void *context) {
  if (!censusOn()) return;
  std::lock_guard<std::mutex> lock(arenaLock);
  auto it = censusContextIds.find(context);
  if (it == censusContextIds.end()) return;
  censusByContext[it->second].ended = true;
  censusContextIds.erase(it);
}

extern "C" void obh_census_compiled(const void *context, size_t bytes) {
  if (!censusOn()) return;
  const uint64_t second = censusSecond();
  std::lock_guard<std::mutex> lock(arenaLock);
  auto &entry = censusByContext[censusId(context)];
  entry.lastActivity = second;
  auto &bucket = entry.emitted[second % entry.emitted.size()];
  if (bucket.first != second) bucket = {second, 0};
  bucket.second += bytes;
}

#include "ArenaRetention.inc"

void censusSnapshot(double elapsed) {
  std::vector<std::pair<uint64_t, CensusEntry>> rows;
  size_t largest = 0, free = 0, fragments = 0, used = 0;
  const uint64_t second = censusSecond();
  if (obh_retention_enabled()) retentionSnapshot(elapsed);
  {
    std::lock_guard<std::mutex> lock(arenaLock);
    for (const auto &[id, entry] : censusByContext)
      if (entry.live || !entry.ended || entry.lastActivity + 60 >= second) rows.emplace_back(id, entry);
    used = usedBytes;
    for (int i = 0; i < regionCount; ++i)
      for (const auto &[offset, length] : regions[i].freeBlocks) {
        free += length;
        largest = std::max(largest, length);
        ++fragments;
      }
  }
  fprintf(stderr, "[arène-recensement] t=%.3f used=%zu free=%zu largest=%zu fragments=%zu fragmentation=%.6f\n",
          elapsed, used, free, largest, fragments, free ? 1.0 - static_cast<double>(largest) / free : 0.0);
  for (const auto &[id, entry] : rows) {
    uint64_t compiled = 0;
    for (const auto &[bucketSecond, bytes] : entry.emitted)
      if (bucketSecond + 60 > second) compiled += bytes;
    const char *state = id == 0 ? "unknown" : entry.ended ? "ended" :
      entry.lastActivity + 60 > second ? "observed" : "quiet";
    fprintf(stderr, "[arène-contexte] t=%.3f id=%llu pid=%u state=%s live=%zu gen=%zu retired=%zu freed=%zu last_gen=%zu emitted60=%llu name=%s\n",
            elapsed, (unsigned long long)id, entry.pid, state, entry.live, entry.generations, entry.retired,
            entry.generationFrees, entry.latestGeneration, (unsigned long long)compiled, entry.name.c_str());
  }
}
