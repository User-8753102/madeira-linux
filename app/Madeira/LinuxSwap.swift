import Foundation
import UIKit
import QuartzCore
import os

struct LinuxSwapPolicy: Equatable {
    static let choices = [0, 1, 2, 4, 6, 8]
    static let defaultGiB = 8
    let gibibytes: Int
    init(_ value: Int) { gibibytes = Self.choices.contains(value) ? value : Self.defaultGiB }
    var mebibytes: Int { gibibytes * 1024 }
    // Same reserve as ObeliskHello: an 8 GiB file requires 12 GiB free.
    var requiredFreeBytes: Int64 { gibibytes == 0 ? 0 : Int64(gibibytes + 4) * 1_073_741_824 }
    func refusal(available: Int64?) -> String? {
        guard gibibytes != 0 else { return nil }
        guard let available else { return "Cannot check free storage for the Linux swap file. Try again or choose Off in Settings › Runtimes › Wine Linux." }
        guard available >= requiredFreeBytes else {
            return "Wine Linux needs at least \(gibibytes + 4) GiB free for \(gibibytes) GiB of swap. Choose a smaller size in Settings › Runtimes › Wine Linux."
        }
        return nil
    }
}

enum LinuxSwapSettings {
    static let key = "madeira.obeliskLinux.swapGiB"
    static func selected(in defaults: UserDefaults = .standard) -> LinuxSwapPolicy {
        LinuxSwapPolicy((defaults.object(forKey: key) as? NSNumber)?.intValue ?? LinuxSwapPolicy.defaultGiB)
    }
    static func freeBytes(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
              let count = attributes[.systemFreeSize] as? NSNumber else { return nil }
        return max(0, count.int64Value)
    }
}

/// Settings › Runtimes › Wine Linux › Donated memory (DonorPool.m, LKD_SWAP_DONOR in LKD).
enum LinuxDonorSettings {
    static let key = "madeira.obeliskLinux.donorGiB"
    static let choices = [0, 2, 4, 6]
    struct Choice { let gibibytes: Int; var mebibytes: Int { gibibytes * 1024 } }
    static func selected(in defaults: UserDefaults = .standard) -> Choice {
        let value = (defaults.object(forKey: key) as? NSNumber)?.intValue ?? 0
        return Choice(gibibytes: choices.contains(value) ? value : 0)
    }
}

/// Settings › Runtimes › Wine Linux › Memory guard (2 Dec 2026). iOS kills the whole app (jetsam)
/// when its footprint reaches the device's limit; os_proc_available_memory() is the room left.
/// Below the chosen margin, Madeira stops the game (wineserver -k in the guest) so that the game
/// ends and the app stays. Off leaves jetsam as the only limit.
enum LinuxMemoryGuardSettings {
    static let key = "madeira.obeliskLinux.memoryGuardMiB"
    static let choices = [0, 256, 512, 1024]
    static let defaultMiB = 512
    static func selected(in defaults: UserDefaults = .standard) -> Int {
        let value = (defaults.object(forKey: key) as? NSNumber)?.intValue ?? defaultMiB
        return choices.contains(value) ? value : defaultMiB
    }
}

/// Measurement build (2 Dec 2026): one CSV row per second during a Wine Linux game, in
/// Documents/logs next to the engine log, synced after each row so a jetsam kill keeps it.
/// Read only: it samples this process and the display's frame times, and changes nothing.
/// Memory is sampled on its own queue; frame times can only be read on the main thread, so a
/// main-thread timer leaves them for the next row (frames_age_s says how old they are).
final class ObeliskLinuxMetrics {
    struct Frames {
        var at = CACurrentMediaTime()
        var shownFPS = 0, gameFPS = 0.0
        var p50 = 0.0, p95 = 0.0, p99 = 0.0, max = 0.0
        var over33 = 0, over50 = 0, over100 = 0
        var battery = -1, batteryState = "unknown", lowPower = false, thermal = "unknown", stage = ""
    }
    typealias FrameSource = () -> (rendered: UInt64, intervals: [Double], sinceLast: Double, stage: String)

    static let columns = "t_s,footprint_mib,available_mib,resident_mib,compressed_mib,free_mib,speculative_mib,inactive_mib,"
        + "compressor_mib,compressions_s,decompressions_s,donor_used_mib,donor_peak_mib,donor_total_mib,swap_file_mib,"
        + "disk_read_mib_s,disk_written_mib_s,pageins_s,fps_shown,fps_game,frame_p50_ms,frame_p95_ms,frame_p99_ms,"
        + "frame_max_ms,frames_over_33ms,frames_over_50ms,frames_over_100ms,frames_age_s,thermal,battery_pct,"
        + "battery_state,low_power,stage,guard"

    private let queue = DispatchQueue(label: "madeira.linux-metrics", qos: .utility)
    private let lock = NSLock()
    private let fd: Int32
    private let start = CACurrentMediaTime()
    private var frames = Frames()
    private var source: DispatchSourceTimer?
    private var mainTimer: Timer?
    private var last = ObeliskLinuxMetricsData()
    private var lastAt = 0.0
    private var lastRendered: UInt64 = 0
    private var lastFrameTick = CACurrentMediaTime()
    private let guardBytes: UInt64
    private let onGuard: (UInt64) -> Void
    private var guardTimer: DispatchSourceTimer?
    private var guardLow = 0
    private var guardFired = false

