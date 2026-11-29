import Darwin
import Metal
import GameController
import SwiftUI
import UIKit

// ObeliskHello · J3.1 : un seul processus, LKD mono + tranches + fichier swap, fexdarwin + FEXCore.
// Un lancement de LKD par lancement de l'app : LKD ne se réinitialise pas dans le même processus.
// « Tout lancer » enchaîne tous les essais dans un seul shell invité, avec des marqueurs dans le journal.

struct GuestTest: Identifiable {
    let id: String
    let title: String
    let argv: [String]
    // Commande équivalente dans le shell invité, pour « Tout lancer ».
    var shell: String { argv.first == "/bin/sh" ? argv[2] : argv.joined(separator: " ") }
}

let tests: [GuestTest] = [
    GuestTest(id: "hello", title: "1. ELF hello (statique)", argv: ["/usr/bin/obtest", "hello"]),
    GuestTest(id: "uname", title: "2. sh -c uname -a", argv: ["/bin/sh", "-c", "uname -a"]),
    GuestTest(id: "meminfo", title: "3. sh -c cat /proc/meminfo", argv: ["/bin/sh", "-c", "cat /proc/meminfo"]),
    GuestTest(id: "true100", title: "4. sh : 100 × /bin/true",
              argv: ["/bin/sh", "-c", "i=0; while [ $i -lt 100 ]; do /bin/true || exit 9; i=$((i+1)); done; echo \"/bin/true x$i ok\""]),
    GuestTest(id: "threads64", title: "5. 64 threads", argv: ["/usr/bin/obtest", "threads", "64"]),
    GuestTest(id: "alloc2g", title: "6. 2 Gio alloués et touchés", argv: ["/usr/bin/obtest", "alloc", "2048"]),
    GuestTest(id: "wineversion", title: "7. wine --version", argv: ["/bin/sh", "-c", "wine --version"]),
    GuestTest(id: "winever", title: "8. wine cmd /c ver (crée le préfixe la 1re fois)",
              argv: ["/bin/sh", "-c", "wine cmd /c ver; s=$?; wineserver -w; exit $s"]),
]

// Essai interactif, hors « Tout lancer » : notepad affiché par wsd-ios (étape 1 de l'affichage).
let notepadTest = GuestTest(id: "notepad", title: "9. Bureau Wine : notepad (interactif)",
                            argv: ["/bin/sh", "-c", "wine notepad; s=$?; wineserver -k; exit $s"])

let triangleTest = GuestTest(id: "triangle60", title: "10. Triangle D3D11 animé (60 s)",
    argv: ["/bin/sh", "-c",
           "export VTEST_SOCKET_NAME=/run/obelisk/vtest.sock NPT_DEBUG=force_vtest WINEDLLOVERRIDES='mscoree,mshtml=;d3d11,dxgi=n'; wine /opt/triangle/triangle.exe 60; s=$?; wineserver -k; exit $s"])
// Banc x86 (tools/j16/bench.c) : lectures dépendantes, écritures, calcul, copie REP ; 3 tours chacun, en ns.
// Comparaison directe avec le même ELF sous fexdarwin-run sur le Mac (15 nov.).
let benchTest = GuestTest(id: "banc-x86", title: "Banc x86 (lectures, écritures, calcul, copie)",
    argv: ["/bin/sh", "-c", "for m in l s a c; do for i in 1 2 3; do echo \"banc $m $(/usr/bin/obbench $m)\"; done; done"])
// Banc mémoire (guest/obmem.c) : relecture de mémoire ordinaire, de mémoire du fichier swap, et cycles mmap/munmap.
let memTest = GuestTest(id: "banc-memoire", title: "Banc mémoire (ordinaire, swap, cycles)",
    argv: ["/bin/sh", "-c", "/usr/bin/obmem a; /usr/bin/obmem s; /usr/bin/obmem c"])
let gamepadTest = GuestTest(id: "joycpl", title: "Manette Wine (joy.cpl)",
                            argv: ["/bin/sh", "-c", "WINEDLLOVERRIDES='mscoree,mshtml=' wine control joy.cpl; s=$?; wineserver -k; exit $s"])

// Dossier court des sockets de l'hôte (sun_path : 104 octets) : le tmp/ de l'app sans /private.
func shortTmp(_ name: String) -> String {
    var t = NSTemporaryDirectory()
    while t.hasSuffix("/") { t.removeLast() }
    if t.hasPrefix("/private/var/") { t.removeFirst(8) }
    return t + "/" + name
}

final class Runner: ObservableObject {
    static let shared = Runner()
    @Published var status = "Lancer depuis l’écran d’accueil, puis « Attacher StikDebug »."
    @Published var log = ""
    @Published var running = false
    @Published var finished = false
    @Published var arenaReady = false
    @Published var swapMB = 8192
    @Published var swapPressure = 0
    @Published var results: [String] = []
    @Published var showDesktop = false
    @Published var arenaMB = 256
    @Published var freePlayMinutes = 20
    @Published var rlArenaMB = 1152
    // Essai du 11 novembre (désactivé par défaut) : 2 morceaux de 128 Mio en plus en zone basse, tampons de code sans
    // plafond (plus grand bloc libre) et pages de l'arène hors du garde-fou des 200 000 régions de fexdarwin.
    @Published var rlEssaiLarge = false
    // Essai du 11 novembre (désactivé par défaut) : lancer RocketLeague_EAC.exe sans arguments Epic ni code.
    @Published var rlSansEpic = false
    var rlNotes: [String] = []
    var lowReserveNote = ""
    @Published var rlStage = ""
    @Published var rlSummary = RocketLeague.describe()
    let rl = RocketLeague()
    private var rlMode = false
    var desktopSize = CGSize(width: 1280, height: 720)
    private(set) var logURL: URL?
    private var timer: Timer?
    private var allMode = false
    private var wineCopySeconds: Double?
    private var stamp = ""
    private var currentMarker = ""
    private var splitDone = Set<Int>()

