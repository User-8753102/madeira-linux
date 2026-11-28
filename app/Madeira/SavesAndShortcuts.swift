// SPDX-License-Identifier: GPL-3.0-or-later
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
//
// Two things players of other Windows game launchers expect:
//
// * Save backups. A game's progress lives in the Wine prefix (C:\users\...),
//   which a prefix reset, an experiment or a reinstall under another bundle
//   id takes with it. Settings › Saves writes every Windows user's Documents,
//   Saved Games and AppData (caches, and Valve's client and web caches, left
//   out) into one zip to keep in Files or iCloud Drive, and puts one back.
// * Home Screen shortcuts. madeira://play?exe=<Windows path> starts that game
//   if it is in the library (after JIT, like Play on its details page). Game
//   details copies the link; the Shortcuts app turns it into a Home Screen icon.

import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Compression
import zlib

// MARK: - Shortcut links

final class ShortcutRouter: ObservableObject {
    static let shared = ShortcutRouter()

    /// A Windows path waiting for the library to launch it.
    @Published var pendingExe: String?
    /// (ipad-test-hooks) A Steam app id waiting for the library (madeira://launch?steam=<appid>).
    @Published var pendingSteam: Int?

    static func link(for windowsPath: String) -> String {
        var c = URLComponents()
        c.scheme = "madeira"
        c.host = "play"
        c.queryItems = [URLQueryItem(name: "exe", value: windowsPath)]
        return c.string ?? "madeira://play"
    }

    func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "madeira", url.host?.lowercased() == "play",
              let exe = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "exe" })?.value, !exe.isEmpty else { return }
        LogStore.shared.log("[shortcut] asked to start \(exe)")
        pendingExe = exe
    }
}

// MARK: - iPad test hooks

/// (ipad-test-hooks) Two hooks so the PC can keep the iPad test sweep going without touching the screen
/// (Touch ID prompts, a dropped WebDriverAgent). Only the iPad test build runs them: the build thread
/// restamps one binary for iPhone, iPad and public, so everyone ships this code but it returns at once
/// unless the bundle id is the iPad test id AND env.MADEIRA_IPAD_TEST_HOOKS = 1 in madeira.cfg (off by default).
///  1. madeira://launch?steam=<appid> starts that library game like Play (after JIT).
///  2. The game's own log files (the same ones Get Help shares: GameOwnLogs, LogsView.swift), including games on an
///     external drive, are copied to Documents/test-hooks/own-logs/<program>/ where the PC reads them over AFC
///     (house_arrest, UIFileSharingEnabled). Done at every app start for the last game played, and on
///     madeira://export-logs[?steam=<appid>]. Documents/test-hooks/own-logs/<program>/done.txt is written last.
/// Nothing leaves the device. The files are copies; the originals are untouched.
enum IPadTestHooks {
    static let iPadBundleID = ""   // the iPad test build sets its own bundle id privately
    static var enabled: Bool {
        Bundle.main.bundleIdentifier == iPadBundleID && MadeiraConfig.flag("MADEIRA_IPAD_TEST_HOOKS", fallback: false)
    }
    static let maxFiles = 20
    static let perFileCap: UInt64 = 2 * 1024 * 1024

