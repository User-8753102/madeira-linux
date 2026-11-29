import SwiftUI
import UIKit

@main
struct JitProbeApp: App {
    init() {
        // Mémorise tôt si un débogueur est déjà attaché (cas Xcode), avant toute attache de
        // StikDebug.
        jp_capture_launch_state()
    }
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @State private var log: [String] = ["Prêt. Attache StikDebug, puis lance le test."]
    @State private var verdict: Verdict = .unknown
    @State private var running = false

    enum Verdict { case unknown, pass, fail, blocked }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("JIT Probe")
                .font(.largeTitle).bold()
            Text("Phase 2 / J2.1 — FEX iOS")
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Circle().fill(color).frame(width: 14, height: 14)
                Text(verdictText).font(.headline)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(.footnote, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(8)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack {
                Button("Activer JIT (StikDebug)") { openStikDebug() }
                    .buttonStyle(.bordered)
                Spacer()
                Button(running ? "…" : "Lancer le test") { runProbe() }
                    .buttonStyle(.borderedProminent)
                    .disabled(running)
            }
        }
        .padding()
    }

    private var color: Color {
        switch verdict {
        case .unknown: return .gray
        case .pass: return .green
        case .fail: return .red
        case .blocked: return .orange
        }
    }
    private var verdictText: String {
        switch verdict {
        case .unknown: return "Pas encore testé"
        case .pass: return "JIT OK (0x42 exécuté)"
        case .fail: return "Échec du JIT"
        case .blocked: return "Bloqué : JIT non activé"
        }
    }

    private func add(_ s: String) { log.append(s) }

    private func openStikDebug() {
        let pid = getpid()
        // L'identifiant de bundle est lu à l'exécution : un sideloader peut l'avoir renommé.
        let bundleId = Bundle.main.bundleIdentifier ?? "com.obelisk.jitprobe"
        var comps = URLComponents()
        comps.scheme = "stikdebug"
        comps.host = "enable-jit"
        comps.queryItems = [
            .init(name: "bundle-id", value: bundleId),
            .init(name: "pid", value: String(pid)),
            .init(name: "script-name", value: "universal.js"),
        ]
        guard let url = comps.url else { return }
        add("Ouverture de StikDebug (\(bundleId), pid \(pid))…")
        UIApplication.shared.open(url, options: [:]) { ok in
            add(ok ? "StikDebug ouvert. Reviens ici puis lance le test." :
                     "StikDebug introuvable. Installe-le d'abord.")
        }
    }

    private func runProbe() {
        running = true
        log = []
        add("Vérification de l'état débogué…")

        // On ne déclenche JAMAIS le brk sans débogueur attaché. CS_DEBUGGED reste levé après
        // un détachement, donc on exige AUSSI P_TRACED (traceur réellement présent).
        guard jp_is_debugged() else {
            add("CS_DEBUGGED absent. Active d'abord le JIT via StikDebug.")
            verdict = .blocked; running = false; return
        }
        guard jp_is_traced() else {
            add("CS_DEBUGGED présent mais aucun traceur attaché (P_TRACED faux).")
            add("Réactive le JIT via StikDebug juste avant de lancer le test.")
            verdict = .blocked; running = false; return
        }
        // Un débogueur attaché dès le lancement = Xcode (lldb). Il intercepte le brk #0xf00d
        // qu'il ne sait pas servir, et gèle l'app. StikDebug s'attache après le lancement.
        if jp_traced_at_launch() {
            add("Débogueur attaché dès le lancement : c'est Xcode (lldb), qui gèle l'app sur le brk.")
            add("Arrête la session Xcode, relance l'app depuis l'écran d'accueil, puis attache StikDebug.")
            verdict = .blocked; running = false; return
        }
        add("CS_DEBUGGED + P_TRACED présents, attache après lancement (StikDebug).")

        #if targetEnvironment(simulator)
        add("Simulateur : le chemin brk n'est pas exécuté ici. Build pour appareil réel.")
        verdict = .blocked
        running = false
        return
        #else
        // Filet de sécurité : si le brk partait sans serveur en face, il renverra NULL au lieu
        // de tuer l'app.
        jp_install_trap_fallback()

        let length = 0x4000 // 16 Ko
        add("Mémoire allouable avant : \(jp_available_memory() / (1024*1024)) Mo")

        // NULL => le débogueur alloue lui-même la région RX (sinon elle resterait RW).
        guard let exec = JIT26PrepareRegion(nil, length) else {
            add("JIT26PrepareRegion a renvoyé NULL (brk non servi ?). JIT indisponible.")
            verdict = .fail; JIT26Detach(); running = false; return
        }
        let addr = UInt(bitPattern: exec)
        add(String(format: "Région RX du débogueur : 0x%llx", UInt64(addr)))
        if addr >= 0x1000000000 {
            add("⚠︎ adresse ≥ 64 Gio : hors de la plage acceptée par StikJIT.")
        }
        let prot = Int(jp_region_prot(exec))
        if prot >= 0 {
            add("Protection RX : cur=\(protString(prot & 7)) max=\(protString((prot >> 3) & 7))")
        }

        guard let rw = jp_make_rw_alias(exec, length) else {
            add("Alias RW impossible (vm_remap)."); verdict = .fail
            JIT26Detach(); running = false; return
        }
        add(String(format: "Alias RW : 0x%llx", UInt64(UInt(bitPattern: rw))))

        jp_write_return42(rw, exec)
        add("Code témoin écrit (mov w0,#0x42 ; ret), cache invalidé.")

        JIT26Detach()
        add("Détaché.")

        let r = jp_call(exec)
        add("Résultat de l'appel : \(String(format: "0x%x", r))")
        if r == 0x42 {
            verdict = .pass
            add("Succès : le code JIT s'est exécuté.")
        } else {
            verdict = .fail
            add("Valeur inattendue (attendu 0x42).")
        }
        running = false
        #endif
    }

    private func protString(_ p: Int) -> String {
        var s = ""
        s += (p & 1) != 0 ? "r" : "-"
        s += (p & 2) != 0 ? "w" : "-"
        s += (p & 4) != 0 ? "x" : "-"
        return s
    }
}
