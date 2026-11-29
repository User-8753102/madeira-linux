import Darwin
import Foundation
import GameController
import Metal

// Rocket League dans ObeliskHello (lot 5). Le jeu, le rootfs Linux d'Obelisk et le préfixe Wine du jeu
// sont copiés par câble dans le conteneur de l'app (tools/ios/install-rocket-league.sh). Le code d'échange
// Epic arrive par câble dans un fichier privé que l'app lit puis supprime avant de lancer
// (tools/ios/send-epic-code.py). Seuls des marqueurs fixes sont tirés du journal du jeu ; ce journal
// répète l'argv Windows, il est supprimé à la fin, et au lancement suivant si l'app a été tuée.
final class RocketLeague {
    static var support: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    static var root: URL { support.appendingPathComponent("linux-root") }
    static var game: URL { support.appendingPathComponent("RocketLeague") }
    static var home: URL { support.appendingPathComponent("home-rl") }
    static var prefix: URL { home.appendingPathComponent("prefix") }
    static var incoming: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/obelisk-epic-incoming")
    }
    // Fichiers d'état écrits par install-rocket-league.sh : « en cours » avant la copie, « complète » après
    // vérification des tailles. devicectl ne supprime pas : le même fichier est réécrit.
    static var rootMarker: URL { support.appendingPathComponent("linux-root.etat") }
    static var prefixMarker: URL { home.appendingPathComponent("prefix.etat") }
    static func complete(_ marker: URL) -> Bool {
        ((try? String(contentsOf: marker, encoding: .utf8)) ?? "").hasPrefix("complète")
    }
    static var argsFile: URL { home.appendingPathComponent(".obelisk-epic-args") }
    static var stopFile: URL { home.appendingPathComponent(".obelisk-stop") }
    static let exe = "Binaries/Win64/RocketLeague_EAC.exe"
    static var gameInstalled: Bool {
        let values = try? game.appendingPathComponent(exe).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }
    // Le code d'échange Epic expire vite : un fichier plus ancien est refusé et supprimé.
    static let maxCodeAge: TimeInterval = 300

    private weak var runner: Runner?
    private var timer: Timer?
    private var hostOffset: UInt64 = 0
    private var gameOffset: UInt64 = 0
    private var gameLog: URL?
    private var pendingHost = Data()
    private var pendingGame = Data()
    private var seen = Set<String>()
    private var maps: [String] = []
    private var freePlayStart: Date?
    private var stopRequested = false
    private var ticks = 0
    private var startDate = Date()

    // ---- avant le lancement ----

    static func freeSpace() -> Int64 {
        let values = try? support.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? -1
    }

    static func describe() -> String {
        let fm = FileManager.default
        func mark(_ ok: Bool) -> String { ok ? "oui" : "NON" }
        let gameOK = gameInstalled
        let rootOK = complete(rootMarker)
        let prefixOK = complete(prefixMarker)
        let codeAge = (try? fm.attributesOfItem(atPath: incoming.path)[.modificationDate] as? Date).map { Date().timeIntervalSince($0) }
        let code = codeAge.map { $0 <= maxCodeAge ? "reçu il y a \(Int($0)) s" : "trop ancien (\(Int($0)) s)" } ?? "pas encore reçu"
        let pads = GCController.controllers().filter { $0.extendedGamepad != nil }.map { $0.vendorName ?? "manette" }
        let pad = pads.isEmpty ? "aucune (allumer la manette avant de lancer)" : pads.joined(separator: ", ")
        let gib = Double(freeSpace()) / 1_073_741_824
        return "Jeu : \(mark(gameOK)) · rootfs Linux : \(mark(rootOK)) · préfixe : \(mark(prefixOK))\n"
            + "Code Epic : \(code) · place libre : \(String(format: "%.1f", gib)) Gio"
            + "\nManette : \(pad)"
    }

    // Un message si quelque chose manque, sinon nil.
    func missing(sansEpic: Bool = false) -> String? {
        let fm = FileManager.default
        if !Self.gameInstalled { return "Rocket League est absent du conteneur." }
        // Le fichier d'état passe à « complète » après vérification des tailles : pas une copie interrompue.
        if !Self.complete(Self.rootMarker) {
            return "Le rootfs Linux est absent ou incomplet (tools/ios/install-rocket-league.sh)."
        }
        if !Self.complete(Self.prefixMarker) {
            return "Le préfixe Wine du jeu est absent ou incomplet (tools/ios/install-rocket-league.sh)."
        }
        // Le fichier swap (creux) peut grossir jusqu'à 8 Gio ; on garde 4 Gio de marge.
        if Self.freeSpace() < 12 * 1_073_741_824 { return "Moins de 12 Gio libres : le swap de 8 Gio pourrait manquer de place." }
        // Essai « Sans compte Epic » : aucun code n'est demandé.
        if sansEpic { return nil }
        guard let age = (try? fm.attributesOfItem(atPath: Self.incoming.path)[.modificationDate] as? Date).map({ Date().timeIntervalSince($0) }) else {
            return "Code Epic pas encore reçu : lancer tools/ios/send-epic-code.py sur le Mac."
        }
        if age > Self.maxCodeAge {
            try? FileManager.default.removeItem(at: Self.incoming)
            return "Le code Epic reçu date de \(Int(age)) s : il a été supprimé. En renvoyer un."
        }
        return nil
    }

    // Lit le code puis le supprime, et le remet au sh invité dans un fichier 0600 créé en exclusif.
    // Renvoie le rootfs à donner à fexdarwin.
    func prepare(wine: URL, sansEpic: Bool = false) throws -> URL {
        let fm = FileManager.default
        func fail(_ text: String) -> NSError { NSError(domain: "RocketLeague", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
        // Avant de consommer le code : un échec ici ne le perd pas.
        try Self.applyLinks(in: Self.root, state: Self.rootMarker)
        try Self.applyLinks(in: Self.prefix, state: Self.prefixMarker)
        // Sans compte Epic (essai du 11 novembre) : fichier d'arguments vide, le lanceur invité démarre
        // RocketLeague_EAC.exe sans aucun argument. EAC n'est ni modifié ni contourné.
        var args = sansEpic ? Data() : try Self.takeIncoming()
        defer { args.resetBytes(in: 0..<args.count) }
        try? fm.removeItem(at: Self.argsFile)
        let fd = open(Self.argsFile.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw fail("Fichier d’arguments invité refusé (\(errno)).") }
        let written = args.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        fsync(fd)
        close(fd)
        guard written == args.count else { try? fm.removeItem(at: Self.argsFile); throw fail("Écriture des arguments incomplète.") }

        guard let script = Bundle.main.url(forResource: "rl-launch", withExtension: "sh", subdirectory: "guestfiles") else {
            throw fail("rl-launch.sh absent du bundle.")
        }
        let launch = Self.home.appendingPathComponent(".obelisk-rl-launch")
        try? fm.removeItem(at: launch)
        try fm.copyItem(at: script, to: launch)
        chmod(launch.path, 0o755)
        try? fm.removeItem(at: Self.stopFile)
        Self.removeGameLogs()

        let run = shortTmp("w")
        try? fm.createDirectory(atPath: run, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        setenv("FEXDARWIN_ROOT_RO", "1", 1)
        setenv("FEXDARWIN_BIND", "/opt/wine=\(wine.path):ro;/home/user=\(Self.home.path);/opt/game=\(Self.game.path):ro;/run/obelisk=\(run)", 1)
        return Self.root
    }

    // devicectl refuse les liens dont la cible contient « .. » : install-rocket-league.py les retire de la copie
    // et les liste dans .obelisk-liens (chemin TAB cible). Recréés une fois par copie complète.
    static func applyLinks(in dir: URL, state: URL) throws {
        let fm = FileManager.default
        let stamp = dir.appendingPathComponent(".obelisk-liens.fait")
        let current = (try? String(contentsOf: state, encoding: .utf8)) ?? ""
        if (try? String(contentsOf: stamp, encoding: .utf8)) == current { return }
        let list = try String(contentsOf: dir.appendingPathComponent(".obelisk-liens"), encoding: .utf8)
        var made = 0
        for line in list.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[0].hasPrefix("/"), !parts[0].split(separator: "/").contains("..") else { continue }
            let path = dir.appendingPathComponent(parts[0])
            var st = stat()
            if lstat(path.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFDIR { continue }
                try fm.removeItem(at: path)
            }
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: path.path, withDestinationPath: parts[1])
            made += 1
        }
        try current.write(to: stamp, atomically: true, encoding: .utf8)
        FileHandle.standardError.write(Data("[rl] \(made) liens recréés dans \(dir.lastPathComponent)\n".utf8))
    }

    static func takeIncoming() throws -> Data {
        func fail(_ text: String) -> NSError { NSError(domain: "RocketLeague", code: 2, userInfo: [NSLocalizedDescriptionKey: text]) }
        let fd = open(incoming.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw fail("Code Epic absent.") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0, st.st_size < 16384 else {
            unlink(incoming.path)
            throw fail("Fichier de code Epic invalide.")
        }
        var data = Data(count: Int(st.st_size))
        let n = data.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        // Supprimé avant toute autre étape, qu'il soit valide ou non.
        unlink(incoming.path)
        guard n == data.count, !data.contains(0), data.last == 0x0A,
              data.range(of: Data("-AUTH_TYPE=exchangecode\n".utf8)) != nil else {
            data.resetBytes(in: 0..<data.count)
            throw fail("Contenu du code Epic inattendu.")
        }
        return data
    }

    static var logDirs: [URL] {
        let users = prefix.appendingPathComponent("drive_c/users")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: users.path)) ?? []
        return names.map { users.appendingPathComponent("\($0)/Documents/My Games/Rocket League/TAGame/Logs") }
    }

    // Le journal du jeu et ses copies contiennent l'argv Windows, donc le code d'échange.
    static func removeGameLogs() {
        let fm = FileManager.default
        for dir in logDirs {
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".log") {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    // Au lancement de l'app : restes d'un essai tué (jetsam, app balayée).
    static func cleanAtLaunch() {
        try? FileManager.default.removeItem(at: argsFile)
        try? FileManager.default.removeItem(at: stopFile)
        removeGameLogs()
        if let age = (try? FileManager.default.attributesOfItem(atPath: incoming.path)[.modificationDate] as? Date).map({ Date().timeIntervalSince($0) }),
           age > maxCodeAge {
            unlink(incoming.path)
        }
        let logs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("logs")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? [] where name.contains("rocket-league") {
            scrub(logs.appendingPathComponent(name))
        }
    }

    // Filet de sécurité : masque toute valeur -AUTH_PASSWORD qui aurait atteint le journal de l'app.
    static func scrub(_ url: URL) {
        guard let data = try? Data(contentsOf: url), data.range(of: Data("AUTH_PASSWORD=".utf8)) != nil,
              var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return }
        text = text.replacingOccurrences(of: #"AUTH_PASSWORD=[^\s"']*"#, with: "AUTH_PASSWORD=***", options: .regularExpression)
        try? Data(text.utf8).write(to: url)
    }

    // ---- pendant l'essai ----

    func started(runner: Runner) {
        self.runner = runner
        startDate = Date()
        let bc = MTLCreateSystemDefaultDevice()?.supportsBCTextureCompression
        note("[rl] Metal BC : \(bc.map { $0 ? "oui" : "non" } ?? "?") ; Free Play prévu \(runner.freePlayMinutes) min ; arène \(runner.arenaMB) Mio")
        for n in runner.rlNotes { note("[rl] \(n)") }
        stage("lancement")
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    func requestStop(reason: String) {
        guard !stopRequested else { return }
        stopRequested = true
        note("[rl] arrêt demandé : \(reason)")
        FileManager.default.createFile(atPath: Self.stopFile.path, contents: nil)
        // Le jeu ou wineserver peuvent ne pas sortir (vu sur le banc Mac) : après 20 s, l'app se ferme
        // elle-même, journal synchronisé et fichiers privés supprimés. Relancer l'app pour un autre essai.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, let r = self.runner, r.running else { return }
            self.note("[rl] le jeu n’est pas sorti 20 s après l’arrêt : fermeture de l’app")
            self.cleanup()
            if let url = r.logURL { Runner.syncFile(url); RocketLeague.scrub(url) }
            r.writeSynced("terminé\n", to: r.currentFile)
            exit(0)
        }
    }

    func finished(status: Int32) {
        timer?.invalidate()
        tick()
        note("[rl] fin, statut \(status) ; étapes : \(seen.sorted().joined(separator: ", ")) ; cartes : \(maps.joined(separator: " > "))")
        cleanup()
    }

    // Sortie forcée du moteur (arène JIT épuisée) : pas de retour dans l'app, seulement les fichiers privés.
    static func exitCleanup() {
        unlink(argsFile.path)
        removeGameLogs()
    }

    func cleanup() {
        timer?.invalidate()
        try? FileManager.default.removeItem(at: Self.argsFile)
        try? FileManager.default.removeItem(at: Self.stopFile)
        Self.removeGameLogs()
    }

    private func note(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    private func stage(_ name: String) {
        obh_set_stage(name)
        DispatchQueue.main.async { self.runner?.rlStage = name }
    }

    private func mark(_ key: String, stage name: String? = nil) {
        guard !seen.contains(key) else { return }
        seen.insert(key)
        note("[rl] marqueur \(key) t=\(Int(Date().timeIntervalSince(startDate))) s")
        if let name { stage(name) }
    }

    private func tick() {
        obh_set_thermal(Int32(ProcessInfo.processInfo.thermalState.rawValue))
        ticks += 1
        if let url = runner?.logURL { for line in readLines(url, &hostOffset, &pendingHost) { host(line) } }
        if gameLog == nil || ticks % 10 == 0 {
            gameLog = Self.logDirs.map { $0.appendingPathComponent("Launch.log") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }
        if let log = gameLog { for line in readLines(log, &gameOffset, &pendingGame) { game(line) } }
        if ticks % 5 == 0 && !seen.contains("eac-301") { eac() }
        if let start = freePlayStart, let r = runner {
            let left = r.freePlayMinutes * 60 - Int(Date().timeIntervalSince(start))
            DispatchQueue.main.async { r.rlStage = "Free Play, encore \(max(0, left) / 60) min \(max(0, left) % 60) s" }
            if left <= 0 { requestStop(reason: "Free Play de \(r.freePlayMinutes) min terminé") }
        }
    }

    // Lignes complètes ajoutées depuis le dernier passage. Le contenu reste en mémoire.
    private func readLines(_ url: URL, _ offset: inout UInt64, _ pending: inout Data) -> [Data] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if size < offset { offset = 0; pending.removeAll() }
        try? h.seek(toOffset: offset)
        guard let chunk = try? h.readToEnd(), !chunk.isEmpty else { return [] }
        offset += UInt64(chunk.count)
        pending.append(chunk)
        var lines = pending.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
        pending = lines.removeLast()
        if pending.count > 65536 { pending.removeAll() }
        return lines
    }

    private func host(_ line: Data) {
        guard let s = String(data: line, encoding: .utf8) else { return }
        if s.hasPrefix("[rl] étape=wineserver") { mark("wine-pret", stage: "Wine prêt") }
        else if s.hasPrefix("[rl] étape=jeu") { mark("jeu-lance", stage: "jeu lancé") }
        else if s.hasPrefix("[rl] lanceur EAC terminé") { mark("lanceur-eac-fini") }
        else if s.hasPrefix("neptune: guest swapchain: created") { mark("swapchain", stage: "swapchain créée") }
        else if s.contains("arène JIT épuisée") { mark("arene-epuisee") }
    }

    private static let loadMap = try! NSRegularExpression(pattern: #"LoadMap: ([A-Za-z0-9_]+)"#)

    private func game(_ line: Data) {
        // Le journal du jeu n'est jamais recopié : seuls des marqueurs fixes et les noms de cartes en sortent.
        guard let s = String(data: line, encoding: .utf8) ?? String(data: line, encoding: .isoLatin1) else { return }
        if s.contains("Startup_CreateViewport") { mark("viewport") }
        if s.contains("Login successful for player") { mark("psynet") }
        if s.contains("EAC: Beginning protected session") { mark("eac-session") }
        if s.contains("Failed to init online subsytem (OnlineSubsystemEOS") { mark("eos-echec") }
        relay(s)
        if let m = Self.loadMap.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           let r = Range(m.range(at: 1), in: s) {
            let map = String(s[r])
            let freeplay = s.range(of: "GameTags=Freeplay", options: .caseInsensitive) != nil
            maps.append(freeplay ? map + "?Freeplay" : map)
            note("[rl] carte \(maps.last!) t=\(Int(Date().timeIntervalSince(startDate))) s")
            if map.lowercased().contains("menu") {
                // 15 nov. : le budget RAM ne sert qu'au chargement ; au menu, les nouveaux blocs vont au fichier swap.
                if !seen.contains("menu"), let v = ProcessInfo.processInfo.environment["OBH_RAM_BUDGET_MENU_MB"], let mb = UInt64(v) {
                    lkd_set_ram_budget_mb(mb)
                    note("[rl] budget RAM ramené à \(mb) Mio au menu")
                }
                mark("menu", stage: "menu principal")
            }
            if freeplay && freePlayStart == nil {
                freePlayStart = Date()
                mark("freeplay", stage: "Free Play")
            }
        }
    }

    // Diagnostic de l'écran PRESS ANY BUTTON (9 novembre) : quelques lignes du journal du jeu, choisies par mot-clé,
    // passent dans le journal de l'app. Toute ligne liée à l'authentification ou à l'argv est écartée, et les longues
    // suites alphanumériques (jetons possibles) sont masquées. 3 000 lignes au plus.
    private static let relayKeys = ["Eula", "Dialog", "Message", "Popup", "Prompt", "Offline", "Profile", "Player", "Input", "Controller", "Gamepad", "Joystick", "XInput", "DirectInput", "RawInput", "Device",
                                    "PsyNet", "Online", "EOS", "Epic", "Login", "Logged", "Connect", "Error", "Fail", "Warning",
                                    "Title", "Press", "Splash", "Loading", "Travel", "Focus", "Window", "Viewport", "Pause"]
    private static let relayBlock = ["AUTH", "auth_", "epicuser", "epicusername", "exchange", "ommand line", "ommandLine",
                                     "-epic", "Token", "token", "password", "Password", "Bearer", "@"]
    private static let longToken = try! NSRegularExpression(pattern: #"[A-Za-z0-9_\-]{24,}"#)
    private var relayed = 0

    private func relay(_ line: String) {
        guard relayed < 6000, Self.relayKeys.contains(where: { line.contains($0) }),
              !Self.relayBlock.contains(where: { line.contains($0) }) else { return }
        let masked = Self.longToken.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "***")
        relayed += 1
        note("[jeu] " + String(masked.prefix(220)))
    }

    private func eac() {
        let users = Self.prefix.appendingPathComponent("drive_c/users")
        let fm = FileManager.default
        for user in (try? fm.contentsOfDirectory(atPath: users.path)) ?? [] {
            let base = users.appendingPathComponent("\(user)/AppData/Roaming/EasyAntiCheat")
            guard let e = fm.enumerator(atPath: base.path) else { continue }
            for case let rel as String in e where rel.hasSuffix("/anticheatlauncher.log") {
                let url = base.appendingPathComponent(rel)
                guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                      let date = attrs[.modificationDate] as? Date, date >= startDate,
                      let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                if text.contains("Easy Anti-Cheat successfully loaded in-game") { mark("eac-301") }
            }
        }
    }
}