    /// true when the link is one of ours (so no other handler sees it), whether or not the hooks are on.
    static func handle(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "madeira", let host = url.host?.lowercased(),
              host == "launch" || host == "export-logs" else { return false }
        guard enabled else {
            LogStore.shared.log("[ipad-hooks] \(host) ignored: not the iPad test build, or env.MADEIRA_IPAD_TEST_HOOKS is off")
            return true
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let app = items?.first(where: { $0.name == "steam" })?.value.flatMap { Int($0) }
        if host == "launch" {
            guard let app, app > 0, app <= Int(UInt32.max) else {
                LogStore.shared.log("[ipad-hooks] launch needs steam=<appid>", level: .error); return true
            }
            LogStore.shared.log("[ipad-hooks] launch asked for Steam app \(app)")
            ShortcutRouter.shared.pendingSteam = app
        } else {
            export(steam: app)
        }
        return true
    }

    /// At app start: the last game's logs, after the external drives mounted.
    static func exportAtStart() {
        guard enabled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { export(steam: nil) }
    }

    private static func export(steam: Int?) {
        let entry = steam.flatMap { app in LibraryModel.shared.entries.first { $0.steamAppID == app } }
        guard steam == nil || entry != nil else {
            LogStore.shared.log("[ipad-hooks] export: Steam app \(steam ?? 0) is not in the library", level: .error); return
        }
        let game = GameOwnLogs.game(for: entry)   // main thread
        DispatchQueue.global(qos: .utility).async { run(game) }
    }

    private static func run(_ game: GameOwnLogs.Game?) {
        let fm = FileManager.default
        guard let game, let exe = LibraryEntry.hostURL(ofWindowsPath: game.windowsPath), let docs = LogFiles.documents else {
            LogStore.shared.log("[ipad-hooks] export: no game to export logs for"); return
        }
        let driveURL = LibraryEntry.hostDrive.resolvingSymlinksInPath()
        let drive = driveURL.path.hasSuffix("/") ? driveURL.path : driveURL.path + "/"
        let notDrive = "/\u{0}/"   // walk() then shows the file name only (a game on an external drive is outside drive_c)
        var found: [GameOwnLogs.Found] = []
        var folder = GetHelpUpload.listFolder(of: exe, ownFolder: true).resolvingSymlinksInPath()
        if folder.lastPathComponent.lowercased().hasPrefix("win"), folder.deletingLastPathComponent().lastPathComponent.lowercased() == "binaries" {
            folder = folder.deletingLastPathComponent().deletingLastPathComponent()
        }
        var walked = Set<String>()
        // The game's own folder (skipped when it is a shared one such as Program Files), a day back.
        let rel = GameOwnLogs.relative(folder.path, drive: drive)
        if rel == nil || !GameOwnLogs.sharedFolders.contains(rel!) {
            var budget = GameOwnLogs.gameVisits
            walked.insert(folder.path)
            GameOwnLogs.walk(folder, depth: 4, since: Date().addingTimeInterval(-24 * 3600), drive: rel == nil ? notDrive : drive, budget: &budget, into: &found)
        }
        // Steam's logs and the Windows user folders: what this game's last run wrote.
        let since = (GameOwnLogs.lastLaunch(in: docs, exe: game.exe) ?? Date().addingTimeInterval(-3600)).addingTimeInterval(-120)
        var roots: [(URL, Int)] = [(driveURL.appendingPathComponent("Program Files (x86)/Steam/logs", isDirectory: true), 1)]
        let users = driveURL.appendingPathComponent("users", isDirectory: true)
        for user in (try? fm.contentsOfDirectory(atPath: users.path)) ?? [] {
            let home = users.appendingPathComponent(user, isDirectory: true)
            for (sub, depth) in [("AppData/Local", 5), ("AppData/LocalLow", 5), ("AppData/Roaming", 5), ("Documents", 4), ("Saved Games", 4)] {
                roots.append((home.appendingPathComponent(sub, isDirectory: true), depth))
            }
        }
        var budget = GameOwnLogs.otherVisits
        for (root, depth) in roots {
            let real = root.resolvingSymlinksInPath()
            guard fm.fileExists(atPath: real.path), !walked.contains(where: { real.path == $0 || real.path.hasPrefix($0 + "/") }) else { continue }
            walked.insert(real.path)
            GameOwnLogs.walk(real, depth: depth, since: since, drive: GameOwnLogs.relative(real.path, drive: drive) == nil ? notDrive : drive, budget: &budget, into: &found)
        }
        var seen = Set<String>()
        let files = found.sorted { $0.modified > $1.modified }
            .filter { seen.insert($0.url.resolvingSymlinksInPath().path).inserted }.prefix(maxFiles)
        let program = String((game.exe ?? "game").map { "/\\:*?\"<>|".contains($0) ? "_" : $0 })
        let dest = docs.appendingPathComponent("test-hooks/own-logs/\(program)", isDirectory: true)
        try? fm.removeItem(at: dest)   // this game's previous export only
        do { try fm.createDirectory(at: dest, withIntermediateDirectories: true) } catch {
            LogStore.shared.log("[ipad-hooks] export: cannot create \(dest.path): \(error.localizedDescription)", level: .error); return
        }
        let stamp = ISO8601DateFormatter()
        var index = "game: \(game.windowsPath)\nexported: \(stamp.string(from: Date()))\nfiles: \(files.count)\n"
        for (i, f) in files.enumerated() {
            let name = String(format: "%02d-%@", i + 1, f.url.lastPathComponent)
            let out = dest.appendingPathComponent(name)
            guard let h = try? FileHandle(forReadingFrom: f.url) else { index += "\(name)\tUNREADABLE\t\(f.url.path)\n"; continue }
            defer { try? h.close() }
            let from = f.size > perFileCap ? f.size - perFileCap : 0
            try? h.seek(toOffset: from)
            let data = (try? h.readToEnd()) ?? Data()
            try? data.write(to: out)
            index += "\(name)\t\(f.size) bytes\(from > 0 ? " (newest \(perFileCap / 1024) KB)" : "")\t\(stamp.string(from: f.modified))\t\(f.url.path)\n"
        }
        try? index.write(to: dest.appendingPathComponent("index.txt"), atomically: true, encoding: .utf8)
        try? stamp.string(from: Date()).write(to: dest.appendingPathComponent("done.txt"), atomically: true, encoding: .utf8)
        LogStore.shared.log("[ipad-hooks] export: \(files.count) file(s) for \(program) in Documents/test-hooks/own-logs/\(program)")
    }
}

/// The Steam game a game in the last Dock session asked to start (LibraryModel.steamRunRequest).
/// The next app run starts it once, if that run begins within 30 minutes.
enum NextSteamApp {
    private static let key = "madeira.nextSteamApp"
    static func set(_ appID: Int) {
        UserDefaults.standard.set(["app": appID, "at": Date().timeIntervalSince1970], forKey: key)
    }
    static func take() -> Int? {
        guard let saved = UserDefaults.standard.dictionary(forKey: key) else { return nil }
        UserDefaults.standard.removeObject(forKey: key)
        guard let app = saved["app"] as? Int, app > 0, app <= Int(UInt32.max),
              let at = saved["at"] as? Double else { return nil }
        let age = Date().timeIntervalSince1970 - at
        guard age >= 0, age < 30 * 60 else { return nil }
        return app
    }
}

/// The library game whose Play was held because a session already ran in that app run
/// (LibraryModel.holdForRestart). The Restart Madeira alert's Close Madeira keeps it, and the
/// next app run starts it once, if that run begins within 30 minutes.
enum NextLibraryGame {
    private static let key = "madeira.nextLibraryGame"
    static func set(_ id: UUID) {
        UserDefaults.standard.set(["id": id.uuidString, "at": Date().timeIntervalSince1970], forKey: key)
    }
    static func take() -> UUID? {
        guard let saved = UserDefaults.standard.dictionary(forKey: key) else { return nil }
        UserDefaults.standard.removeObject(forKey: key)
        guard let text = saved["id"] as? String, let id = UUID(uuidString: text),
              let at = saved["at"] as? Double else { return nil }
        let age = Date().timeIntervalSince1970 - at
        guard age >= 0, age < 30 * 60 else { return nil }
        return id
    }
}

// MARK: - Zip writing (stored)

/// Uncompressed zip (saves are small, and many are compressed already). No
/// zip64: the backup stops before 3.5 GB or 65,535 files.
final class SaveZipWriter {
    static let maxEntries = 0xFFFF
    private let handle: FileHandle
    private var central = Data()
    private(set) var count = 0
    private(set) var offset: UInt64 = 0

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }

