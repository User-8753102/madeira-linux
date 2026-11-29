import SwiftUI
import UIKit

@main
struct JetsamProbeApp: App {
    var body: some Scene { WindowGroup { ProbeView() } }
}

private struct ProbeView: View {
    @State private var running = false
    @State private var message = "Choisir un seul essai par lancement."
    @State private var alreadyStarted = false

    var body: some View {
        VStack(spacing: 18) {
            Text(Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String ?? "Jetsam")
                .font(.title2)
            Text(message)
            ForEach(["normal", "stik"], id: \.self) { launch in
                Section(launch == "normal" ? "Lancement normal" : "Après lancement StikDebug") {
                    Button("Anonyme · aléatoire") { run(0, launch) }
                    Button("Anonyme · compressible") { run(1, launch) }
                    Button("Fichier · aléatoire") { run(2, launch) }
                }
                .disabled(running || alreadyStarted)
            }
        }
        .padding()
        .task {
            let args = CommandLine.arguments
            if args.count == 4, args[1] == "jetsam", let mode = Int32(args[2]),
               args[3] == "normal" {
                run(mode, args[3])
            } else {
                await runArmedStik()
            }
        }
    }

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private func runArmedStik() async {
        let arm = documents.appendingPathComponent("armed-stik.txt")
        guard let text = try? String(contentsOf: arm, encoding: .utf8),
              let mode = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              (0...2).contains(mode) else { return }
        for _ in 0..<80 {
            if jp_debugged() == 1 {
                try? FileManager.default.removeItem(at: arm)
                run(mode, "stik")
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        message = "Activation StikDebug non détectée. Relancer après activation."
    }

    private func run(_ mode: Int32, _ launch: String) {
        guard !alreadyStarted, (0...2).contains(mode) else { return }
        let debugStatus = jp_debugged()
        guard (launch == "stik" && debugStatus == 1) || (launch == "normal" && debugStatus == 0) else {
            message = "Le mode sélectionné ne correspond pas au statut de débogage."
            return
        }
        alreadyStarted = true
        running = true
        message = "Mesure en cours. L’app peut être arrêtée par iOS."
        UIApplication.shared.isIdleTimerDisabled = true
        let names = ["random", "repeat", "file"]
        let path = documents.appendingPathComponent("\(launch)-\(names[Int(mode)]).csv").path
        let scratch = FileManager.default.temporaryDirectory.path
        DispatchQueue.global(qos: .userInitiated).async {
            let result = jp_run(mode, path, scratch, 0)
            DispatchQueue.main.async {
                UIApplication.shared.isIdleTimerDisabled = false
                message = "Essai terminé. errno = \(result). Journal dans Documents."
                running = false
                if CommandLine.arguments.count == 4 { exit(result == 0 ? 0 : 1) }
            }
        }
    }
}