    /// `header` lines are written first, each after "# ". Call on the main thread.
    init?(url: URL, header: [String], guardMiB: Int, onGuard: @escaping (UInt64) -> Void, frameSource: @escaping FrameSource) {
        fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return nil }
        guardBytes = UInt64(max(0, guardMiB)) << 20
        self.onGuard = onGuard
        write(header.map { "# " + $0 }.joined(separator: "\n") + "\n" + Self.columns + "\n")
        ObeliskLinuxMetricsSample(&last)
        lastAt = CACurrentMediaTime()
        UIDevice.current.isBatteryMonitoringEnabled = true
        lastRendered = frameSource().rendered
        mainTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.sampleFrames(frameSource) }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.writeRow() }
        timer.resume()
        source = timer
        if guardBytes > 0 {
            // Four checks a second: two in a row under the margin stop the game, once.
            let check = DispatchSource.makeTimerSource(queue: queue)
            check.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(10))
            check.setEventHandler { [weak self] in self?.checkGuard() }
            check.resume()
            guardTimer = check
        }
    }

    private func checkGuard() {
        guard !guardFired else { return }
        let available = UInt64(os_proc_available_memory())
        guardLow = available < guardBytes ? guardLow + 1 : 0
        guard guardLow >= 2 else { return }
        guardFired = true
        write(String(format: "# memory guard at t=%.1f s: %.0f MiB left (margin %llu MiB), game stopped\n",
                     CACurrentMediaTime() - start, Double(available) / 1_048_576, guardBytes >> 20))
        fsync(fd)
        onGuard(available)
    }

    func stop() {
        mainTimer?.invalidate(); mainTimer = nil
        queue.sync {
            guardTimer?.cancel(); guardTimer = nil
            source?.cancel(); source = nil
            writeRow()
            fsync(fd); close(fd)
        }
    }

    private func write(_ text: String) {
        var bytes = Array(text.utf8)
        _ = bytes.withUnsafeMutableBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    private func sampleFrames(_ frameSource: FrameSource) {
        let now = CACurrentMediaTime()
        let (rendered, intervals, sinceLast, stage) = frameSource()
        var f = Frames(at: now)
        f.shownFPS = intervals.count
        f.gameFPS = Double(rendered &- lastRendered) / max(0.001, now - lastFrameTick)
        lastRendered = rendered; lastFrameTick = now
        let sorted = intervals.sorted()
        func pct(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p + 0.5))] }
        f.p50 = pct(0.5); f.p95 = pct(0.95); f.p99 = pct(0.99)
        // No frame in the window: the time since the last one is the frame being waited for.
        f.max = Swift.max(sorted.last ?? 0, sorted.isEmpty ? sinceLast : 0)
        f.over33 = sorted.filter { $0 > 33.4 }.count
        f.over50 = sorted.filter { $0 > 50 }.count
        f.over100 = sorted.filter { $0 > 100 }.count
        let device = UIDevice.current
        f.battery = device.batteryLevel < 0 ? -1 : Int((device.batteryLevel * 100).rounded())
        switch device.batteryState {
        case .charging: f.batteryState = "charging"
        case .full: f.batteryState = "full"
        case .unplugged: f.batteryState = "unplugged"
        default: f.batteryState = "unknown"
        }
        f.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: f.thermal = "nominal"
        case .fair: f.thermal = "fair"
        case .serious: f.thermal = "serious"
        case .critical: f.thermal = "critical"
        @unknown default: f.thermal = "unknown"
        }
        f.stage = stage
        lock.lock(); frames = f; lock.unlock()
    }

    private func writeRow() {
        var s = ObeliskLinuxMetricsData()
        ObeliskLinuxMetricsSample(&s)
        let now = CACurrentMediaTime()
        let dt = max(0.001, now - lastAt)
        lock.lock(); let f = frames; lock.unlock()
        func mib(_ v: UInt64) -> String { String(format: "%.1f", Double(v) / 1_048_576) }
        func rate(_ a: UInt64, _ b: UInt64) -> String { String(format: "%.2f", Double(a &- b) / dt / 1_048_576) }
        func perSecond(_ a: UInt64, _ b: UInt64) -> String { String(format: "%.0f", Double(a &- b) / dt) }
        let donorKnown = s.lkd_counters & 1 != 0, swapKnown = s.lkd_counters & 2 != 0
        let row: [String] = [
            String(format: "%.1f", now - start), mib(s.phys_footprint), mib(s.available), mib(s.resident), mib(s.compressed),
            mib(s.free_bytes), mib(s.speculative_bytes), mib(s.inactive_bytes), mib(s.compressor_bytes),
            perSecond(s.compressions, last.compressions), perSecond(s.decompressions, last.decompressions),
            donorKnown ? mib(s.donor_used) : "", donorKnown ? mib(s.donor_peak) : "", donorKnown ? mib(s.donor_total) : "",
            swapKnown ? mib(s.swap_disk) : "",
            rate(s.disk_read, last.disk_read), rate(s.disk_written, last.disk_written), perSecond(s.pageins, last.pageins),
            String(f.shownFPS), String(format: "%.1f", f.gameFPS),
            String(format: "%.1f", f.p50), String(format: "%.1f", f.p95), String(format: "%.1f", f.p99), String(format: "%.1f", f.max),
            String(f.over33), String(f.over50), String(f.over100), String(format: "%.1f", now - f.at),
            f.thermal, String(f.battery), f.batteryState, f.lowPower ? "1" : "0", f.stage.replacingOccurrences(of: ",", with: ";"), guardFired ? "1" : "0",
        ]
        last = s; lastAt = now
        write(row.joined(separator: ",") + "\n")
        fsync(fd)
    }
}