    private static func le16(_ v: Int) -> Data { var x = UInt16(truncatingIfNeeded: v).littleEndian; return Data(bytes: &x, count: 2) }
    private static func le32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }

    func add(name: String, data: Data) throws {
        let n = Data(name.utf8)
        let crc = data.withUnsafeBytes { raw -> UInt32 in
            UInt32(crc32(0, raw.bindMemory(to: Bytef.self).baseAddress, uInt(raw.count)))
        }
        let size = UInt32(data.count)
        // Version 2.0, UTF-8 names (bit 11), stored, 1980-01-01 00:00.
        var local = Data()
        local += Self.le32(0x0403_4b50); local += Self.le16(20); local += Self.le16(0x0800)
        local += Self.le16(0); local += Self.le16(0); local += Self.le16(0x21)
        local += Self.le32(crc); local += Self.le32(size); local += Self.le32(size)
        local += Self.le16(n.count); local += Self.le16(0); local += n
        var cd = Data()
        cd += Self.le32(0x0201_4b50); cd += Self.le16(20); cd += Self.le16(20); cd += Self.le16(0x0800)
        cd += Self.le16(0); cd += Self.le16(0); cd += Self.le16(0x21)
        cd += Self.le32(crc); cd += Self.le32(size); cd += Self.le32(size)
        cd += Self.le16(n.count); cd += Self.le16(0); cd += Self.le16(0)
        cd += Self.le16(0); cd += Self.le16(0); cd += Self.le32(0)
        cd += Self.le32(UInt32(offset)); cd += n
        try handle.write(contentsOf: local)
        try handle.write(contentsOf: data)
        offset += UInt64(local.count + data.count)
        central += cd
        count += 1
    }

    func finish() throws {
        var end = Data()
        end += Self.le32(0x0605_4b50); end += Self.le16(0); end += Self.le16(0)
        end += Self.le16(count); end += Self.le16(count)
        end += Self.le32(UInt32(central.count)); end += Self.le32(UInt32(offset)); end += Self.le16(0)
        try handle.write(contentsOf: central)
        try handle.write(contentsOf: end)
        try handle.close()
    }
}

