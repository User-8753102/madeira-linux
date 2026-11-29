import Darwin
import SwiftUI
import UIKit

@main
struct FexHelloApp: App {
    init() { jp_capture_launch_state() }

    var body: some Scene {
        WindowGroup { ArenaView() }
    }
}

private struct ArenaView: View {
    @State private var result = "Ouvrir StikDebug après le lancement."

    var body: some View {
        VStack(spacing: 16) {
            Text("FexHello").font(.title)
            Button("Attacher StikDebug") { attach() }
            Button("Tester l’arène") { result = checkArena() }
            Button("Hello x86-64") { result = runHello() }
            Text(result).textSelection(.enabled)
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
                if !opened { result = "Impossible d’ouvrir StikDebug." }
            }
        }
    }

    private func runHello() -> String {
        guard let url = Bundle.main.url(forResource: "hello", withExtension: "elf"),
              let elf = try? Data(contentsOf: url) else {
            return "Le témoin ELF embarqué est introuvable."
        }

        return withArena(size: Int(FH_HELLO_ARENA_SIZE)) { arena in
            var output = [CChar](repeating: 0, count: 512)
            let capacity = output.count
            let status = elf.withUnsafeBytes { bytes in
                fh_run_hello(&arena, bytes.baseAddress, bytes.count, &output, capacity)
            }
            let text = String(cString: output)
            return status < 0 ? text : "\(text)Statut de sortie x86-64 : \(status)"
        }
    }

    private func checkArena() -> String {
        withArena(size: Int(vm_page_size)) { arena in
            var slice = FHCodeSlice()
            // mov w0, #0x42 ; ret
            let code: [UInt32] = [0x52800840, 0xd65f03c0]
            let codeSize = code.count * MemoryLayout<UInt32>.stride
            guard fh_arena_allocate(&arena, codeSize, 16, &slice),
                  let writable = slice.rw, let executable = slice.rx else {
                return "L’allocation du témoin a échoué."
            }

            code.withUnsafeBytes { bytes in
                if let source = bytes.baseAddress {
                    writable.copyMemory(from: source, byteCount: bytes.count)
                }
            }
            fh_slice_publish(slice)
            let value = jp_call(executable)
            return value == 0x42 ? "Arène RX/RW validée par le témoin ARM64 (0x42)." :
                "Retour inattendu du témoin ARM64 : \(value)."
        }
    }

    private func withArena(size: Int, _ run: (inout FHCodeArena) -> String) -> String {
        #if targetEnvironment(simulator)
        return "Le protocole StikDebug se vérifie sur iPhone."
        #else
        guard !jp_traced_at_launch(), jp_is_debugged(), jp_is_traced() else {
            return "Lancer depuis l’écran d’accueil, puis attacher StikDebug."
        }

        jp_install_trap_fallback()
        var arena = FHCodeArena()
        var detachRequested = false
        defer {
            if !detachRequested && jp_is_traced() { JIT26Detach() }
            fh_arena_close(&arena)
        }

        guard let region = JIT26PrepareRegion(nil, size) else {
            return "StikDebug n’a renvoyé aucune adresse pour \(size / 1024) Kio."
        }
        let capacity = 256
        var details = [CChar](repeating: 0, count: capacity)
        if let error = fh_arena_open_error(&arena, region, size, &details, capacity) {
            let address = String(UInt(bitPattern: region), radix: 16)
            let summary = "\(String(cString: error)) (\(size / 1024) Kio, RX 0x\(address))."
            let detail = String(cString: details)
            return detail.isEmpty ? summary : "\(summary)\n\(detail)"
        }
        guard jp_is_traced() else { return "Le traceur s’est détaché pendant la préparation." }
        detachRequested = true
        JIT26Detach()
        return run(&arena)
        #endif
    }
}
