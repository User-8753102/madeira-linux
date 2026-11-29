// ObeliskHello · J3.1 : fexdarwin + LKD (mono, tranches, fichier swap) dans une app iOS.
// L'app prépare une région RX via StikDebug, l'ouvre en arène (alias RW), puis appelle
// fexdarwin_main() comme le ferait fexdarwin-run sur macOS.
#include "Engine.h"
#include "CodeArena.h"

#include <FEXCore/Utils/CodeArena.h>

#include <fcntl.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <dirent.h>
#include <dispatch/dispatch.h>
#include <sys/resource.h>
#include <TargetConditionals.h>
#if TARGET_OS_IOS
#include <os/proc.h>
#endif
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <tuple>
#include <atomic>
#include <map>
#include <mutex>
#include <string>
#include <vector>

// main() de fexdarwin compilé avec -Dmain=fexdarwin_main : symbole C++.
int fexdarwin_main(int argc, char **argv);

// Compteur d'images de wsd-ios. Définition faible pour le banc Mac sans rendu : WsdServer.m la remplace.
extern "C" __attribute__((weak)) void wsd_ios_stats(unsigned *, unsigned *, unsigned *) {}
extern "C" __attribute__((weak)) uint64_t wsd_ios_take_max_frame_ns(void) { return 0; }
extern "C" __attribute__((weak)) void obh_metal_counters(uint64_t *libraries, uint64_t *pipelines) { *libraries = *pipelines = 0; }