// MARK: - Zip reading (stored and deflate, zip64 aware)

/// Reads the backup back, or a zip of the same files made elsewhere (the
/// Files app's Compress writes deflate). The file is memory-mapped, not read.
struct SaveZipReader {
    struct Entry { let name: String; let method: Int; let compressedSize: Int; let size: Int; let localOffset: Int }

    private let data: Data
    let entries: [Entry]

    init(url: URL) throws {
        let b = try Data(contentsOf: url, options: .alwaysMapped)
        data = b
        func fail(_ m: String) -> Error { LibraryError.message(m) }
        func u16(_ o: Int) throws -> Int {
            guard o >= 0, o + 2 <= b.count else { throw fail("The zip is truncated.") }
            return Int(b[b.startIndex + o]) | Int(b[b.startIndex + o + 1]) << 8
        }
        func u32(_ o: Int) throws -> Int { let lo = try u16(o), hi = try u16(o + 2); return lo | hi << 16 }
        func u64(_ o: Int) throws -> Int {
            let lo = try u32(o), hi = try u32(o + 4)
            guard hi < 0x10000 else { throw fail("The zip is too large.") }
            return lo | hi << 32
        }
        guard b.count >= 22 else { throw fail("Not a zip file.") }
        var eocd = -1
        var p = b.count - 22
        let lowest = max(0, b.count - 22 - 65_535)
        while p >= lowest {
            if try u32(p) == 0x0605_4b50 { eocd = p; break }
            p -= 1
        }
        guard eocd >= 0 else { throw fail("Not a zip file.") }
        var count = try u16(eocd + 10)
        var cdOffset = try u32(eocd + 16)
        if count == 0xFFFF || cdOffset == 0xFFFF_FFFF {
            let loc = eocd - 20
            guard try u32(loc) == 0x0706_4b50 else { throw fail("Broken zip64 record.") }
            let z = try u64(loc + 8)
            guard try u32(z) == 0x0606_4b50 else { throw fail("Broken zip64 record.") }
            count = try u64(z + 32)
            cdOffset = try u64(z + 48)
        }
        var list: [Entry] = []
        var q = cdOffset
        for _ in 0..<count {
            guard try u32(q) == 0x0201_4b50 else { throw fail("Broken zip directory.") }
            let method = try u16(q + 10)
            var csize = try u32(q + 20)
            var usize = try u32(q + 24)
            let nlen = try u16(q + 28), elen = try u16(q + 30), clen = try u16(q + 32)
            var loff = try u32(q + 42)
            guard q + 46 + nlen <= b.count else { throw fail("The zip is truncated.") }
            let start = b.startIndex + q + 46
            let name = String(decoding: b[start..<(start + nlen)], as: UTF8.self)
            // zip64 extra field: the 0xFFFFFFFF fields, in this order.
            var x = q + 46 + nlen
            let xend = x + elen
            while x + 4 <= xend {
                let id = try u16(x), len = try u16(x + 2)
                if id == 0x0001 {
                    var f = x + 4
                    if usize == 0xFFFF_FFFF { usize = try u64(f); f += 8 }
                    if csize == 0xFFFF_FFFF { csize = try u64(f); f += 8 }
                    if loff == 0xFFFF_FFFF { loff = try u64(f) }
                }
                x += 4 + len
            }
            list.append(Entry(name: name, method: method, compressedSize: csize, size: usize, localOffset: loff))
            q += 46 + nlen + elen + clen
        }
        entries = list
    }

