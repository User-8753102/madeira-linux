import SwiftUI
import UIKit
import Darwin

@main
struct CapacityApp: App {
    init() { jp_capture_launch_state() }

    var body: some Scene {
        WindowGroup { CapacityView() }
    }
}

private struct CapacityView: View {
    @State private var lines: [String] = []

    var body: some View {
        VStack(alignment: .leading) {
            Text("JitProbe · Capacité JIT").font(.title)
            Button("Activer JIT (StikDebug)") { attach() }
            Button("Mesurer les six tailles") { measure() }
            ScrollView {
                Text(lines.joined(separator: "\n"))
                    .font(.system(.footnote, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding()
    }

    private func attach() {
        var url = URLComponents()
        url.scheme = "stikdebug"
        url.host = "enable-jit"
        url.queryItems = [
            .init(name: "bundle-id", value: Bundle.main.bundleIdentifier),
            .init(name: "pid", value: String(getpid())),
            .init(name: "script-name", value: "universal.js")
        ]
        if let target = url.url {
            UIApplication.shared.open(target) { opened in
                if !opened { lines = ["Impossible d’ouvrir StikDebug."] }
            }
        }
    }

    private func measure() {
        #if targetEnvironment(simulator)
        lines = ["Mesure disponible sur appareil réel."]
        #else
        guard !jp_traced_at_launch(), jp_is_debugged(), jp_is_traced() else {
            lines = ["Lancer depuis l’écran d’accueil, puis attacher StikDebug."]
            return
        }

        jp_install_trap_fallback()
        defer { if jp_is_traced() { JIT26Detach() } }

        let sizes = [16 << 10, 1 << 20, 16 << 20, 128 << 20, 512 << 20, 1 << 30]
        let ceiling: UInt = 0x1000000000
        var largest = 0
        var log: [String] = []

        for size in sizes {
            guard jp_is_traced() else {
                log.append("Traceur détaché. Mesure interrompue.")
                break
            }
            let before = jp_available_memory()
            let start = DispatchTime.now().uptimeNanoseconds
            let region = JIT26PrepareRegion(nil, size)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            let after = jp_available_memory()
            let address = region.map { UInt(bitPattern: $0) } ?? 0
            let inRange = address > 0 && address < ceiling && UInt(size) <= ceiling - address
            let sizeLabel = size < (1 << 20) ? "\(size >> 10) Kio" : "\(size >> 20) Mio"
            let metrics = String(format: "%@ · 0x%llx · %.3f ms", sizeLabel,
                                 UInt64(address), Double(elapsed) / 1_000_000)
            let released = region.map { jp_capacity_release_rx($0, size) } ?? false
            if inRange && released { largest = size }
            let status = released ? (inRange ? "RX confirmée, libérée" : "hors plage, libérée")
                                  : "RX non confirmée ou non libérée"
            log.append("\(metrics) · \(status)\nMémoire disponible : \(before) → \(after) octets")
            print(log[log.count - 1])
            // Une adresse non nulle dont la libération échoue peut fausser les paliers suivants.
            if address != 0 && address != UInt.max && !released { break }
        }

        let result = largest == 0 ? "Aucune taille confirmée." :
            "Plus grande taille confirmée : \(largest >> 10) Kio."
        log.append(result)
        print(result)
        lines = log
        #endif
    }
}