namespace {
// L'arène JIT peut compter plusieurs régions préparées par StikDebug : sur iPhone, une région de plus de
// 1152 Mio arrive à une adresse où le JIT ne s'exécute pas (8 novembre). Les régions ne changent plus
// après leur ouverture, avant le lancement de l'invité.
struct Region {
  FHCodeArena arena;
  // Blocs libres (décalage -> taille), en pages hôtes. FEX rend ses tampons par Hooks::Free (fex-arene-free).
  std::map<size_t, size_t> freeBlocks;
};
constexpr int maxRegions = 8;
Region regions[maxRegions];
int regionCount;
FHCodeArena &arena = regions[0].arena; // première région (banc Mac : la seule)
int logFd = -1;
void *probePressure = MAP_FAILED;
size_t probePressureBytes = 0;
std::mutex arenaLock;
size_t usedBytes, peakUsedBytes;
void (*exitCleanup)(void);

uint64_t footprint();
size_t configuredCap = 8u << 20;
// Banc Mac (OBH_MAC_UNCAPPED=1) ou essai iPhone (OBH_UNCAPPED=1) : tampons bornés par le plus grand bloc libre seulement.
bool uncappedCode;
std::atomic<uint64_t> codeBlocks {0}; // tampons de code attribués (rotations et agrandissements), pour le relevé
std::atomic<bool> profiling {false}; // échantillonneur OBH_PROFILE (plus bas)

size_t pageUp(size_t n) { return (n + vm_page_size - 1) & ~(size_t)(vm_page_size - 1); }

size_t arenaTotal() {
  size_t total = 0;
  for (int i = 0; i < regionCount; i++) total += regions[i].arena.size;
  return total;
}

Region *regionOf(uintptr_t rx, size_t size) {
  for (int i = 0; i < regionCount; i++) {
    const FHCodeArena &a = regions[i].arena;
    if (rx >= a.rx && rx - a.rx <= a.size && size <= a.size - (rx - a.rx)) return &regions[i];
  }
  return nullptr;
}

// Recensement de l'arène par processus invité (15 nov., OBH_ARENA_CENSUS=1). Le nom vient de FEXCore (obh_ctx_limit, même
// thread) ; les blocs alloués hors d'un agrandissement de génération (dispatchers, premiers tampons) comptent sous « (autre) ».
extern "C" __attribute__((weak)) const char *obh_ctx_current_name(void) { return nullptr; }
struct CensusEntry { uint64_t live = 0, allocs = 0, frees = 0, allocBytes = 0; };
std::map<uintptr_t, std::pair<size_t, std::string>> censusOwners;
std::map<std::string, CensusEntry> censusByName;
bool censusOn() { static const bool on = [] { const char *e = getenv("OBH_ARENA_CENSUS"); return e && *e == '1'; }(); return on; }
void censusAlloc(uintptr_t at, size_t size) {
  const char *n = obh_ctx_current_name();
  std::string name = n ? n : "(autre)";
  censusOwners[at] = {size, name};
  auto &e = censusByName[name];
  e.live += size; e.allocs++; e.allocBytes += size;
}
void censusFree(uintptr_t at) {
  auto it = censusOwners.find(at);
  if (it == censusOwners.end()) return;
  auto &e = censusByName[it->second.second];
  e.live -= it->second.first; e.frees++;
  censusOwners.erase(it);
}

void *allocateCodeBlock(size_t size, size_t minimum, size_t *actual) {
  std::lock_guard<std::mutex> g(arenaLock);
  size = pageUp(size);
  size_t largest = 0, freeTotal = 0;
  for (int i = 0; i < regionCount; i++)
    for (const auto &[offset, length] : regions[i].freeBlocks) {
      largest = std::max(largest, length);
      freeTotal += length;
    }
  if (actual) {
    // Laisser de la place aux rotations des autres domaines pendant que leurs anciennes
    // générations sont encore en cours d'exécution ou retenues par un thread endormi.
    size_t limit = std::min(configuredCap, std::max(size_t{4} << 20, freeTotal / 16));
    // Essai du 15 nov. (OBH_GAME_GENERATION=1) : au menu de RL, la règle freeTotal/16 bornait les générations du jeu à
    // ~20-28 Mio (~350 Mio libres), d'où ~10 générations jetées par seconde et ~80 % du temps en compilation.
    // Seul le contexte du jeu demande plus de 8 Mio (les autres sont plafonnés par OBH_CONTEXT_CAPS) : il peut prendre
    // jusqu'au plafond configuré, en laissant 96 Mio libres aux autres contextes.
    static const bool gameGeneration = [] { const char *e = getenv("OBH_GAME_GENERATION"); return e && *e == '1'; }();
    if (gameGeneration && size > (size_t{8} << 20)) {
      constexpr size_t reserve = size_t{96} << 20;
      if (freeTotal > reserve) limit = std::max(limit, std::min(configuredCap, freeTotal - reserve));
    }
    if (uncappedCode) {
      // Essai iPhone du 11 novembre : sans plafond, l'arène de 1408 Mio s'est remplie à 512 Kio près (arrêt à 736 s,
      // 33 i/s au menu). On garde une réserve de 64 Mio pour les nouveaux contextes et les tampons de taille fixe,
      // et un tampon ne dépasse pas 256 Mio. Sous la réserve, la taille retombe au minimum demandé par FEX.
      constexpr size_t reserve = size_t{64} << 20, ceiling = size_t{256} << 20;
      limit = freeTotal > reserve ? std::min(ceiling, freeTotal - reserve) : 0;
    }
    size = std::max(pageUp(minimum), std::min({size, largest, limit}));
    size &= ~(size_t(vm_page_size) - 1);
  }
  // Meilleur ajustement sur toutes les régions : le plus petit bloc libre suffisant.
  Region *best = nullptr;
  std::map<size_t, size_t>::iterator it;
  for (int i = 0; i < regionCount; i++) {
    auto &blocks = regions[i].freeBlocks;
    for (auto c = blocks.begin(); c != blocks.end(); ++c)
      if (c->second >= size && (!best || c->second < it->second)) { best = &regions[i]; it = c; }
  }
  if (best) {
    size_t offset = it->first, rest = it->second - size;
    best->freeBlocks.erase(it);
    if (rest) best->freeBlocks[offset + size] = rest;
    usedBytes += size;
    if (usedBytes > peakUsedBytes) peakUsedBytes = usedBytes;
    if (actual) *actual = size;
    codeBlocks.fetch_add(1, std::memory_order_relaxed);
    if (censusOn()) censusAlloc(best->arena.rx + offset, size);
    return reinterpret_cast<void *>(best->arena.rx + offset);
  }
  // Aucun bloc assez grand : les générations encore référencées restent exécutables.
  fprintf(stderr, "[obelisk-hello] arène JIT épuisée (%zu Mio, %d régions) : %zu Kio demandés, %zu Kio utilisés, "
                  "%zu Kio libres dont plus grand bloc %zu Kio, phys_footprint %.1f Mio : arrêt de l'essai\n",
          arenaTotal() >> 20, regionCount, size / 1024, usedBytes / 1024, freeTotal / 1024, largest / 1024,
          footprint() / 1048576.0);
  if (exitCleanup) exitCleanup();
  if (logFd >= 0) fsync(logFd);
  _exit(137);
}

void *allocateCode(size_t size) { return allocateCodeBlock(size, size, nullptr); }

void *allocateGeneration(size_t &size, size_t minimum) {
  return allocateCodeBlock(size, minimum, &size);
}

void freeCode(void *address, size_t size) {
  std::lock_guard<std::mutex> g(arenaLock);
  size = pageUp(size);
  Region *r = regionOf(reinterpret_cast<uintptr_t>(address), size);
  if (!r) return;
  if (censusOn()) censusFree(reinterpret_cast<uintptr_t>(address));
  size_t offset = reinterpret_cast<uintptr_t>(address) - r->arena.rx;
  auto &freeBlocks = r->freeBlocks;
  usedBytes -= size;
  // Fusion avec le bloc libre suivant, puis avec le précédent.
  auto next = freeBlocks.lower_bound(offset);
  if (next != freeBlocks.end() && offset + size == next->first) {
    size += next->second;
    next = freeBlocks.erase(next);
  }
  if (next != freeBlocks.begin()) {
    auto prev = std::prev(next);
    if (prev->first + prev->second == offset) {
      prev->second += size;
      return;
    }
  }
  freeBlocks[offset] = size;
}

void *writableCode(const void *address, size_t size) {
  const auto rx = reinterpret_cast<uintptr_t>(address);
  // Lecture sans verrou : les régions ne changent plus après le lancement.
  Region *r = regionOf(rx, size);
  if (!r) {
    fprintf(stderr, "[obelisk-hello] écriture de code hors arène : %#lx (+%zu)\n", (unsigned long)rx, size);
    abort();
  }
  return reinterpret_cast<void *>(r->arena.rw + (rx - r->arena.rx));
}

void publishCode(void *rx, size_t size) { fh_slice_publish({rx, writableCode(rx, size), size}); }

// Tampon initial de 1 Mio par contexte invité ; FEX le double quand il est plein, jusqu'à 8 Mio.
// Mesure Mac : wine cmd /c ver avec création du préfixe, arène au pic 182 Mio (326 Mio avec 16/512).
FEXCore::CodeArena::Hooks hooks {allocateCode, writableCode, publishCode, 1u << 20, freeCode, 0, allocateGeneration};

// ---- relevés ----
std::mutex stageLock;
std::string stage = "démarrage";
std::atomic<int> thermal {-1};
int swapFd = -1;

// Le fichier swap de LKD est délié dès sa création : on le retrouve par son descripteur
// (fichier ordinaire sans lien, projeté sur au moins 16 Gio).
uint64_t swapAllocated() {
  struct stat st;
  if (swapFd >= 0 && (fstat(swapFd, &st) || !S_ISREG(st.st_mode) || st.st_nlink)) swapFd = -1;
  if (swapFd < 0) {
    for (int fd = 3; fd < 4096; fd++) {
      if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_nlink == 0 && st.st_size >= (16ll << 30)) {
        swapFd = fd;
        fprintf(stderr, "[obelisk-hello] fichier swap trouvé : fd %d, %.0f Mio projetés\n", fd, st.st_size / 1048576.0);
        break;
      }
    }
    if (swapFd < 0) return 0;
  }
  return static_cast<uint64_t>(st.st_blocks) * 512;
}

