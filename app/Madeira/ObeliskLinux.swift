import Foundation
import SwiftUI
import Darwin
import QuartzCore

/// Offline Linux command and graphical Notepad probes. Store handoffs, library
/// game launches, touch-control layouts and the native HUD are not connected yet.
final class ObeliskLinuxSession: ObservableObject {
    enum Mode: String { case diagnostic, notepad }
    static let shared = ObeliskLinuxSession()
    static var bundled: Bool {
        guard let folder = Bundle.main.privateFrameworksURL else { return false }
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("ObeliskCore.framework/ObeliskCore").path)
            && Bundle.main.url(forResource: "obelisk-guestfiles", withExtension: nil) != nil
    }
    @Published private(set) var status = "Not started"
    @Published private(set) var output = ""
    @Published private(set) var running = false
    @Published private(set) var requiresRestart = false
    @Published var showDesktop = false
    @Published private(set) var mode: Mode = .diagnostic
    @Published private(set) var windowsCreated: UInt32 = 0
    @Published private(set) var presentations: UInt32 = 0
    @Published private(set) var buffersAttached: UInt32 = 0
    private var core: Core?
    private var logURL: URL?
    private var timer: Timer?

    private typealias Done = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void
    private struct Core {
        typealias Version = @convention(c) () -> UInt32
        typealias Arena = @convention(c) (UnsafeMutableRawPointer?, Int, UnsafeMutablePointer<CChar>?, Int) -> UnsafePointer<CChar>?
        typealias Run = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<UnsafePointer<CChar>?>?, Int32, Done?, UnsafeMutableRawPointer?) -> Int32
        typealias Probe = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Int32
        typealias DisplayStart = @convention(c) (UnsafePointer<CChar>?, Int32, Int32) -> Int32
        typealias Layer = @convention(c) () -> UnsafeMutableRawPointer?
        typealias Touch = @convention(c) (Int32, Double, Double) -> Void
        typealias RightClick = @convention(c) (Double, Double) -> Void
        typealias Scroll = @convention(c) (Int32, Double, Double, Double, Double) -> Void
        typealias TypeText = @convention(c) (UInt32, Int32, UnsafePointer<CChar>?) -> Void
        typealias Key = @convention(c) (UInt32, Int32, UInt32) -> Void
        typealias Release = @convention(c) () -> Void
        typealias Stats = @convention(c) (UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?) -> Void
        let handle: UnsafeMutableRawPointer
        let arena: Arena
        let run: Run
        let probe: Probe
        let displayStart: DisplayStart
        let layer: Layer
        let touch: Touch
        let rightClick: RightClick
        let scroll: Scroll
        let typeText: TypeText
        let key: Key
        let release: Release
        let stats: Stats

        init() throws {
            guard let path = Bundle.main.privateFrameworksURL?.appendingPathComponent("ObeliskCore.framework/ObeliskCore").path,
                  let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
                throw Failure.message("The Obelisk iOS framework is not bundled in this build.")
            }
            func symbol<T>(_ name: String, _: T.Type) throws -> T {
                guard let p = dlsym(handle, name) else { throw Failure.message("Missing Obelisk API: \(name)") }
                return unsafeBitCast(p, to: T.self)
            }
            // Retain the image for the lifetime of the app, including after exit.
            self.handle = handle
            let version = try symbol("md_obelisk_abi_version", Version.self)
            guard version() == 2 else { throw Failure.message("Unsupported Obelisk core ABI.") }
            arena = try symbol("md_obelisk_arena_open", Arena.self)
            run = try symbol("md_obelisk_run", Run.self)
            probe = try symbol("md_obelisk_jit_probe", Probe.self)
            displayStart = try symbol("md_obelisk_display_start", DisplayStart.self)
            layer = try symbol("md_obelisk_display_layer", Layer.self)
            touch = try symbol("md_obelisk_display_touch", Touch.self)
            rightClick = try symbol("md_obelisk_display_right_click", RightClick.self)
            scroll = try symbol("md_obelisk_display_scroll", Scroll.self)
            typeText = try symbol("md_obelisk_display_type", TypeText.self)
            key = try symbol("md_obelisk_display_key", Key.self)
            release = try symbol("md_obelisk_display_release_keys", Release.self)
            stats = try symbol("md_obelisk_display_stats", Stats.self)
        }
    }

    private enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? { if case let .message(text) = self { return text }; return nil }
    }

    func start(mode: Mode = .diagnostic) {
        guard !running, !requiresRestart else { return }
        guard LibraryModel.shared.current == nil, LibraryModel.sessionsThisRun == 0,
              !StikJITHelper.poolTaken, wine_process_is_running() == 0, wineserver_is_running() == 0 else {
            status = "Restart Madeira before testing Linux. Wine iOS has already used this app process."
            return
        }
        guard jit_check_debugged() else {
            status = "Enable JIT for Madeira Test, then run this test again."
            return
        }
        let loaded: Core
        do { loaded = try Core() } catch { status = error.localizedDescription; return }
        core = loaded
        self.mode = mode
        running = true
        output = ""
        status = "Preparing the separate Linux environment…"
        // Lock out every native Wine route before any background work begins.
        requiresRestart = true
        let socketDirectory: String?
        do {
            if mode == .notepad {
                let directory = try Self.prepareSocketDirectory()
                let result = directory.withCString { loaded.displayStart($0, 1280, 720) }
                guard result == 0 else { throw Failure.message("Linux window server failed to start (\(result)). Restart Madeira.") }
                socketDirectory = directory
                showDesktop = true
            } else { socketDirectory = nil }
        } catch {
            running = false
            status = error.localizedDescription
            writeResult(exitCode: nil, verified: false)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let paths = try Self.prepareRootfs()
                DispatchQueue.main.async {
                    self.logURL = paths.log
                    self.status = "Preparing Linux JIT memory…"
                    self.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in self.refreshOutput() }
                }
                // Match ObeliskHello: prepare the region, open the arena, then
                // detach before entering FEX/Linux. Do not start Wine iOS here.
                guard let pool = StikJITHelper.allocatePool(poolSize: 256 * 1024 * 1024) else {
                    throw Failure.message(StikJITHelper.poolFailure ?? "Linux JIT pool allocation failed.")
                }
                guard StikJITHelper.poolHole == nil, StikJITHelper.poolHole2 == nil else {
                    throw Failure.message("This Linux probe needs a contiguous JIT pool. Restart with split-pool options disabled.")
                }
                // ObeliskHello, iPhone 15 Pro Max, 8 Nov: a region at or above 64 GiB (0x1000000000)
                // faulted on its first instruction in 4 of 4 runs. Refuse it before FEX uses it.
                guard UInt(bitPattern: pool.rx) < 0x10_0000_0000 else {
                    throw Failure.message(String(format: "The Linux JIT pool landed at 0x%lx, above 64 GiB, where JIT code does not run. Restart Madeira.", UInt(bitPattern: pool.rx)))
                }
                var details = [CChar](repeating: 0, count: 1024)
                if let error = loaded.arena(pool.rx, pool.size, &details, details.count) {
                    throw Failure.message(String(cString: error) + ": " + String(cString: details))
                }
                LogStore.shared.log("[obelisk-linux] arena ready; detaching StikDebug")
                StikJITHelper.detachDebugger()
                LogStore.shared.log("[obelisk-linux] debugger detached; checking JIT execution")
                guard loaded.probe(pool.rx, pool.rw) == 42 else {
                    throw Failure.message("Linux JIT execution probe did not return 42.")
                }
                LogStore.shared.log("[obelisk-linux] JIT execution verified (42); starting Linux")
                // Only Linux's persistent home is mounted. No native Wine prefix,
                // game installation, account store or authentication file is mounted.
                guard !paths.home.path.contains(":"), !paths.home.path.contains(";") else {
                    throw Failure.message("The Linux home path contains a mount separator.")
                }
                var mounts = "/home/user=\(paths.home.path)"
                if let socketDirectory { mounts += ";/run/obelisk=\(socketDirectory)" }
                setenv("FEXDARWIN_BIND", mounts, 1)
                unsetenv("FEXDARWIN_ROOT_RO")
                unsetenv("OBH_NO_ARENA")
                unsetenv("OBH_TRACE_SIGNALS")
                unsetenv("OBH_FEX_CONFIG")
                setenv("FEXDARWIN_TRACE", mode == .diagnostic ? "1" : "0", 1)
                let command = mode == .diagnostic
                    ? "/opt/wine/bin/wine --version && /opt/wine/bin/wine cmd /c ver; rc=$?; /opt/wine/bin/wineserver -k; exit $rc"
                    : "/opt/wine/bin/wine notepad; rc=$?; /opt/wine/bin/wineserver -k; exit $rc"
                let args = ["/bin/sh", "-c", "export USER=user LOGNAME=user WSD_SOCKET=/run/obelisk/wsd.sock WINEDLLOVERRIDES='mscoree,mshtml=;winemenubuilder.exe=d'; " + command]
                let strings = args.map { strdup($0)! }
                defer { strings.forEach { free($0) } }
                var argv: [UnsafePointer<CChar>?] = strings.map { UnsafePointer($0) }
                argv.append(nil)
                DispatchQueue.main.async {
                    self.status = mode == .diagnostic ? "Running Wine Linux: version and Windows cmd…" : "Starting Notepad through Wine Linux…"
                }
                let result = paths.root.path.withCString { root in
                    paths.log.path.withCString { log in
                        argv.withUnsafeBufferPointer { buffer in
                            loaded.run(root, log, buffer.baseAddress, 0, { _, status in
                                DispatchQueue.main.async { ObeliskLinuxSession.shared.finished(status) }
                            }, nil)
                        }
                    }
                }
                guard result == 0 else { throw Failure.message("Linux engine refused to start (\(result)).") }
            } catch {
                DispatchQueue.main.async {
                    self.running = false
                    self.timer?.invalidate(); self.timer = nil
                    self.status = error.localizedDescription + " Restart Madeira before another session."
                    self.refreshOutput()
                    self.writeResult(exitCode: nil, verified: false)
                }
            }
        }
    }

    private func finished(_ code: Int32) {
        running = false
        timer?.invalidate(); timer = nil
        refreshOutput()
        let passed = code == 0 && (mode == .diagnostic ? commandMarkersFound() : windowsCreated > 0 && presentations > 0)
        if mode == .notepad {
            status = "Linux Notepad ended with status \(code). Restart before another session."
        } else {
            status = passed ? "Wine Linux passed: version and Windows cmd returned successfully. Restart before another session."
                : "Linux test ended with status \(code). Check the output below. Restart before another session."
        }
        LogStore.shared.log("[obelisk-linux] diagnostic exit=\(code) verified=\(passed)")
        writeResult(exitCode: code, verified: passed)
    }

    private func commandMarkersFound() -> Bool {
        guard let url = logURL, let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        var carry = Data(), version = false, windows = false
        while let chunk = try? file.read(upToCount: 32 * 1024), !chunk.isEmpty {
            carry.append(chunk)
            version = version || carry.range(of: Data("wine-".utf8)) != nil
            windows = windows || carry.range(of: Data("Microsoft Windows".utf8)) != nil
            if version && windows { return true }
            carry = Data(carry.suffix(64))
        }
        return false
    }

    private func writeResult(exitCode: Int32?, verified: Bool) {
        var result: [String: Any] = ["backend": "wine-linux", "mode": mode.rawValue, "verified": verified,
                                    "wsd_windows_created": windowsCreated, "wsd_presentations": presentations,
                                    "wsd_buffers_attached": buffersAttached,
                                    "status": status, "restart_required": requiresRestart]
        if let exitCode { result["exit_code"] = Int(exitCode) }
        if let logURL { result["log_file"] = logURL.lastPathComponent }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: LibraryModel.documents.appendingPathComponent("obelisk-linux-result.json"), options: .atomic)
        }
    }

    func refreshOutput() {
        if mode == .notepad, let core {
            var windows: UInt32 = 0, presents: UInt32 = 0, buffers: UInt32 = 0
            core.stats(&windows, &presents, &buffers)
            if windows != windowsCreated || presents != presentations || buffers != buffersAttached {
                if running && presentations == 0 && presents > 0 {
                    status = "Wine Linux is displaying windows. Close Notepad to finish."
                }
                windowsCreated = windows; presentations = presents; buffersAttached = buffers
                writeResult(exitCode: nil, verified: false)
            }
        }
        guard let url = logURL, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return }
        output = String(decoding: data.suffix(64 * 1024), as: UTF8.self)
    }

    func desktopLayer() -> CAMetalLayer? {
        guard let pointer = core?.layer() else { return nil }
        return Unmanaged<CAMetalLayer>.fromOpaque(pointer).takeUnretainedValue()
    }
    func touch(_ phase: Int32, _ point: CGPoint) { core?.touch(phase, Double(point.x), Double(point.y)) }
    func rightClick(_ point: CGPoint) { core?.rightClick(Double(point.x), Double(point.y)) }
    func scroll(_ phase: Int32, _ point: CGPoint, _ delta: CGPoint) { core?.scroll(phase, Double(point.x), Double(point.y), Double(delta.x), Double(delta.y)) }
    func typeText(code: UInt32, shift: Bool = false, text: String? = nil) {
        if let text { text.withCString { core?.typeText(code, shift ? 1 : 0, $0) } }
        else { core?.typeText(code, shift ? 1 : 0, nil) }
    }
    func key(code: UInt32, down: Bool, modifiers: UInt32) { core?.key(code, down ? 1 : 0, modifiers) }
    func releaseKeys() { core?.release() }

    private static func prepareSocketDirectory() throws -> String {
        var path = NSTemporaryDirectory()
        if path.hasPrefix("/private/var/") { path.removeFirst(8) }
        let directory = URL(fileURLWithPath: path).appendingPathComponent("ol", isDirectory: true)
        guard (directory.path + "/wsd.sock").utf8.count < 104 else { throw Failure.message("The Linux window socket path is too long.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return directory.path
    }

    private static func prepareRootfs() throws -> (root: URL, home: URL, log: URL) {
        let fm = FileManager.default
        guard let source = Bundle.main.url(forResource: "obelisk-guestfiles", withExtension: nil),
              let version = try? String(contentsOf: source.appendingPathComponent("runtime-id.txt"), encoding: .utf8) else {
            throw Failure.message("The Linux guest runtime is missing from this test build.")
        }
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ObeliskLinux", isDirectory: true)
        let root = base.appendingPathComponent("rootfs", isDirectory: true)
        let home = base.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let stamp = root.appendingPathComponent(".runtime-id")
        if (try? String(contentsOf: stamp, encoding: .utf8)) != version {
            // Only this generated root is replaced. The Linux home/prefix survives.
            if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
            for folder in ["usr/bin", "usr/lib/x86_64-linux-gnu", "usr/lib64", "tmp", "etc", "proc", "dev", "home/user", "opt"] {
                try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            for (path, target) in ["bin": "usr/bin", "lib": "usr/lib", "lib64": "usr/lib64",
                                    "usr/bin/sh": "dash", "usr/lib64/ld-linux-x86-64.so.2": "../lib/x86_64-linux-gnu/ld-linux-x86-64.so.2"] {
                try fm.createSymbolicLink(atPath: root.appendingPathComponent(path).path, withDestinationPath: target)
            }
            let binaries = ["dash", "true", "uname", "cat"]
            let libraries = ["libc.so.6", "ld-linux-x86-64.so.2", "libm.so.6", "libgcc_s.so.1", "libfreetype.so.6", "libz.so.1", "libbz2.so.1.0", "libpng16.so.16", "libbrotlidec.so.1", "libbrotlicommon.so.1"]
            for name in binaries + libraries {
                let target = root.appendingPathComponent((binaries.contains(name) ? "usr/bin/" : "usr/lib/x86_64-linux-gnu/") + name)
                try fm.copyItem(at: source.appendingPathComponent(name), to: target)
            }
            try fm.copyItem(at: source.appendingPathComponent("wine"), to: root.appendingPathComponent("opt/wine"))
            try "root:x:0:0:root:/root:/bin/sh\nuser:x:1000:1000:user:/home/user:/bin/sh\n".write(to: root.appendingPathComponent("etc/passwd"), atomically: true, encoding: .utf8)
            // iOS strips executable bits from non-Mach-O bundled assets.
            if let items = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
                for case let url as URL in items {
                    if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true {
                        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                    }
                }
            }
            try version.write(to: stamp, atomically: true, encoding: .utf8)
        }
        try fm.createDirectory(at: root.appendingPathComponent("run/obelisk"), withIntermediateDirectories: true)
        let logs = LibraryModel.documents.appendingPathComponent("logs", isDirectory: true)
        try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        return (root, home, logs.appendingPathComponent("obelisk-linux-\(UUID().uuidString).log"))
    }
}

struct ObeliskLinuxSettingsSection: View {
    @ObservedObject private var session = ObeliskLinuxSession.shared
    var body: some View {
        Section {
            Button("Test Wine Linux") { session.start() }
                .disabled(session.running || session.requiresRestart)
            Button("Notepad · Wine Linux") { session.start(mode: .notepad) }
                .disabled(session.running || session.requiresRestart)
            if session.mode == .notepad && session.requiresRestart {
                Button("Show Linux desktop") { session.showDesktop = true }
            }
            if session.running { ProgressView() }
            Text(session.status).font(.footnote)
            if !session.output.isEmpty {
                NavigationLink("Linux test output") {
                    ScrollView { Text(session.output).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
                        .navigationTitle("Wine Linux output")
                }
            }
        } header: { Text("Wine Linux · Experimental") } footer: {
            Text("Separate Linux prefix. Enable JIT first; Madeira handles debugger detachment. Restart before changing engines. The Linux desktop currently offers basic touch and keyboard input; games, store handoffs and the Madeira HUD are not connected yet.")
        }
        .fullScreenCover(isPresented: $session.showDesktop) { ObeliskLinuxDesktopView() }
    }
}
