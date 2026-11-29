import SwiftUI
import UIKit

// VaProbe : mesure l'espace d'adressage réservable par l'app (ADR-0009).
// Pas de JIT, pas de StikDebug : seulement des réservations sans accès, toutes libérées.
@main
struct VaProbeApp: App {
    var body: some Scene {
        WindowGroup { ProbeView() }
    }
}

private struct ProbeView: View {
    @State private var report = ""
    @State private var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("VaProbe · \(variant)").font(.title2)
            HStack {
                Button(running ? "Mesure…" : "Mesurer") { measure() }
                    .disabled(running)
                Button("Copier") { UIPasteboard.general.string = report }
                    .disabled(report.isEmpty)
            }
            ScrollView {
                Text(report)
                    .font(.system(.caption2, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding()
    }

    // Le bundle id dit quels entitlements la cible porte (voir project.yml).
    private var variant: String {
        switch Bundle.main.bundleIdentifier {
        case "com.obelisk.vaprobe": return "base"
        case "com.obelisk.vaprobe.eva": return "extended-virtual-addressing"
        case "com.obelisk.vaprobe.iml": return "increased-memory-limit"
        default: return Bundle.main.bundleIdentifier ?? "?"
        }
    }

    private func measure() {
        running = true
        let v = variant
        DispatchQueue.global(qos: .userInitiated).async {
            var text = "variante: \(v)\n"
            if let c = vp_run_report() {
                text += String(cString: c)
                free(c)
            } else {
                text += "échec : mémoire insuffisante pour le rapport\n"
            }
            print(text)
            DispatchQueue.main.async {
                report = text
                running = false
            }
        }
    }
}