uint64_t availableMemory() {
#if TARGET_OS_IOS
  return os_proc_available_memory();
#else
  return 0;
#endif
}

// mach_vm.h n'est pas fourni par le SDK iOS ; la fonction existe (fexdarwin l'utilise déjà).
extern "C" kern_return_t mach_vm_region_recurse(vm_map_read_t, mach_vm_address_t *, mach_vm_size_t *, natural_t *,
                                                vm_region_recurse_info_t, mach_msg_type_number_t *);

extern "C" kern_return_t mach_vm_protect(vm_map_t, mach_vm_address_t, mach_vm_size_t, boolean_t, vm_prot_t);

// Régions VM du processus (même compte que le garde-fou de fexdarwin, limite 200000).
uint64_t countRegions(mach_vm_address_t addr = 0, mach_vm_address_t end = UINT64_MAX) {
  uint64_t n = 0;
  while (addr < end && n < 400000) {
    mach_vm_size_t size = 0;
    natural_t depth = 0;
    vm_region_submap_short_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_SHORT_INFO_COUNT_64;
    if (mach_vm_region_recurse(mach_task_self(), &addr, &size, &depth, reinterpret_cast<vm_region_recurse_info_t>(&info),
                               &count) != KERN_SUCCESS) break;
    if (addr >= end || !size) break;
    ++n;
    addr += size;
  }
  return n;
}

// Recensement des régions hors arène JIT (OBH_REGION_CENSUS=1), toutes les 10 s : groupes par étiquette VM,
// protection, mode de partage et classe de taille, triés par croissance depuis le recensement précédent.
// Sert à trouver ce qui emballe la mémoire après le menu de Rocket League (essai du 11 novembre à 11h28).
const char *tagOrigin(unsigned tag, unsigned share) {
  switch (tag) {
  case 30: return "pile de thread";
  case 87: return "IOAccelerator (Metal)";
  case 1: case 2: case 3: case 4: case 6: case 7: case 9: case 11: return "malloc";
  case 0: return (share == 5 || share == 7) ? "partagée (fichier swap, tranches LKD, alias)" : "anonyme (tranches LKD, FEX, Wine)";
  default: return "autre";
  }
}

unsigned threadCount();

void censusRegions(double t) {
  struct Key { unsigned tag, prot, share, bucket; bool operator<(const Key &o) const {
    return std::tie(tag, prot, share, bucket) < std::tie(o.tag, o.prot, o.share, o.bucket); } };
  struct Value { uint64_t n = 0, bytes = 0; };
  static std::map<Key, Value> previous;
  std::map<Key, Value> now;
  mach_vm_address_t addr = 0;
  uint64_t total = 0;
  while (total < 600000) {
    mach_vm_size_t size = 0;
    natural_t depth = 0;
    vm_region_submap_short_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_SHORT_INFO_COUNT_64;
    if (mach_vm_region_recurse(mach_task_self(), &addr, &size, &depth, reinterpret_cast<vm_region_recurse_info_t>(&info),
                               &count) != KERN_SUCCESS || !size) break;
    bool arena = false;
    for (int i = 0; i < regionCount && !arena; i++) {
      const FHCodeArena &a = regions[i].arena;
      arena = (addr >= a.rx && addr < a.rx + a.size) || (addr >= a.rw && addr < a.rw + a.size);
    }
    if (!arena) {
      const unsigned bucket = size <= (16u << 10) ? 0 : size <= (64u << 10) ? 1 : size <= (1u << 20) ? 2 : size <= (16u << 20) ? 3 : 4;
      Value &v = now[{info.user_tag, static_cast<unsigned>(info.protection), info.share_mode, bucket}];
      v.n++;
      v.bytes += size;
      total++;
    }
    addr += size;
  }
  std::vector<std::pair<int64_t, Key>> growth;
  for (auto &[k, v] : now) growth.push_back({static_cast<int64_t>(v.n) - static_cast<int64_t>(previous[k].n), k});
  std::sort(growth.begin(), growth.end(), [](auto &a, auto &b) { return a.first > b.first; });
  static const char *buckets[] = {"≤16 Kio", "≤64 Kio", "≤1 Mio", "≤16 Mio", ">16 Mio"};
  fprintf(stderr, "[recensement] t=%.1f s : %llu régions hors arène, %u threads hôtes\n", t, (unsigned long long)total,
          threadCount());
  for (size_t i = 0; i < growth.size() && i < 8; i++) {
    const Key &k = growth[i].second;
    const Value &v = now[k];
    fprintf(stderr, "[recensement]   %+lld → %llu × tag %u (%s) prot %u partage %u %s, %.1f Mio\n", (long long)growth[i].first,
            (unsigned long long)v.n, k.tag, tagOrigin(k.tag, k.share), k.prot, k.share, buckets[k.bucket], v.bytes / 1048576.0);
  }
  previous = now;
}

const char *thermalName(int t) {
  switch (t) {
  case 0: return "nominal";
  case 1: return "correct";
  case 2: return "sérieux";
  case 3: return "critique";
  default: return "?";
  }
}
std::atomic<bool> sampling {false};
std::atomic<unsigned> peakThreads {0};
std::atomic<uint64_t> peakFootprint {0};
pthread_t sampler;
double startTime;
obh_done_fn doneFn;
void *doneContext;
std::atomic<bool> reported {false};

double now() {
  timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec / 1e9;
}

uint64_t footprint() {
  task_vm_info_data_t info {};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  return task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) == KERN_SUCCESS
             ? info.phys_footprint : 0;
}

unsigned threadCount() {
  thread_act_array_t list;
  mach_msg_type_number_t n = 0;
  if (task_threads(mach_task_self(), &list, &n) != KERN_SUCCESS) return 0;
  for (mach_msg_type_number_t i = 0; i < n; i++) mach_port_deallocate(mach_task_self(), list[i]);
  vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(list), n * sizeof *list);
  return n;
}