    var currentFile: URL { logsDir.appendingPathComponent("essai-en-cours.txt") }

    // Écrit le fichier puis le synchronise sur le stockage.
    func writeSynced(_ text: String, to url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8))
        if let h = try? FileHandle(forWritingTo: url) { try? h.synchronize(); try? h.close() }
    }

    static func syncFile(_ url: URL) {
        if let h = try? FileHandle(forWritingTo: url) { try? h.synchronize(); try? h.close() }
    }

    // Au lancement : un essai resté « en cours » est celui pendant lequel l'app s'est fermée.
    var previousInterrupted: String? {
        guard let t = try? String(contentsOf: currentFile, encoding: .utf8) else { return nil }
        let v = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty || v == "terminé" ? nil : v
    }

    var logsDir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("logs")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    var lastLog: String {
        let files = (try? FileManager.default.contentsOfDirectory(at: logsDir, includingPropertiesForKeys: nil)) ?? []
        guard let last = files.filter({ $0.pathExtension == "log" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).last,
              let text = try? String(contentsOf: last, encoding: .utf8) else { return "" }
        return "Dernier journal (\(last.lastPathComponent)) :\n" + text
    }

    func attach() {
        var url = URLComponents()
        url.scheme = "stikdebug"
        url.host = "enable-jit"
        url.queryItems = [
            .init(name: "bundle-id", value: Bundle.main.bundleIdentifier),
            .init(name: "pid", value: String(getpid())),
            .init(name: "script-name", value: "universal.js"),
        ]
        if let target = url.url {
            UIApplication.shared.open(target) { opened in
                if !opened { self.status = "Impossible d’ouvrir StikDebug." }
            }
        }
    }

    // Région RX préparée par StikDebug, puis détachement : comme FexHello (J2.2).
    func prepareArena() -> Bool {
        if arenaReady { return true }
        #if targetEnvironment(simulator)
        status = "Le protocole StikDebug se vérifie sur iPhone."
        return false
        #else
        guard !jp_traced_at_launch(), jp_is_debugged(), jp_is_traced() else {
            status = "Lancer depuis l’écran d’accueil, puis attacher StikDebug."
            return false
        }
        jp_install_trap_fallback()
        let size = arenaMB << 20
        // La place gardée au lancement est rendue ici : la région préparée par StikDebug y tombe (premier trou assez grand).
        obh_release_low()
        guard let region = JIT26PrepareRegion(nil, size) else {
            status = "StikDebug n’a renvoyé aucune adresse pour \(size >> 20) Mio."
            if jp_is_traced() { JIT26Detach() }
            return false
        }
        // iPhone 15 Pro Max, 8 novembre : à 1536 et 2048 Mio, la région arrive à 0x7000000000 et la première
        // instruction y fait une faute d'exécution (4 essais sur 4) ; à 1152 Mio, elle était sous 0x130000000.
        if UInt(bitPattern: region) >= 0x10_0000_0000 {
            status = String(format: "StikDebug a placé la région de %d Mio à 0x%lx : non exécutable sur iPhone. ", size >> 20, UInt(bitPattern: region))
                + "(\(lowReserveNote.isEmpty ? "aucune place basse" : lowReserveNote)) Fermer l’app (balayer) et la rouvrir."
            if jp_is_traced() { JIT26Detach() }
            return false
        }
        var details = [CChar](repeating: 0, count: 256)
        if let error = obh_arena_open(region, size, &details, details.count) {
            status = "\(String(cString: error)) — \(String(cString: details))"
            if jp_is_traced() { JIT26Detach() }
            return false
        }
        if rlMode && rlEssaiLarge {
            // Morceaux de 128 Mio, gardés seulement sous 64 Gio (StikJIT n'encode que 9 chiffres hexadécimaux) ;
            // au plus 6 tentatives pour en garder 2. Un morceau placé trop haut est rendu. Essai à 4 morceaux (12 novembre,
            // 13h56) : seuls 2 tiennent sous 64 Gio, les 8 autres tentatives tombent à 0x70f7c00000, et l'espace d'adresses
            // manque ensuite pour les caches FEX des nouveaux threads (11 refus, thread de présentation de Neptune perdu).
            let chunk = 128 << 20
            var kept = 0
            for _ in 0..<6 where kept < 2 {
                guard let more = JIT26PrepareRegion(nil, chunk) else { continue }
                let addr = UInt(bitPattern: more)
                if addr >= 0x10_0000_0000 {
                    munmap(more, chunk)
                    rlNotes.append(String(format: "morceau JIT de 128 Mio refusé : placé à 0x%lx", addr))
                } else if let error = obh_arena_open(more, chunk, &details, details.count) {
                    rlNotes.append("morceau JIT refusé : \(String(cString: error))")
                } else {
                    kept += 1
                    rlNotes.append(String(format: "morceau JIT de 128 Mio à 0x%lx", addr))
                }
            }
            rlNotes.append("essai arène large : \(kept) morceau(x) de 128 Mio gardé(s)")
        }
        if jp_is_traced() { JIT26Detach() }
        // Chaque région exécute un témoin (renvoie 0x42) avant tout lancement. Si une région n'est pas
        // exécutable, l'app s'arrête ici, et le lancement suivant affiche le test interrompu.
        for i in 0..<obh_region_count() {
            guard let rx = obh_region_rx(i), let rw = obh_region_rw(i) else { continue }
            writeSynced("test de la région JIT \(i + 1) à 0x\(String(UInt(bitPattern: rx), radix: 16))\n", to: currentFile)
            jp_write_return42(rw, rx)
            let v = jp_call(rx)
            guard v == 0x42 else {
                status = "La région JIT \(i + 1) a renvoyé \(v) au lieu de 0x42."
                return false
            }
        }
        writeSynced("régions JIT vérifiées\n", to: currentFile)
        arenaReady = true
        return true
        #endif
    }

    func prepareRootfs() throws -> URL {
        let fm = FileManager.default
        let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("rootfs")
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
        for d in ["usr/bin", "usr/lib/x86_64-linux-gnu", "usr/lib64", "tmp", "etc", "proc", "dev", "home/user", "opt/wine", "run/obelisk"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("bin").path, withDestinationPath: "usr/bin")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("lib").path, withDestinationPath: "usr/lib")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("lib64").path, withDestinationPath: "usr/lib64")
        guard let src = Bundle.main.url(forResource: "guestfiles", withExtension: nil) else {
            throw NSError(domain: "ObeliskHello", code: 1, userInfo: [NSLocalizedDescriptionKey: "guestfiles absent du bundle"])
        }
        let places = ["dash": "usr/bin/dash", "true": "usr/bin/true", "uname": "usr/bin/uname", "cat": "usr/bin/cat",
                      "obtest": "usr/bin/obtest", "obbench": "usr/bin/obbench", "obmem": "usr/bin/obmem", "libc.so.6": "usr/lib/x86_64-linux-gnu/libc.so.6",
                      "ld-linux-x86-64.so.2": "usr/lib/x86_64-linux-gnu/ld-linux-x86-64.so.2",
                      "libm.so.6": "usr/lib/x86_64-linux-gnu/libm.so.6",
                      "libgcc_s.so.1": "usr/lib/x86_64-linux-gnu/libgcc_s.so.1",
                      // FreeType et ses dépendances (texte des fenêtres Wine)
                      "libfreetype.so.6": "usr/lib/x86_64-linux-gnu/libfreetype.so.6",
                      "libz.so.1": "usr/lib/x86_64-linux-gnu/libz.so.1",
                      "libbz2.so.1.0": "usr/lib/x86_64-linux-gnu/libbz2.so.1.0",
                      "libpng16.so.16": "usr/lib/x86_64-linux-gnu/libpng16.so.16",
                      "libbrotlidec.so.1": "usr/lib/x86_64-linux-gnu/libbrotlidec.so.1",
                      "libbrotlicommon.so.1": "usr/lib/x86_64-linux-gnu/libbrotlicommon.so.1"]
        if obh_neptune_available() != 0 {
            try fm.copyItem(at: src.appendingPathComponent("triangle"),
                            to: root.appendingPathComponent("opt/triangle"))
        }
        for (name, dest) in places {
            let to = root.appendingPathComponent(dest)
            try fm.copyItem(at: src.appendingPathComponent(name), to: to)
            chmod(to.path, 0o755)
        }
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("usr/bin/sh").path, withDestinationPath: "dash")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("usr/lib64/ld-linux-x86-64.so.2").path,
                                  withDestinationPath: "../lib/x86_64-linux-gnu/ld-linux-x86-64.so.2")
        try "root:x:0:0:root:/root:/bin/sh\nuser:x:1000:1000:user:/home/user:/bin/sh\n"
            .write(to: root.appendingPathComponent("etc/passwd"), atomically: true, encoding: .utf8)
        // L'installation iOS retire le droit d'exécution aux fichiers du bundle qui ne sont pas du Mach-O
        // (mesure J3.2 : « wine: Permission denied »). Wine est donc recopié une fois hors du bundle, avec
        // les droits d'exécution, et recopié seulement si la version embarquée change.
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let wine = try prepareWine()
        // Le home invité, qui garde le préfixe Wine, est persistant.
        let home = support.appendingPathComponent("home")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        // /run/obelisk : le dossier du socket de wsd-ios, comme le dossier des sockets d'Obelisk sur Mac.
        let run = shortTmp("w")
        try? fm.createDirectory(atPath: run, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        setenv("FEXDARWIN_BIND", "/opt/wine=\(wine.path):ro;/home/user=\(home.path);/run/obelisk=\(run)", 1)
        return root
    }

    func prepareWine() throws -> URL {
        let fm = FileManager.default
        guard let src = Bundle.main.url(forResource: "guestfiles", withExtension: nil) else {
            throw NSError(domain: "ObeliskHello", code: 1, userInfo: [NSLocalizedDescriptionKey: "guestfiles absent du bundle"])
        }
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let wine = support.appendingPathComponent("wine")
        let stampURL = support.appendingPathComponent("wine.stamp")
        let srcWine = src.appendingPathComponent("wine")
        let stamp = (try? fm.attributesOfItem(atPath: srcWine.appendingPathComponent("lib/wine/x86_64-unix/ntdll.so").path)[.size])
            .map { "\($0)" } ?? "?"
        wineCopySeconds = nil
        if (try? String(contentsOf: stampURL, encoding: .utf8)) != stamp || !fm.fileExists(atPath: wine.path) {
            let t0 = Date()
            defer { wineCopySeconds = Date().timeIntervalSince(t0) }
            if fm.fileExists(atPath: wine.path) { try fm.removeItem(at: wine) }
            try fm.copyItem(at: srcWine, to: wine)
            if let e = fm.enumerator(atPath: wine.path) {
                for case let rel as String in e {
                    let path = wine.appendingPathComponent(rel).path
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue { chmod(path, 0o755) }
                }
            }
            try stamp.write(to: stampURL, atomically: true, encoding: .utf8)
        }
        return wine
    }

    // Rocket League : un seul bouton. Arène JIT agrandie, tampons de code au plafond de FEX (ADR-0012),
    // rendu Neptune + DXMT dans le processus, entrées et manette, puis le lanceur invité.
    func runRocketLeague() {
        guard !running, !finished else { return }
        if let problem = rl.missing(sansEpic: rlSansEpic) { status = problem; return }
        arenaMB = rlArenaMB
        // 16 nov. : OBH_RL_ARENA_MB=n dans Library/Caches/obh-env remplace la taille choisie (essais par câble).
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
           let text = try? String(contentsOf: caches.appendingPathComponent("obh-env"), encoding: .utf8) {
            for raw in text.split(separator: "\n") where raw.hasPrefix("OBH_RL_ARENA_MB=") {
                if let mb = Int(raw.dropFirst("OBH_RL_ARENA_MB=".count).trimmingCharacters(in: .whitespaces)), mb >= 256, mb <= 1152 { arenaMB = mb }
            }
        }
        rlMode = true
        // Régions JIT d'abord, avant que wsd, Neptune et Metal ne réservent leur espace d'adresses : la zone
        // basse, la seule où le JIT s'exécute, reste libre pour elles.
        guard prepareArena() else { rlMode = false; return }
        // Les allocations invitées d'au moins 1 Mio passent par le fichier swap (8 Mio par défaut dans LKD) :
        // après l'échec de connexion Epic (essai de 11h28), de petites allocations ont fait monter la mémoire
        // de ~20 Mio/s jusqu'au jetsam, sans que le fichier swap ne grossisse.
        // Essai du 15 nov. avec 256 Mio : jetsam à 56 s (6,6 Gio en RAM ordinaire). Retour à 1 Mio en attendant le budget RAM (ADR).
        setenv("LKD_SWAP_MIN_MB", "1", 1)
        setenv("LKD_RAM_BUDGET_MB", "4500", 1)
        setenv("OBH_RAM_BUDGET_MENU_MB", "0", 1) // 15 nov. : plus de nouveaux blocs en RAM une fois au menu
        setenv("OBH_REGION_CENSUS", "1", 1)
        // Suite 19 (ADR-0025) : décrochage de la génération JIT pendant les attentes futex x86-64, opt-in dans FEX.
        setenv("OBH_JIT_PARK_FUTEX", "1", 1)
        // Plafond de 8 Mio par génération pour tout contexte FEX autre que RocketLeague.exe (banc Mac de la suite 19 :
        // 888,7 Mio d'arène à l'écran de titre contre 936,7 Mio sans).
        setenv("OBH_CONTEXT_CAPS", "4", 1)
        setenv("OBH_ARENA_CENSUS", "1", 1) // recensement de l'arène par processus (15 nov.)
        setenv("OBH_GAME_GENERATION", "1", 1) // 15 nov. : avec ntsync, les anciennes générations sont rendues ; jeu jusqu à 128 Mio
        setenv("OBH_LOOKUP_VM_GB", "4", 1) // 15 nov. : ~120 Mio d'adresses en moins par thread (cache de recherche FEX)
        setenv("OBH_FEX_CONFIG", "MULTIBLOCK=1", 1) // 15 nov. : banc Mac 61 FPS en Free Play avec générations de 384 Mio
        setenv("OBH_MULTIBLOCK_GAME_ONLY", "1", 1) // 16 nov. : multibloc pour RocketLeague.exe seulement
        setenv("OBH_SMC_GAME_NONE", "1", 1) // 16 nov. : sans vérification SMC pour RocketLeague.exe (banc Mac : menu 162 → 575 i/s)
        setenv("OBH_JIT_PARK_LAZY", "1", 1) // 15 nov. : ne vider les caches qu au réveil, si la génération a changé (banc Mac : 50 FPS)
        setenv("OBH_JIT_PARK_NTSYNC", "1", 1) // ADR proposé (Codex, 15 nov.) : décrocher la génération JIT pendant les attentes ntsync
        // Diagnostic du chargement lent (15 nov.) : échantillonneur du thread du jeu, journal « .profil ».
        unsetenv("OBH_PROFILE")
        unsetenv("LKD_FS_STATS")
        setenv("LKD_FS_CACHE", "1", 1)
        rlNotes.append(lowReserveNote)
        rlNotes.append("OBH_JIT_PARK_FUTEX=1, tables de liens rendues, OBH_CONTEXT_CAPS=4 (essai 15 nov.)")
        rlNotes.append("LKD_SWAP_MIN_MB=1" + (rlSansEpic ? " ; essai sans compte Epic (aucun argument)" : ""))
        if rlEssaiLarge {
            // Garde-fou : on exclut uniquement les plages de l'arène (RX et alias RW), le reste du processus reste compté.
            var ranges: [String] = []
            for i in 0..<obh_region_count() {
                let size = obh_region_size(i)
                if let rx = obh_region_rx(i) { ranges.append(String(format: "%lx:%lx", UInt(bitPattern: rx), size)) }
                if let rw = obh_region_rw(i) { ranges.append(String(format: "%lx:%lx", UInt(bitPattern: rw), size)) }
            }
            setenv("FEXDARWIN_GUARD_EXCLUDE", ranges.joined(separator: ";"), 1)
            setenv("OBH_UNCAPPED", "1", 1)
            rlNotes.append("essai arène large : \(obh_region_count()) régions JIT, garde-fou hors arène, tampons sans plafond")
        } else {
            unsetenv("FEXDARWIN_GUARD_EXCLUDE")
            unsetenv("OBH_UNCAPPED")
        }
        // Plafond de 128 Mio par tampon : le code actif du jeu tenait dans 112 Mio sur Mac (ADR-0012) ; à 512 Mio,
        // un tampon d'un bloc ne trouvait plus de place dans l'arène dès la sortie du lanceur EAC (8 novembre).
        obh_set_code_cache_max(192 << 20) // 16 nov. : 384 Mio ne trouvait plus de place dans l’arène fragmentée (bloc libre 44–160 Mio)
        // 16 nov. : réglages d'essai déposés par câble, sans réinstaller l'app. Library/Caches/obh-env : une ligne
        // CLÉ=VALEUR (setenv) ou -CLÉ (unsetenv) ; « OBH_CODE_CACHE_MAX_MB=n » règle le plafond des générations.
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
           let text = try? String(contentsOf: caches.appendingPathComponent("obh-env"), encoding: .utf8) {
            for raw in text.split(separator: "\n") {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                if line.hasPrefix("-") { unsetenv(String(line.dropFirst())); rlNotes.append("essai : \(line)"); continue }
                guard let eq = line.firstIndex(of: "=") else { continue }
                let key = String(line[..<eq]), value = String(line[line.index(after: eq)...])
                if key == "OBH_CODE_CACHE_MAX_MB", let mb = Int(value), mb > 0 { obh_set_code_cache_max(mb << 20) }
                else { setenv(key, value, 1) }
                rlNotes.append("essai : \(key)=\(value)")
            }
        }
        obh_set_exit_cleanup { RocketLeague.exitCleanup() }
        let b = UIScreen.main.bounds.size
        let m = GuestDisplay.defaultMode(forLandscapeView: b)
        desktopSize = CGSize(width: m.w, height: m.h)
        let rc = wsd_ios_start(shortTmp("w"), Int32(m.w), Int32(m.h))
        if rc != 0 && rc != -Int32(EALREADY) { status = "wsd-ios n’a pas démarré (\(rc))."; rlMode = false; return }
        guard let dxmt = Bundle.main.privateFrameworksURL?.appendingPathComponent("DXMTNative.framework/DXMTNative") else {
            status = "Le framework DXMT natif est absent."; rlMode = false; return
        }
        obh_metal_counters_install()
        let renderer = obh_neptune_start(shortTmp("w"), dxmt.path)
        // Version de mesure sans rendu (OBH_WITH_NEPTUNE absent) : le jeu se lance quand même ; il s'arrêtera à la création de sa fenêtre.
        if renderer == -Int32(ENOTSUP) { rlNotes.append("version sans rendu : Neptune absent, mesure du chargement seulement") }
        else { guard renderer == 0 || renderer == -Int32(EALREADY) else { status = "Neptune n’a pas démarré (\(renderer))."; rlMode = false; return } }
        let input = obh_input_start(shortTmp("w"))
        if input != 0 { status = "Le serveur manette n’a pas démarré (\(input))."; rlMode = false; return }
        UIApplication.shared.isIdleTimerDisabled = true
        showDesktop = true
        run(GuestTest(id: "rocket-league", title: "Rocket League", argv: ["/bin/sh", "/home/user/.obelisk-rl-launch"]))
        if !running { rlMode = false; UIApplication.shared.isIdleTimerDisabled = false; rl.cleanup() }
    }

    func runAll() {
        var script = ""
        for (i, t) in tests.enumerated() {
            let k = i + 1
            script += "echo \"== ESSAI \(k) \(t.id) t=$(/usr/bin/obtest now)\"; ( \(t.shell) ); s=$?; echo \"== FIN \(k) \(t.id) statut $s t=$(/usr/bin/obtest now)\"; "
        }
        allMode = true
        run(GuestTest(id: "tout", title: "Tout lancer", argv: ["/bin/sh", "-c", script]))
    }

    // Notepad : démarre wsd-ios (bureau 1280x720 ou le mode standard le plus proche de l'écran), puis Wine.
    func runDesktop(_ test: GuestTest = notepadTest) {
        guard !running, !finished else { return }
        let b = UIScreen.main.bounds.size
        let m = GuestDisplay.defaultMode(forLandscapeView: b)
        desktopSize = CGSize(width: m.w, height: m.h)
        let rc = wsd_ios_start(shortTmp("w"), Int32(m.w), Int32(m.h))
        if rc != 0 && rc != -Int32(EALREADY) { status = "wsd-ios n’a pas démarré (\(rc))."; return }
        if test.id == triangleTest.id {
            guard let dxmt = Bundle.main.privateFrameworksURL?.appendingPathComponent("DXMTNative.framework/DXMTNative") else {
                status = "Le framework DXMT natif est absent."
                return
            }
            let renderer = obh_neptune_start(shortTmp("w"), dxmt.path)
            guard renderer == 0 || renderer == -Int32(EALREADY) else { status = "Neptune n’a pas démarré (\(renderer))."; return }
        }
        let input = obh_input_start(shortTmp("w"))
        if input != 0 && test.id == gamepadTest.id { status = "Le serveur manette n’a pas démarré (\(input))."; return }
        showDesktop = true
        run(test)
    }

    func runJITRegionProbe() {
        guard !running, !finished, !arenaReady else { return }
        guard !jp_traced_at_launch(), jp_is_debugged(), jp_is_traced() else {
            status = "Lancer depuis l’écran d’accueil, puis attacher StikDebug."
            return
        }
        jp_install_trap_fallback()
        defer { if jp_is_traced() { JIT26Detach() } }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = logsDir.appendingPathComponent("\(stamp)-jit-regions.log")
        writeSynced("jit-regions\n", to: currentFile)
        obh_probe_jit_regions(url.path, JIT26PrepareRegion)
        finished = true
        writeSynced("terminé\n", to: currentFile)
        log = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        status = log.isEmpty ? "Impossible de lire le relevé JIT." : "Mesure des régions JIT terminée."
    }

    func runJITProbe() {
        guard !running, !finished, !arenaReady else { return }
        guard !jp_traced_at_launch(), jp_is_debugged(), jp_is_traced() else {
            status = "Lancer depuis l’écran d’accueil, puis attacher StikDebug."
            return
        }
        jp_install_trap_fallback()
        defer { if jp_is_traced() { JIT26Detach() } }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = logsDir.appendingPathComponent("\(stamp)-jit-footprint.log")
        logURL = url
        writeSynced("jit-footprint\n", to: currentFile)
        let code = obh_probe_jit(url.path, JIT26PrepareRegion)
        finished = true
        writeSynced("terminé\n", to: currentFile)
        log = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        status = "Mesure JIT terminée, statut \(code)."
    }

    func runSwapProbe() {
        let script = "for size in 2048 4096 6144; do /usr/bin/obtest swapbench $size || exit $?; done"
        setenv("OBH_SWAP_PRESSURE_MIB", String(swapPressure), 1)
        defer { unsetenv("OBH_SWAP_PRESSURE_MIB") }
        run(GuestTest(id: "swap-pression-\(swapPressure)", title: "Mesure swap (2, 4 et 6 Gio)",
                      argv: ["/bin/sh", "-c", script]))
    }

    func run(_ test: GuestTest) {
        guard !running, !finished else { return }
        guard prepareArena() else { return }
        let rootfs: URL
        do { rootfs = rlMode ? try rl.prepare(wine: prepareWine(), sansEpic: rlSansEpic) : try prepareRootfs() } catch {
            status = "Rootfs : \(error.localizedDescription)"
            return
        }
        stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        writeSynced("\(test.id)\n", to: currentFile)
        let url = logsDir.appendingPathComponent("\(stamp)-\(test.id)-swap\(swapMB).log")
        let copyNote = wineCopySeconds.map { String(format: "[obelisk-hello] copie de Wine hors du bundle : %.1f s\n", $0) }
            ?? "[obelisk-hello] copie de Wine : déjà faite\n"
        FileManager.default.createFile(atPath: url.path, contents: Data(copyNote.utf8))
        logURL = url
        running = true
        status = "En cours : \(test.title)"
        let context = Unmanaged.passUnretained(self).toOpaque()
        var cargs = test.argv.map { strdup($0) }
        cargs.append(nil)
        let rc = cargs.withUnsafeBufferPointer { buf -> Int32 in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) { argv in
                obh_run(rootfs.path, url.path, argv, Int32(swapMB), { ctx, status in
                    let me = Unmanaged<Runner>.fromOpaque(ctx!).takeUnretainedValue()
                    DispatchQueue.main.async { me.done(status) }
                }, context)
            }
        }
        if rc != 0 {
            running = false
            status = "Démarrage refusé (\(rc))."
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
        if rlMode { rl.started(runner: self) }
    }

    func refresh() {
        guard let url = logURL else { return }
        if rlMode {
            // Partie longue : seule la fin du journal est affichée.
            guard let h = try? FileHandle(forReadingFrom: url) else { return }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            try? h.seek(toOffset: size > 16384 ? size - 16384 : 0)
            log = (try? h.readToEnd()).flatMap { String(data: $0, encoding: .utf8) } ?? log
            return
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        log = text
        guard allMode else { return }
        let lines = text.components(separatedBy: "\n")
        // Essai en cours : dernier marqueur ESSAI sans FIN.
        var current = ""
        var res: [String] = []
        for l in lines {
            if l.hasPrefix("== ESSAI ") { current = String(l.dropFirst(9)) }
            if l.hasPrefix("== FIN ") { res.append(String(l.dropFirst(7))); current = "" }
        }
        results = res
        if current != currentMarker {
            currentMarker = current
            writeSynced((current.isEmpty ? "tout (entre deux essais)" : "tout, essai \(current)") + "\n", to: currentFile)
        }
        splitLogs(lines)
    }

    // Un journal par essai terminé : ses lignes, et ses pics tirés des relevés à 1 Hz.
    func splitLogs(_ lines: [String]) {
        var start: Int?
        var k = 0
        var id = ""
        for (n, l) in lines.enumerated() {
            if l.hasPrefix("== ESSAI ") {
                let parts = l.dropFirst(9).split(separator: " ")
                k = Int(parts.first ?? "0") ?? 0
                id = parts.count > 1 ? String(parts[1]) : ""
                start = n
            } else if l.hasPrefix("== FIN "), let s0 = start, !splitDone.contains(k) {
                let seg = Array(lines[s0...n])
                var peakFp = 0.0, peakTh = 0
                for x in seg where x.contains("relevé") {
                    if let r = x.range(of: "phys_footprint="), let v = Double(x[r.upperBound...].prefix(while: { "0123456789.".contains($0) })) { peakFp = max(peakFp, v) }
                    if let r = x.range(of: "threads="), let v = Int(x[r.upperBound...].prefix(while: { $0.isNumber })) { peakTh = max(peakTh, v) }
                }
                func stamp(_ x: String) -> Int? {
                    guard let r = x.range(of: "t=") else { return nil }
                    return Int(x[r.upperBound...].prefix(while: { $0.isNumber }))
                }
                let dur = (stamp(l).flatMap { e in stamp(lines[s0]).map { e - $0 } }).map { " ; durée \($0) ms" } ?? ""
                let body = seg.joined(separator: "\n") + "\n[obelisk-hello] pics de l'essai (relevés à 1 Hz) : phys_footprint \(peakFp) Mio, \(peakTh) threads hôtes\(dur)\n"
                writeSynced(body, to: logsDir.appendingPathComponent("\(stamp)-tout-\(k)-\(id)-swap\(swapMB).log"))
                splitDone.insert(k)
                start = nil
            }
        }
    }

    func done(_ code: Int32) {
        refresh()
        timer?.invalidate()
        if rlMode {
            rl.finished(status: code)
            UIApplication.shared.isIdleTimerDisabled = false
            if let url = logURL { RocketLeague.scrub(url) }
        }
        running = false
        finished = true
        writeSynced("terminé\n", to: currentFile)
        let detail = allMode ? " \(results.count)/\(tests.count) essais terminés." : ""
        status = "Terminé, statut \(code).\(detail) Journaux dans Fichiers > ObeliskHello > logs. Relancer l’app pour un autre essai."
    }
}