    func extract(_ e: Entry) throws -> Data {
        let b = data
        let o = e.localOffset
        guard o >= 0, o + 30 <= b.count,
              b[b.startIndex + o] == 0x50, b[b.startIndex + o + 1] == 0x4b,
              b[b.startIndex + o + 2] == 0x03, b[b.startIndex + o + 3] == 0x04 else {
            throw LibraryError.message("Broken zip entry \(e.name).")
        }
        let nlen = Int(b[b.startIndex + o + 26]) | Int(b[b.startIndex + o + 27]) << 8
        let elen = Int(b[b.startIndex + o + 28]) | Int(b[b.startIndex + o + 29]) << 8
        let start = o + 30 + nlen + elen
        guard e.compressedSize >= 0, start + e.compressedSize <= b.count else { throw LibraryError.message("The zip is truncated.") }
        let src = b.subdata(in: (b.startIndex + start)..<(b.startIndex + start + e.compressedSize))
        switch e.method {
        case 0:
            return src
        case 8:
            if e.size == 0 { return Data() }
            var out = Data(count: e.size)
            let written: Int = out.withUnsafeMutableBytes { dst in
                src.withUnsafeBytes { s in
                    guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                          let sp = s.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(d, e.size, sp, s.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == e.size else { throw LibraryError.message("\(e.name) could not be decompressed.") }
            return out
        default:
            throw LibraryError.message("\(e.name) uses zip method \(e.method), which is not supported.")
        }
    }
}

// MARK: - Save backups

enum SaveBackup {
    /// Folders under each C:\users\<name> that hold saves and settings.
    static let roots = ["Documents", "Saved Games", "AppData/Roaming", "AppData/LocalLow", "AppData/Local"]
    /// Folder names that are caches or Windows' own files, never saves.
    /// "steam" and "htmlcache": the Steam client Madeira Dock runs keeps its sign-in
    /// state (local.vdf) and web cookies under AppData\Local\Steam; never in a backup.
    static let skipped: Set<String> = ["madeira", "temp", "shadercache", "d3dscache", "nvidia", "microsoft",
                                       "cache", "caches", "crashdumps", "logs", "webcache", "steam", "htmlcache"]
    static let maxFile = 256 << 20
    static let maxTotal: UInt64 = 3_500 << 20

    struct BackupResult { let url: URL; let files: Int; let bytes: UInt64; let leftOut: Int }

    /// Writes the zip into the temporary directory; entries are named from
    /// drive_c ("users/<name>/Documents/..."), which is where restore puts them.
    static func backup() throws -> BackupResult {
        let fm = FileManager.default
        let drive = LibraryModel.drive
        let users = drive.appendingPathComponent("users", isDirectory: true)
        guard fm.fileExists(atPath: users.path) else { throw LibraryError.message("There is no Windows drive yet.") }
        let stamp = DateFormatter(); stamp.dateFormat = "yyyy-MM-dd_HH-mm"
        let out = fm.temporaryDirectory.appendingPathComponent("Madeira-saves-\(stamp.string(from: Date())).zip")
        try? fm.removeItem(at: out)
        let zip = try SaveZipWriter(url: out)
        var leftOut = 0
        for user in (try? fm.contentsOfDirectory(atPath: users.path)) ?? [] {
            for root in roots {
                let base = "users/\(user)/\(root)"
                let dir = drive.appendingPathComponent(base, isDirectory: true)
                // Relative paths, so entry names never depend on how the
                // container path is spelled (/var or /private/var).
                guard let e = fm.enumerator(atPath: dir.path) else { continue }
                while let rel = e.nextObject() as? String {
                    let type = e.fileAttributes?[.type] as? FileAttributeType
                    if type == .typeDirectory {
                        if skipped.contains((rel as NSString).lastPathComponent.lowercased()) { e.skipDescendants() }
                        continue
                    }
                    guard type == .typeRegular else { continue }   // links are not followed
                    let size = (e.fileAttributes?[.size] as? NSNumber)?.intValue ?? 0
                    if size > maxFile || zip.offset + UInt64(size) > maxTotal || zip.count >= SaveZipWriter.maxEntries { leftOut += 1; continue }
                    guard let data = try? Data(contentsOf: dir.appendingPathComponent(rel)) else { continue }
                    try zip.add(name: base + "/" + rel, data: data)
                }
            }
        }
        try zip.finish()
        LogStore.shared.log("[saves] backup: \(zip.count) files, \(zip.offset) bytes, \(leftOut) left out")
        return BackupResult(url: out, files: zip.count, bytes: zip.offset, leftOut: leftOut)
    }

    /// Puts a backup's files back (overwriting). Only entries under users/.
    static func restore(from url: URL) throws -> Int {
        let drive = LibraryModel.drive
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let zip = try SaveZipReader(url: url)
        let fm = FileManager.default
        var n = 0
        for e in zip.entries where !e.name.hasSuffix("/") {
            let parts = e.name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, parts[0].lowercased() == "users",
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { continue }
            let dst = parts.reduce(drive) { $0.appendingPathComponent($1) }
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try zip.extract(e).write(to: dst, options: .atomic)
            n += 1
        }
        if n == 0 { throw LibraryError.message("That zip holds no saves (nothing under users/).") }
        LogStore.shared.log("[saves] restored \(n) files from \(url.lastPathComponent)")
        return n
    }
}

struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct SharedFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// Settings › Saves.
struct SavesSection: View {
    @State private var busy = false
    @State private var message: String?
    @State private var shareURL: URL?
    @State private var importing = false
    @State private var pendingRestore: URL?

    private func backUp() {
        busy = true
        message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Swift.Result { try SaveBackup.backup() }
            DispatchQueue.main.async {
                busy = false
                switch r {
                case .success(let b):
                    message = "\(b.files) files, \(ByteCountFormatter.string(fromByteCount: Int64(b.bytes), countStyle: .file))"
                        + (b.leftOut > 0 ? "; \(b.leftOut) very large files left out" : "")
                    shareURL = b.url
                case .failure(let e):
                    message = e.localizedDescription
                }
            }
        }
    }

    var body: some View {
        Section {
            Button(action: backUp) {
                HStack {
                    Label("Back up saves", systemImage: "externaldrive.badge.icloud")
                    if busy { Spacer(); ProgressView() }
                }
            }
            .disabled(busy)
            .padRow("saves-backup", when: !busy, press: { backUp() })
            Button { importing = true } label: {
                Label("Restore saves from a backup…", systemImage: "arrow.uturn.backward.circle")
            }
            .disabled(busy)
            .padRow("saves-restore", when: !busy) { importing = true }

            if let m = message { Text(m).font(.caption).foregroundStyle(.secondary) }
        } header: {
            Text("Saves")
        } footer: {
            Text("A backup is one zip of every Windows user's Documents, Saved Games and AppData (caches left out), "
                 + "to keep in Files or iCloud Drive. Restoring puts those files back and overwrites saves with "
                 + "the same names.")
        }
        // The zip is a copy made for sharing: removed once the share sheet closes.
        .sheet(item: Binding(get: { shareURL.map { SharedFile(url: $0) } }, set: {
            if $0 == nil {
                if let url = shareURL { try? FileManager.default.removeItem(at: url) }
                shareURL = nil
            }
        })) { f in
            ActivitySheet(items: [f.url])
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { r in
            if case .success(let url) = r { pendingRestore = url }
        }
        .confirmationDialog("Restore saves from \(pendingRestore?.lastPathComponent ?? "the backup")?",
                            isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
                            titleVisibility: .visible) {
            Button("Restore", role: .destructive) {
                guard let url = pendingRestore else { return }
                pendingRestore = nil
                busy = true
                DispatchQueue.global(qos: .userInitiated).async {
                    let r = Swift.Result { try SaveBackup.restore(from: url) }
                    DispatchQueue.main.async {
                        busy = false
                        switch r {
                        case .success(let n): message = "\(n) files restored."
                        case .failure(let e): message = e.localizedDescription
                        }
                    }
                }
            }
        } message: {
            Text("Files with the same names in C:\\users are overwritten.")
        }
    }
}