std::string stackSummary(unsigned *count);
std::mutex peakStacksLock;
std::string peakStacks;

// Pics à 10 Hz ; une ligne par seconde dans le journal (pour découper « Tout lancer » par essai).
void *sample(void *) {
  unsigned tick = 0;
  while (sampling.load()) {
    unsigned t = threadCount();
    if (t > peakThreads.load()) {
      peakThreads.store(t);
      std::string snap = stackSummary(nullptr);
      std::lock_guard<std::mutex> g(peakStacksLock);
      peakStacks = snap;
    }
    uint64_t f = footprint();
    if (f > peakFootprint.load()) peakFootprint.store(f);
    if (++tick % 10 == 0) {
      // Un relevé par seconde, synchronisé : après un arrêt par jetsam, la dernière ligne reste sur le disque.
      static uint64_t lastSwap, lastIn, lastOut;
      static unsigned lastPresents;
      static uint64_t lastLibs, lastPipes, regions, lastCode;
      const uint64_t codeNow = codeBlocks.load(std::memory_order_relaxed);
      if (tick % 50 == 0) regions = countRegions(); // toutes les 5 s
      if (censusOn() && tick % 50 == 0) {
        std::vector<std::pair<std::string, CensusEntry>> rows;
        size_t largest = 0;
        { std::lock_guard<std::mutex> g(arenaLock);
          rows.assign(censusByName.begin(), censusByName.end());
          for (int i = 0; i < regionCount; i++) for (const auto &[o, l] : ::regions[i].freeBlocks) largest = std::max(largest, l); }
        std::sort(rows.begin(), rows.end(), [](auto &a, auto &b) { return a.second.live > b.second.live; });
        std::string out = "[arène-recensement] t=" + std::to_string((int)(now() - startTime)) + " s plus grand bloc libre=" +
                          std::to_string(largest >> 20) + " Mio";
        for (size_t i = 0; i < rows.size() && i < 14; i++)
          out += " | " + rows[i].first + " vivant=" + std::to_string(rows[i].second.live >> 20) + " Mio alloués=" +
                 std::to_string(rows[i].second.allocs) + " (" + std::to_string(rows[i].second.allocBytes >> 20) + " Mio) rendus=" +
                 std::to_string(rows[i].second.frees);
        fprintf(stderr, "%s\n", out.c_str());
      }
      static const bool census = [] { const char *c = getenv("OBH_REGION_CENSUS"); return c && *c == '1'; }();
      if (census && tick % 100 == 0) { censusRegions(now() - startTime); if (logFd >= 0) fsync(logFd); }
      uint64_t libs = 0, pipes = 0;
      obh_metal_counters(&libs, &pipes);
      uint64_t sw = swapAllocated();
      rusage ru {};
      getrusage(RUSAGE_SELF, &ru);
      unsigned presents = 0;
      wsd_ios_stats(nullptr, &presents, nullptr);
      std::string st;
      { std::lock_guard<std::mutex> g(stageLock); st = stage; }
      // Défauts de page du processus et activité du compresseur (15 nov. : le JIT est normal au banc, le chargement de RL non).
      static uint64_t lastFaults, lastPageins, lastCow, lastDecomp, lastComp, lastSwapins;
      task_events_info_data_t ev {};
      mach_msg_type_number_t evc = TASK_EVENTS_INFO_COUNT;
      task_info(mach_task_self(), TASK_EVENTS_INFO, reinterpret_cast<task_info_t>(&ev), &evc);
      vm_statistics64_data_t vs {};
      mach_msg_type_number_t vsc = HOST_VM_INFO64_COUNT;
      host_statistics64(mach_host_self(), HOST_VM_INFO64, reinterpret_cast<host_info64_t>(&vs), &vsc);
      char faults[200];
      snprintf(faults, sizeof faults, " défauts/s=%llu lectures_pages/s=%llu cow/s=%llu décompressions/s=%llu compressions/s=%llu relectures_swap/s=%llu",
               (unsigned long long)((uint64_t)ev.faults - lastFaults), (unsigned long long)((uint64_t)ev.pageins - lastPageins),
               (unsigned long long)((uint64_t)ev.cow_faults - lastCow), (unsigned long long)(vs.decompressions - lastDecomp),
               (unsigned long long)(vs.compressions - lastComp), (unsigned long long)(vs.swapins - lastSwapins));
      lastFaults = ev.faults; lastPageins = ev.pageins; lastCow = ev.cow_faults;
      lastDecomp = vs.decompressions; lastComp = vs.compressions; lastSwapins = vs.swapins;
      char line[900];
      int n = snprintf(line, sizeof line,
                       "[obelisk-hello] relevé t=%.1f s threads=%u phys_footprint=%.1f Mio dispo=%.1f Mio arène=%.1f Mio "
                       "swap=%.1f Mio swap_delta=%+.1f Mio/s lect=%lld blocs/s écr=%lld blocs/s images/s=%u image_max=%.0f ms shaders=%llu/s pipelines=%llu/s régions_vm=%llu tampons_code/s=%llu thermique=%s étape=%s%s\n",
                       now() - startTime, t, f / 1048576.0, availableMemory() / 1048576.0, obh_arena_used() / 1048576.0,
                       sw / 1048576.0, ((double)sw - (double)lastSwap) / 1048576.0,
                       (long long)(ru.ru_inblock - lastIn), (long long)(ru.ru_oublock - lastOut),
                       presents - lastPresents, wsd_ios_take_max_frame_ns() / 1e6, (unsigned long long)(libs - lastLibs),
                       (unsigned long long)(pipes - lastPipes), (unsigned long long)regions,
                       (unsigned long long)(codeNow - lastCode), thermalName(thermal.load()), st.c_str(), faults);
      lastCode = codeNow;
      lastLibs = libs; lastPipes = pipes;
      lastSwap = sw; lastIn = ru.ru_inblock; lastOut = ru.ru_oublock; lastPresents = presents;
      if (n > 0) write(2, line, std::min(static_cast<size_t>(n), sizeof line - 1));
      if (logFd >= 0) fsync(logFd);
    }
    usleep(100 * 1000);
  }
  return nullptr;
}