// Le bureau Wine : le layer de wsd-ios placé par GameSurfaceLayout (Madeira), le toucher en souris.
final class DesktopUIView: UIView, UIKeyInput {
    var guest = CGSize(width: 1280, height: 720)
    private let hardware = HardwareInput()
    private var dragPoint: CGPoint?
    private var scrollPoint: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(hold(_:)))
        let drag = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scroll(_:)))
        drag.maximumNumberOfTouches = 1
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        tap.require(toFail: hold)
        for gesture in [tap, hold, drag, scroll] {
            gesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            addGestureRecognizer(gesture)
        }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect, UIApplication.didBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(bindKeyboard), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(stopInput), name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopInput() } else { bindKeyboard() }
    }

    @objc private func bindKeyboard() {
        guard window != nil, UIApplication.shared.applicationState == .active else { return }
        hardware.bind()
    }

    @objc private func stopInput() {
        hardware.unbind()
        if let point = dragPoint { wsd_ios_touch(2, Double(point.x), Double(point.y)) }
        dragPoint = nil
        wsd_ios_scroll(2, 0, 0, 0, 0)
        scrollPoint = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let l = wsd_ios_layer() else { return }
        if l.superlayer !== layer { layer.addSublayer(l) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.frame = desktopRect
        l.contentsScale = window?.screen.scale ?? 2
        CATransaction.commit()
    }

    private var desktopRect: CGRect { GameSurfaceLayout.rect(guest: guest, bounds: bounds, mode: .fit) }

    private func map(_ point: CGPoint) -> CGPoint {
        GameSurfaceLayout.map(point: point, guest: guest, bounds: bounds, mode: .fit)
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        guard desktopRect.contains(point) else { return }
        let p = map(point)
        wsd_ios_touch(0, Double(p.x), Double(p.y))
        // Bouton tenu 400 ms : un jeu à quelques images/s lit l'état du bouton, pas ses événements (WsdServer.m).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { wsd_ios_touch(2, Double(p.x), Double(p.y)) }
    }

    @objc private func hold(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: self)
        guard gesture.state == .began, desktopRect.contains(point) else { return }
        let p = map(point)
        wsd_ios_right_click(Double(p.x), Double(p.y))
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        let p = map(point)
        switch gesture.state {
        case .began:
            let delta = gesture.translation(in: self)
            let start = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
            guard desktopRect.contains(start) else { return }
            let origin = map(start)
            wsd_ios_touch(0, Double(origin.x), Double(origin.y))
            dragPoint = p
            wsd_ios_touch(1, Double(p.x), Double(p.y))
        case .changed:
            guard dragPoint != nil else { return }
            dragPoint = p
            wsd_ios_touch(1, Double(p.x), Double(p.y))
        case .ended, .cancelled:
            guard let last = dragPoint else { return }
            dragPoint = nil
            let end = gesture.state == .ended ? p : last
            wsd_ios_touch(2, Double(end.x), Double(end.y))
        default: break
        }
    }

    @objc private func scroll(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        let delta = gesture.translation(in: self)
        switch gesture.state {
        case .began:
            let start = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
            guard desktopRect.contains(start) else { return }
            scrollPoint = map(start)
            if let p = scrollPoint { wsd_ios_scroll(0, Double(p.x), Double(p.y), Double(delta.x), Double(delta.y)) }
        case .changed:
            guard scrollPoint != nil else { return }
            wsd_ios_scroll(1, 0, 0, Double(delta.x), Double(delta.y))
        case .ended, .cancelled:
            guard scrollPoint != nil else { return }
            scrollPoint = nil
            wsd_ios_scroll(2, 0, 0, 0, 0)
        default: return
        }
        gesture.setTranslation(.zero, in: self)
    }

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType { get { .no } set {} }
    var autocapitalizationType: UITextAutocapitalizationType { get { .none } set {} }
    var spellCheckingType: UITextSpellCheckingType { get { .no } set {} }
    var smartQuotesType: UITextSmartQuotesType { get { .no } set {} }
    var smartDashesType: UITextSmartDashesType { get { .no } set {} }
    var keyboardType: UIKeyboardType { get { .asciiCapable } set {} }

    func insertText(_ text: String) {
        // GCKeyboard livre déjà ces frappes si UIKit les remet aussi au répondeur.
        guard GCKeyboard.coalesced == nil else { return }
        for character in text {
            guard let key = HardwareKeyMap.key(for: character) else { continue }
            String(character).withCString { wsd_ios_type(key.code, key.shift ? 1 : 0, $0) }
        }
    }

    func deleteBackward() {
        if GCKeyboard.coalesced == nil { wsd_ios_type(0x33, 0, nil) }
    }
}

struct DesktopView: UIViewRepresentable {
    let guest: CGSize
    let keyboardVisible: Bool

    func makeUIView(context: Context) -> DesktopUIView { DesktopUIView(frame: .zero) }
    func updateUIView(_ view: DesktopUIView, context: Context) {
        view.guest = guest
        view.setNeedsLayout()
        if keyboardVisible && !view.isFirstResponder { view.becomeFirstResponder() }
        if !keyboardVisible && view.isFirstResponder { view.resignFirstResponder() }
    }
}

@main
struct ObeliskHelloApp: App {
    init() {
        jp_capture_launch_state()
        RocketLeague.cleanAtLaunch()
        // 1152 Mio d'arène + 2 morceaux de 128 Mio + marge.
        // 12 novembre, 13h54 : 1536 Mio introuvables d'un seul tenant au lancement, région StikDebug à 0x704c800000.
        // On retombe sur des places plus petites, la région de 1152 Mio passe en premier dans la place rendue.
        var low: UInt = 0, kept = 0
        for mb in [1536, 1408, 1280, 1216] where low == 0 { low = obh_reserve_low(mb << 20); kept = mb }
        Runner.shared.lowReserveNote = low == 0 ? "place basse non réservée" : String(format: "place basse gardée à 0x%lx (%d Mio)", low, kept)
    }
    var body: some Scene { WindowGroup { LauncherView() } }
}