// Threads hôtes et taille de leurs piles (pthread_get_stacksize_np), regroupés par taille.
std::string stackSummary(unsigned *count) {
  thread_act_array_t list;
  mach_msg_type_number_t n = 0;
  if (task_threads(mach_task_self(), &list, &n) != KERN_SUCCESS) return {};
  std::map<size_t, unsigned> bySize;
  size_t total = 0;
  unsigned unknown = 0;
  for (mach_msg_type_number_t i = 0; i < n; i++) {
    pthread_t p = pthread_from_mach_thread_np(list[i]);
    if (p) {
      size_t sz = pthread_get_stacksize_np(p);
      bySize[sz]++;
      total += sz;
    } else {
      unknown++;
    }
    mach_port_deallocate(mach_task_self(), list[i]);
  }
  vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(list), n * sizeof *list);
  std::string out = std::to_string(n) + " threads, piles " + std::to_string(total / 1024) + " Kio :";
  for (auto &[size, c] : bySize) out += " " + std::to_string(c) + " × " + std::to_string(size / 1024) + " Kio ;";
  if (unknown) out += " " + std::to_string(unknown) + " sans pthread ;";
  if (count) *count = n;
  return out;
}

void reportThreads() {
  unsigned n = 0;
  std::string end = stackSummary(&n);
  fprintf(stderr, "[obelisk-hello] threads hôtes en fin d'essai : %s\n", end.c_str());
  std::lock_guard<std::mutex> g(peakStacksLock);
  fprintf(stderr, "[obelisk-hello] threads hôtes au pic (%u) : %s\n", peakThreads.load(), peakStacks.c_str());
}

void finish(int status) {
  if (reported.exchange(true)) return;
  sampling.store(false);
  profiling.store(false);
  pthread_join(sampler, nullptr);
  fprintf(stderr, "[obelisk-hello] statut invité %d après %.2f s\n", status, now() - startTime);
  fprintf(stderr, "[obelisk-hello] phys_footprint pic %.1f Mio, fin %.1f Mio ; arène JIT pic %.1f Mio, fin %.1f Mio\n",
          peakFootprint.load() / 1048576.0, footprint() / 1048576.0, peakUsedBytes / 1048576.0, obh_arena_used() / 1048576.0);
  reportThreads();
  fflush(stdout);
  fflush(stderr);
  if (logFd >= 0) fsync(logFd);
  if (probePressure != MAP_FAILED) {
    munmap(probePressure, probePressureBytes);
    probePressure = MAP_FAILED;
  }
  if (doneFn) doneFn(doneContext, status);
}

struct RunArgs {
  std::vector<std::string> args;
  unsigned pressureMiB = 0;
};

bool fillPressure(unsigned mib) {
  if (!mib) return true;
  constexpr size_t MiB = 1u << 20;
  probePressureBytes = mib * MiB;
  probePressure = mmap(nullptr, probePressureBytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
  if (probePressure == MAP_FAILED) {
    perror("[swapbench] mmap de la pression");
    return false;
  }
  fprintf(stderr, "[swapbench] pression cible %u Mio anonymes, départ %.1f Mio phys_footprint\n",
          mib, footprint() / (double)MiB);
  fsync(logFd);
  for (size_t done = 0; done < probePressureBytes; ) {
    const size_t step = std::min(128 * MiB, probePressureBytes - done);
    arc4random_buf(static_cast<char *>(probePressure) + done, step);
    done += step;
    fprintf(stderr, "[swapbench] pression touchée %zu Mio, phys_footprint %.1f Mio\n",
            done / MiB, footprint() / (double)MiB);
    fsync(logFd);
  }
  return true;
}

void *runEngine(void *p) {
  auto *ra = static_cast<RunArgs *>(p);
  if (!fillPressure(ra->pressureMiB)) { finish(1); return nullptr; }
  std::vector<char *> argv;
  for (auto &s : ra->args) argv.push_back(s.data());
  argv.push_back(nullptr);
  int status = fexdarwin_main(static_cast<int>(argv.size() - 1), argv.data());
  // fexdarwin_main ne revient qu'en cas d'échec de l'hôte (sinon la sortie passe par le hook).
  fprintf(stderr, "[obelisk-hello] fexdarwin_main a rendu %d\n", status);
  finish(status);
  return nullptr;
}
} // namespace

// Appelé par ExitProcess (fexdarwin) avant _exit : on publie le résultat, puis ce thread attend
// pour garder l'app en vie. Un nouvel essai demande de relancer l'app.
extern "C" void fexdarwin_exit_hook(int code) {
  finish(code);
  for (;;) pause();
}

extern "C" void obh_probe_jit_regions(const char *path, void *(*prepare)(void *, size_t)) {
  FILE *out = fopen(path, "w");
  if (!out) return;
  const auto sync = [&] { fflush(out); fsync(fileno(out)); };
  fprintf(out, "Départ : %llu régions, empreinte %.1f Mio, disponible %.1f Mio\n",
          countRegions(), footprint() / 1048576.0, availableMemory() / 1048576.0);
  sync();
  // Une seule plage vivante à la fois. Le deuxième format reproduit l'appel de Madeira.
  for (const size_t mib : {1152, 896}) {
    const size_t size = mib << 20;
    fprintf(out, "%zu Mio : un appel JIT26PrepareRegion\n", mib);
    sync();
    void *rx = prepare(nullptr, size);
    if (!rx) {
      fprintf(out, "  StikDebug n'a renvoyé aucune plage\n");
      continue;
    }
    const auto base = reinterpret_cast<mach_vm_address_t>(rx);
    const auto rxCount = [&] { return countRegions(base, base + size); };
    fprintf(out, "  après préparation : RX %llu, total %llu, base %#llx\n", rxCount(), countRegions(), base);
    const auto protection = mach_vm_protect(mach_task_self(), base, size, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
    fprintf(out, "  mach_vm_protect RX : Mach %d, RX %llu, total %llu\n", protection, rxCount(), countRegions());
    sync();
    FHCodeArena probe {};
    char details[256] {};
    if (const char *error = fh_arena_open_error(&probe, rx, size, details, sizeof details)) {
      fprintf(out, "  alias : %s %s\n", error, details);
      vm_deallocate(mach_task_self(), base, size);
    } else {
      fprintf(out, "  un vm_remap + protection RW : RX %llu, RW %llu, total %llu, empreinte %.1f Mio, disponible %.1f Mio\n",
              rxCount(), countRegions(probe.rw, probe.rw + size), countRegions(), footprint() / 1048576.0,
              availableMemory() / 1048576.0);
      sync();
      fh_arena_close(&probe);
    }
    fprintf(out, "  après libération : %llu régions\n", countRegions());
    sync();
  }
  fclose(out);
}

extern "C" void *obh_region_rx(int i) { return i < regionCount ? reinterpret_cast<void *>(regions[i].arena.rx) : nullptr; }
extern "C" void *obh_region_rw(int i) { return i < regionCount ? reinterpret_cast<void *>(regions[i].arena.rw) : nullptr; }
extern "C" int obh_region_count(void) { return regionCount; }

// Place gardée en zone basse (11 novembre) : StikJIT n'exécute que sous 64 Gio, et une région de 1152 Mio n'y trouve
// pas toujours un trou d'un seul tenant une fois l'app ouverte depuis un moment (deux échecs à 0x70…). On réserve
// la place au lancement de l'app, et on la rend juste avant la préparation par StikDebug.
static void *lowReserve = MAP_FAILED;
static size_t lowReserveBytes;
extern "C" uintptr_t obh_reserve_low(size_t bytes) {
  if (lowReserve != MAP_FAILED) return reinterpret_cast<uintptr_t>(lowReserve);
  // Premier trou d'au moins `bytes` sous 64 Gio, trouvé en parcourant la carte VM, puis occupé à adresse fixe :
  // mmap sans adresse peut placer la réservation en haut (échec à 0x7000000000 malgré la réservation, 12h38).
  void *p = MAP_FAILED;
  mach_vm_address_t addr = 0x100000000, hole = 0;
  while (addr < (uint64_t{1} << 36)) {
    mach_vm_address_t next = addr;
    mach_vm_size_t size = 0;
    natural_t depth = 0;
    vm_region_submap_short_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_SHORT_INFO_COUNT_64;
    if (mach_vm_region_recurse(mach_task_self(), &next, &size, &depth, reinterpret_cast<vm_region_recurse_info_t>(&info),
                               &count) != KERN_SUCCESS) next = uint64_t{1} << 36;
    if (next - addr >= bytes) { hole = addr; break; }
    if (!size) break;
    addr = next + size;
  }
  if (hole) p = mmap(reinterpret_cast<void *>(hole), bytes, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0);
  if (p == MAP_FAILED) p = mmap(nullptr, bytes, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
  if (p == MAP_FAILED) return 0;
  if (reinterpret_cast<uintptr_t>(p) + bytes > (uintptr_t{1} << 36)) { munmap(p, bytes); return 0; }
  lowReserve = p;
  lowReserveBytes = bytes;
  return reinterpret_cast<uintptr_t>(p);
}
extern "C" void obh_release_low(void) {
  if (lowReserve == MAP_FAILED) return;
  munmap(lowReserve, lowReserveBytes);
  lowReserve = MAP_FAILED;
}
extern "C" size_t obh_region_size(int i) { return i < regionCount ? regions[i].arena.size : 0; }

extern "C" void obh_guard_exit_hook(void) {
  if (exitCleanup) exitCleanup();
  if (logFd >= 0) fsync(logFd);
}

extern "C" void obh_set_exit_cleanup(void (*fn)(void)) { exitCleanup = fn; }

extern "C" void obh_set_code_cache_max(size_t bytes) {
  std::lock_guard<std::mutex> g(arenaLock);
  configuredCap = bytes;
}

extern "C" void obh_set_thermal(int state) { thermal.store(state); }

extern "C" void obh_set_stage(const char *name) {
  {
    std::lock_guard<std::mutex> g(stageLock);
    if (stage == name) return;
    stage = name;
  }
  fprintf(stderr, "[obelisk-hello] étape %s t=%.1f s phys_footprint=%.1f Mio dispo=%.1f Mio\n", name,
          startTime ? now() - startTime : 0.0, footprint() / 1048576.0, availableMemory() / 1048576.0);
  if (logFd >= 0) fsync(logFd);
}

extern "C" const char *obh_arena_open(void *rx, size_t size, char *details, size_t capacity) {
  std::lock_guard<std::mutex> g(arenaLock);
  if (regionCount == maxRegions) return "trop de régions JIT";
  Region &r = regions[regionCount];
  const char *e = fh_arena_open_error(&r.arena, rx, size, details, capacity);
  if (!e) {
    r.freeBlocks[0] = r.arena.size;
    regionCount++;
  }
  return e;
}

// Octets de l'arène occupés en ce moment.
extern "C" size_t obh_arena_used(void) {
  std::lock_guard<std::mutex> g(arenaLock);
  return usedBytes;
}

static void clearDirectory(const std::string &dir) {
  if (DIR *d = opendir(dir.c_str())) {
    while (dirent *e = readdir(d)) {
      if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
      std::string path = dir + "/" + e->d_name;
      if (e->d_type == DT_DIR) {
        clearDirectory(path);
        rmdir(path.c_str());
      } else {
        unlink(path.c_str());
      }
    }
    closedir(d);
  }
}

static size_t argv_count(const char *const *argv) {
  size_t n = 0;
  while (argv[n]) n++;
  return n;
}


// ---- échantillonneur (diagnostic, OBH_PROFILE=1) ----
// Toutes les 10 ms, pour chaque thread hôte en cours d'exécution : PC, LR et une pile courte (chaîne de x29).
// Lignes « S t thread nom | cadres », un cadre = « J » (arène JIT, code invité traduit) ou « i+offset » (image i).
// Les images sont décrites une fois par « I i base chemin » ; symboliser sur le Mac avec atos -l base.
#include <dlfcn.h>
#include <mach/thread_status.h>
pthread_t profiler;
std::string profilePath;

bool inArena(uintptr_t pc) {
  for (int i = 0; i < regionCount; i++)
    if (pc >= regions[i].arena.rx && pc - regions[i].arena.rx < regions[i].arena.size) return true;
  return false;
}

void *profile(void *) {
  pthread_setname_np("obh-profil");
  FILE *out = fopen(profilePath.c_str(), "w");
  if (!out) return nullptr;
  setvbuf(out, nullptr, _IOFBF, 1 << 20);
  const mach_port_t self = mach_thread_self();
  std::map<uintptr_t, int> images;
  std::map<mach_port_t, bool> named;
  auto frame = [&](uintptr_t pc) {
    pc &= 0x0000ffffffffffffull;
    if (!pc) return;
    if (inArena(pc)) { fputs(" J", out); return; }
    Dl_info info {};
    if (!dladdr(reinterpret_cast<void *>(pc), &info) || !info.dli_fbase) { fprintf(out, " ?%lx", (unsigned long)pc); return; }
    uintptr_t base = reinterpret_cast<uintptr_t>(info.dli_fbase);
    auto it = images.find(base);
    if (it == images.end()) {
      int idx = static_cast<int>(images.size());
      images[base] = idx;
      fprintf(out, "\nI %d %lx %s\n", idx, (unsigned long)base, info.dli_fname ? info.dli_fname : "?");
      it = images.find(base);
    }
    fprintf(out, " %d+%lx", it->second, (unsigned long)(pc - base));
  };
  const double limit = 900;
  while (profiling.load() && now() - startTime < limit) {
    thread_act_array_t list;
    mach_msg_type_number_t n = 0;
    if (task_threads(mach_task_self(), &list, &n) == KERN_SUCCESS) {
      double t = now() - startTime;
      for (mach_msg_type_number_t i = 0; i < n; i++) {
        mach_port_t th = list[i];
        thread_basic_info_data_t bi {};
        mach_msg_type_number_t bc = THREAD_BASIC_INFO_COUNT;
        if (th != self && thread_info(th, THREAD_BASIC_INFO, reinterpret_cast<thread_info_t>(&bi), &bc) == KERN_SUCCESS &&
            bi.run_state == TH_STATE_RUNNING) {
          arm_thread_state64_t st {};
          mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
          if (thread_get_state(th, ARM_THREAD_STATE64, reinterpret_cast<thread_state_t>(&st), &sc) == KERN_SUCCESS) {
            if (!named[th]) {
              named[th] = true;
              char name[64] = "";
              if (pthread_t p = pthread_from_mach_thread_np(th)) pthread_getname_np(p, name, sizeof name);
              fprintf(out, "\nN %x %s\n", th, name);
            }
            fprintf(out, "S %.3f %x |", t, th);
            uintptr_t pc = arm_thread_state64_get_pc(st), lr = arm_thread_state64_get_lr(st), fp = arm_thread_state64_get_fp(st);
            frame(pc);
            frame(lr);
            for (int d = 0; d < 10 && fp; d++) {
              uintptr_t pair[2] = {0, 0};
              mach_vm_size_t got = 0;
              if (vm_read_overwrite(mach_task_self(), fp, sizeof pair, reinterpret_cast<vm_address_t>(pair),
                                    reinterpret_cast<vm_size_t *>(&got)) != KERN_SUCCESS) break;
              frame(pair[1]);
              if (pair[0] <= fp) break;
              fp = pair[0];
            }
            fputc('\n', out);
          }
        }
        mach_port_deallocate(mach_task_self(), th);
      }
      vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(list), n * sizeof *list);
    }
    static unsigned rounds;
    if (++rounds % 100 == 0) fflush(out); // environ chaque seconde : un jetsam garde l'essentiel
    usleep(10 * 1000);
  }
  fclose(out);
  return nullptr;
}

extern "C" int obh_run(const char *rootfs, const char *log_path, const char *const *argv, int swap_mb,
                       obh_done_fn done, void *context) {
  static std::atomic<bool> started {false};
  if (started.exchange(true)) return -1;
  if (!arena.size) return -2;

  logFd = open(log_path, O_WRONLY | O_CREAT | O_APPEND, 0644);
  if (logFd < 0) return -3;
  int null = open("/dev/null", O_RDONLY);
  if (null >= 0) { dup2(null, 0); close(null); }
  dup2(logFd, 1);
  dup2(logFd, 2);
  setvbuf(stdout, nullptr, _IONBF, 0);
  setvbuf(stderr, nullptr, _IONBF, 0);

  doneFn = done;
  doneContext = context;
  setenv("FEXDARWIN_LKD", "1", 1);
  // Family service de LKD : son socket « <dossier>/<pid>.s » doit tenir dans sun_path (104 octets).
  // Le tmp/ d'une app iOS est trop long et /tmp n'y est pas inscriptible : on donne un dossier court
  // dans le conteneur (/var plutôt que /private/var). Il porte aussi futex.shm et ntsync, dont Wine a besoin.
  if (!getenv("LKD_FAMSVC_DIR")) {
    std::string dir = getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp";
    while (dir.size() > 1 && dir.back() == '/') dir.pop_back();
    if (dir.rfind("/private/var/", 0) == 0) dir = dir.substr(8);
    dir += "/f";
    if (dir.size() + 14 < 104) {
      // Un lancement tué (app balayée, kill -9) laisse ses sockets et sa table de futex partagés : le
      // lancement suivant se bloquait (mesure banc Mac : « could not load kernel32.dll »). L'app est le
      // seul processus hôte de sa famille : on vide le dossier avant de démarrer.
      clearDirectory(dir);
      mkdir(dir.c_str(), 0700);
      setenv("LKD_FAMSVC_DIR", dir.c_str(), 1);
    }
    fprintf(stderr, "[obelisk-hello] LKD_FAMSVC_DIR=%s (%zu octets)\n", dir.c_str(), dir.size());
  }
  setenv("FEXDARWIN_ROOT", rootfs, 1);
  setenv("LKD_SLOT_POOL_MB", "32768", 1);
  setenv("LKD_SLOT_SHIFT", "26", 1);
  if (swap_mb > 0) setenv("LKD_SWAP_MB", std::to_string(swap_mb).c_str(), 1);
  else unsetenv("LKD_SWAP_MB");

  {
    const char *mac = getenv("OBH_MAC_UNCAPPED"), *ios = getenv("OBH_UNCAPPED");
    uncappedCode = (mac && strcmp(mac, "1") == 0) || (ios && strcmp(ios, "1") == 0);
    if (uncappedCode) fprintf(stderr, "[obelisk-hello] tampons de code sans plafond (plus grand bloc libre)\n");
  }

  // Diagnostic macOS : OBH_NO_ARENA=1 laisse FEX sur MAP_JIT (impossible sur iPhone).
  if (const char *n = getenv("OBH_NO_ARENA"); !(n && *n == '1')) FEXCore::CodeArena::Active = &hooks;

  auto *ra = new RunArgs;
  if (const char *pressure = getenv("OBH_SWAP_PRESSURE_MIB")) {
    char *end;
    unsigned long mib = strtoul(pressure, &end, 10);
    if (end != pressure && !*end && mib <= 6144) ra->pressureMiB = static_cast<unsigned>(mib);
  }
  ra->args = {"fexdarwin-run", "--fex-config", "MULTIBLOCK=0", "--cwd", "/",
              "--env", "PATH=/opt/wine/bin:/usr/bin:/bin", "--env", "HOME=/home/user", "--env", "LANG=C.UTF-8",
              "--env", "WINEPREFIX=/home/user/prefix", "--env", "WINEDEBUG=-all"};
  // Diagnostic : OBH_TRACE_SIGNALS=1 ajoute --trace-signals (fautes JIT et signaux invités dans le journal).
  if (const char *t = getenv("OBH_TRACE_SIGNALS"); t && *t == '1') ra->args.insert(ra->args.begin() + 1, "--trace-signals");
  // Diagnostic : OBH_FEX_CONFIG="NOM=VALEUR" ajoute une option FEXCore.
  if (const char *c = getenv("OBH_FEX_CONFIG"); c && *c) ra->args.insert(ra->args.begin() + 3, {"--fex-config", c});
  // Diagnostic (banc Mac) : OBH_GUEST_ENV="A=1;B=2" ajoute des variables invitées.
  if (const char *e = getenv("OBH_GUEST_ENV"); e && *e) {
    std::string all = e;
    for (size_t at = 0; at <= all.size();) {
      size_t end = all.find(';', at);
      if (end == std::string::npos) end = all.size();
      if (end > at) { ra->args.push_back("--env"); ra->args.push_back(all.substr(at, end - at)); }
      at = end + 1;
    }
  }
  for (const char *const *a = argv; *a; a++) ra->args.emplace_back(*a);

  for (int i = 0; i < regionCount; i++)
    fprintf(stderr, "[obelisk-hello] région JIT %d : RX %#lx, %zu Mio\n", i + 1, (unsigned long)regions[i].arena.rx,
            regions[i].arena.size >> 20);
  fprintf(stderr, "[obelisk-hello] arène JIT %zu Mio ; tampon de code max %zu Mio ; LKD_SWAP_MB=%d ; tranches 32 Gio, 64 Mio\n",
          arenaTotal() >> 20, configuredCap >> 20, swap_mb);
  fprintf(stderr, "[obelisk-hello] commande :");
  for (size_t i = ra->args.size() - (size_t)(argv_count(argv)); i < ra->args.size(); i++) fprintf(stderr, " %s", ra->args[i].c_str());
  fprintf(stderr, "\n");

  static dispatch_source_t pressure = dispatch_source_create(
      DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
      DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
  dispatch_source_set_event_handler(pressure, ^{
    unsigned long level = dispatch_source_get_data(pressure);
    fprintf(stderr, "[obelisk-hello] pression mémoire %s : phys_footprint=%.1f Mio dispo=%.1f Mio\n",
            (level & DISPATCH_MEMORYPRESSURE_CRITICAL) ? "critique" : "avertissement",
            footprint() / 1048576.0, availableMemory() / 1048576.0);
    if (logFd >= 0) fsync(logFd);
  });
  dispatch_resume(pressure);

  startTime = now();
  sampling.store(true);
  pthread_create(&sampler, nullptr, sample, nullptr);
  if (const char *p = getenv("OBH_PROFILE"); p && *p == '1') {
    profilePath = std::string(log_path) + ".profil";
    profiling.store(true);
    pthread_create(&profiler, nullptr, profile, nullptr);
    fprintf(stderr, "[obelisk-hello] échantillonneur actif (10 ms, 900 s max) : %s\n", profilePath.c_str());
  }

  pthread_attr_t attr;
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, 16u << 20);
  pthread_t runner;
  int e = pthread_create(&runner, &attr, runEngine, ra);
  pthread_attr_destroy(&attr);
  if (e) return -4;
  pthread_detach(runner);
  return 0;
}

// FEXCore garde __builtin___clear_cache en repli quand aucune arène n'est active ; le runtime
// iOS n'exporte pas __clear_cache. Avec l'arène, FEX passe par Publish et n'arrive pas ici.
#include <libkern/OSCacheControl.h>
extern "C" void __clear_cache(void *begin, void *end) {
  sys_icache_invalidate(begin, static_cast<char *>(end) - static_cast<char *>(begin));
}