struct MainView: View {
    @ObservedObject var r = Runner.shared
    @State private var keyboardVisible = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("ObeliskHello · J3.1").font(.title2).bold()
                Text(r.status).font(.callout)
                if let p = r.previousInterrupted, !r.running, !r.finished {
                    Text("Au lancement précédent, l’app s’est fermée pendant : \(p)").font(.callout).foregroundColor(.red)
                }
                Button("Attacher StikDebug") { r.attach() }.buttonStyle(.borderedProminent)
                Button("Tester les régions JIT") { r.runJITRegionProbe() }
                    .disabled(r.running || r.finished || r.arenaReady)
                GroupBox("Rocket League") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(r.rlSummary).font(.footnote)
                        Picker("Free Play", selection: $r.freePlayMinutes) {
                            ForEach([5, 10, 20, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
                        }
                        .disabled(r.running || r.finished)
                        Toggle("Essai : arène large hors garde-fou", isOn: $r.rlEssaiLarge)
                            .disabled(r.running || r.finished)
                        Toggle("Sans compte Epic (essai)", isOn: $r.rlSansEpic)
                            .disabled(r.running || r.finished)
                        Picker("Arène JIT", selection: $r.rlArenaMB) {
                            Text("512 Mio").tag(512)
                            Text("768 Mio").tag(768)
                            Text("1024 Mio").tag(1024)
                            Text("1152 Mio").tag(1152)
                        }
                        .disabled(r.running || r.finished)
                        Button("Rocket League") { r.runRocketLeague() }
                            .buttonStyle(.borderedProminent)
                            .disabled(r.running || r.finished)
                        if !r.rlStage.isEmpty { Text("Étape : \(r.rlStage)").font(.callout.bold()) }
                        if r.running && !r.rlStage.isEmpty {
                            Button("Arrêter le jeu") { r.rl.requestStop(reason: "bouton") }
                        }
                    }
                }
                Picker("Fichier swap", selection: $r.swapMB) {
                    Text("Swap 8192 Mio").tag(8192)
                    Text("Sans swap").tag(0)
                }
                .pickerStyle(.segmented)
                .disabled(r.running || r.finished)
                Button("Tout lancer (\(tests.count) essais, un seul lancement)") { r.runAll() }
                    .buttonStyle(.borderedProminent)
                    .disabled(r.running || r.finished)
                ForEach(r.results, id: \.self) { line in
                    Text("Essai \(line)").font(.system(.callout, design: .monospaced))
                }
                Picker("Pression anonyme", selection: $r.swapPressure) {
                    Text("Sans pression ajoutée").tag(0)
                    Text("Sous le seuil (4608 Mio)").tag(4608)
                    Text("Près du seuil (5376 Mio)").tag(5376)
                    Text("Au-dessus du seuil (5888 Mio)").tag(5888)
                }
                .disabled(r.running || r.finished)
                Button("Mesurer le swap (2, 4 et 6 Gio)") { r.runSwapProbe() }
                    .disabled(r.running || r.finished || r.swapMB != 8192)
                Button("Mesurer l’empreinte JIT (256 Mio et 4 × 64 Mio)") { r.runJITProbe() }
                    .disabled(r.running || r.finished || r.arenaReady)
                Button(notepadTest.title) { r.runDesktop() }
                    .disabled(r.running || r.finished)
                if obh_neptune_available() != 0 {
                    Button(triangleTest.title) { r.runDesktop(triangleTest) }
                        .disabled(r.running || r.finished)
                }
                Button(gamepadTest.title) { r.runDesktop(gamepadTest) }
                Button(benchTest.title) { r.run(benchTest) }
                Button(memTest.title) { r.run(memTest) }
                    .disabled(r.running || r.finished)
                if r.running && !r.showDesktop && r.desktopSize.width > 0 && r.log.contains("wsd-ios") {
                    Button("Revenir au bureau Wine") { r.showDesktop = true }
                }
                ForEach(tests) { t in
                    Button(t.title) { r.run(t) }
                        .disabled(r.running || r.finished)
                }
                Divider()
                Text(r.log.isEmpty ? r.lastLog : r.log)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
            }
            .padding()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if !r.running { r.rlSummary = RocketLeague.describe() }
        }
        .fullScreenCover(isPresented: $r.showDesktop, onDismiss: { keyboardVisible = false }) {
            ZStack(alignment: .topLeading) { // 16 nov. : en haut à gauche, le compteur de FPS du jeu est en haut à droite
                DesktopView(guest: r.desktopSize, keyboardVisible: keyboardVisible).ignoresSafeArea(.container)
                HStack {
                    // F10 : compteur de FPS de Rocket League (kVK_F10 = 0x6D, appui puis relâchement 400 ms plus tard).
                    Button("F10") { wsd_ios_type(0x6D, 0, nil) }
                    Button(keyboardVisible ? "Masquer le clavier" : "Clavier") { keyboardVisible.toggle() }
                    Button("Journal") { r.showDesktop = false }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .opacity(0.6)
                .padding(8)
            }
        }
    }
}
