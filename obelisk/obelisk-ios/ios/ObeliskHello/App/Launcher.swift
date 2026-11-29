import GameController
import SwiftUI

// Lanceur (16 nov. 2026) : l'accueil façon Obelisk pour Rocket League, Epic seulement. L'ancien écran de
// test reste dans Réglages › Diagnostics.
struct LauncherView: View {
    @ObservedObject var r = Runner.shared
    @ObservedObject var epic = EpicAccount.shared
    @StateObject private var pad = LauncherPad()
    @State private var showLogin = false
    @State private var showSettings = false
    @State private var preparing = false
    @State private var download: Task<Void, Never>?
    @State private var downloadProgress: Double?
    @State private var downloadText = ""
    @State private var downloadError: String?
    @State private var gameInstalled = RocketLeague.gameInstalled
    @State private var jitReady = jp_is_debugged() && jp_is_traced()
    @State private var keyboardVisible = false
    @AppStorage("launcher.lastLaunch") private var lastLaunch: Double = 0
    @AppStorage("launcher.playSeconds") private var playSeconds: Double = 0

    private let green = Color(red: 0.30, green: 0.60, blue: 0.16)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color(white: 0.11).ignoresSafeArea()
                banner(width: geo.size.width, height: geo.size.height * 0.55)
                VStack(alignment: .leading, spacing: 0) {
                    Spacer().frame(height: geo.size.height * 0.32)
                    HStack(alignment: .top, spacing: 20) {
                        cover.frame(width: geo.size.height * 0.36, height: geo.size.height * 0.48)
                        VStack(alignment: .leading, spacing: 14) {
                            Spacer().frame(height: geo.size.height * 0.20)
                            actions
                            if download != nil {
                                downloadStatus
                            } else if r.running || preparing {
                                progress
                            } else {
                                stats
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    Spacer()
                }
                account.frame(maxWidth: .infinity, alignment: .topTrailing).padding(14)
                // Écran du jeu dans la même fenêtre (pas une feuille plein écran) : la manette virtuelle d'iOS se dessine
                // au-dessus de la fenêtre, donc au-dessus du jeu.
                if r.showDesktop && !showSettings { gameLayer }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showLogin) {
            NavigationStack {
                EpicLoginView { code in
                    showLogin = false
                    Task { await epic.finishLogin(authorizationCode: code) }
                }
                .navigationTitle("Connexion à Epic Games")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { showLogin = false } } }
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: { gameInstalled = RocketLeague.gameInstalled }) {
            LauncherSettings()
        }
        .onAppear {
            gameInstalled = RocketLeague.gameInstalled
            pad.onA = launch
            pad.onY = { if download == nil { showSettings = true } }
        }
        .onChange(of: r.running) { _, running in
            if running { lastLaunch = Date().timeIntervalSince1970 }
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
            if r.running { playSeconds += 60 }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            jitReady = jp_is_debugged() && jp_is_traced()
        }
    }

    private var gameLayer: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            DesktopView(guest: r.desktopSize, keyboardVisible: keyboardVisible).ignoresSafeArea(.container)
            HStack {
                Button("F10") { wsd_ios_type(0x6D, 0, nil) }
                Button(keyboardVisible ? "Masquer le clavier" : "Clavier") { keyboardVisible.toggle() }
                Button("Lanceur") { keyboardVisible = false; r.showDesktop = false }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .opacity(0.6)
            .padding(8)
        }
        .onAppear { TouchPad.shared.show() }
        .onDisappear { TouchPad.shared.hide() }
    }

    // ---- éléments ----

    @ViewBuilder private func banner(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            if let img = epic.banner {
                Image(uiImage: img).resizable().scaledToFill().frame(width: width, height: height).clipped()
            } else {
                Rectangle().fill(Color(white: 0.17)).frame(width: width, height: height)
            }
            LinearGradient(colors: [.clear, Color(white: 0.11)], startPoint: .center, endPoint: .bottom)
                .frame(width: width, height: height)
        }
        .ignoresSafeArea(edges: .top)
    }

    private var cover: some View {
        Group {
            if let img = epic.cover {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack { Color(white: 0.22); Text("Rocket League").font(.headline).foregroundStyle(.secondary) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
    }

    private var account: some View {
        Group {
            if let name = epic.displayName, epic.loggedIn {
                HStack(spacing: 8) {
                    Circle().fill(Color.blue).frame(width: 26, height: 26)
                        .overlay(Text(String(name.prefix(1)).uppercased()).font(.footnote.bold()))
                    Text(name).font(.subheadline.weight(.semibold))
                }
                .padding(.vertical, 6).padding(.horizontal, 10)
                .background(.black.opacity(0.55), in: Capsule())
            } else {
                Button { showLogin = true } label: {
                    Label("Se connecter à Epic", systemImage: "person.crop.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(epic.busy)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if gameInstalled && !jitReady && !r.arenaReady {
                Button { r.attach() } label: {
                    Label("Activer le JIT", systemImage: "bolt.fill").font(.headline.weight(.bold))
                        .padding(.horizontal, 20).padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent).tint(.blue)
            }
            if gameInstalled {
                Button(action: launch) {
                    Label(r.running ? "EN COURS" : "LANCER", systemImage: "play.fill")
                        .font(.headline.weight(.bold)).tracking(1)
                        .padding(.horizontal, 26).padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent).tint(green)
                .disabled(r.running || r.finished || preparing || !epic.loggedIn || !(jitReady || r.arenaReady))
            } else if let download {
                Button("Interrompre le téléchargement") { download.cancel() }
                    .buttonStyle(.bordered)
                    .disabled(download.isCancelled)
            } else {
                Button(action: startDownload) {
                    Label("Télécharger Rocket League", systemImage: "arrow.down.circle")
                        .font(.headline.weight(.bold))
                        .padding(.horizontal, 16).padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent).tint(green)
                .disabled(epic.busy || r.running || r.finished || preparing)
            }
            Button { showSettings = true } label: { Image(systemName: "gearshape.fill").padding(10) }
                .buttonStyle(.bordered).clipShape(Circle())
                .accessibilityLabel("Réglages")
                .disabled(download != nil)
            if r.running && !r.showDesktop && r.desktopSize.width > 0 {
                Button("Revenir au jeu") { r.showDesktop = true }.buttonStyle(.bordered)
            }
        }
    }

    private var stats: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 26) {
                stat("DERNIER LANCEMENT", lastLaunch == 0 ? "—" : Date(timeIntervalSince1970: lastLaunch).formatted(date: .abbreviated, time: .omitted))
                stat("TEMPS SUR IPHONE", String(format: "%.1f h", playSeconds / 3600))
                stat("PLACE LIBRE", String(format: "%.1f Go", Double(RocketLeague.freeSpace()) / 1e9))
                stat("TÉLÉPHONE", thermalText)
            }
            if let e = downloadError ?? epic.lastError ?? (r.status.isEmpty || r.status.hasPrefix("Prêt") ? nil : r.status) {
                Text(e).font(.footnote).foregroundStyle(.orange).lineLimit(2)
            }
            if !epic.loggedIn { Text("Connecte ton compte Epic pour accéder à Rocket League.").font(.footnote).foregroundStyle(.secondary) }
            if gameInstalled && !jitReady && !r.arenaReady { Text("Ouvre l’app depuis l’écran d’accueil, puis « Activer le JIT » (StikDebug).").font(.footnote).foregroundStyle(.secondary) }
            if pad.connected { Text(gameInstalled ? "Ⓐ Lancer · Ⓨ Réglages" : "Ⓨ Réglages").font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var downloadStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let downloadProgress {
                ProgressView(value: downloadProgress)
            } else {
                ProgressView()
            }
            Text(downloadText).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func startDownload() {
        guard download == nil, !gameInstalled, !r.running, !preparing else { return }
        guard epic.loggedIn else { showLogin = true; return }
        downloadError = nil
        downloadProgress = nil
        downloadText = "Connexion au serveur Epic…"
        download = Task {
            defer { download = nil }
            do {
                let source = try await epic.rocketLeagueDownloadSources()
                try await EpicGameDownload.install(mirrors: source.mirrors, manifestHash: source.hash,
                                                   destination: RocketLeague.game, executable: RocketLeague.exe) { done, total in
                    downloadProgress = Double(done) / Double(total)
                    let bytes = ByteCountFormatter.string(fromByteCount: done, countStyle: .file)
                    let size = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                    downloadText = "\(bytes) sur \(size)"
                }
                gameInstalled = RocketLeague.gameInstalled
            } catch {
                if Task.isCancelled {
                    downloadError = "Téléchargement interrompu. Relance-le pour reprendre."
                } else {
                    // Les erreurs d’URLSession peuvent contenir l’URL signée du manifeste.
                    downloadError = (error as? EpicDownloadError)?.errorDescription
                        ?? (error as? EpicError)?.errorDescription
                        ?? "Téléchargement interrompu. Vérifie la connexion et l’espace libre, puis réessaie."
                }
            }
        }
    }

    private var progress: some View {
        let steps = ["Préparation", "Anti-triche", "Chargement", "Connexion Epic", "Menu"]
        let s = r.rlStage.lowercased()
        let at: Int = preparing ? 0 : s.contains("menu") || s.contains("free play") ? 5 : s.contains("swapchain") || s.contains("viewport") ? 3
            : s.contains("jeu lancé") || s.contains("eac") ? 2 : s.contains("wine") ? 1 : 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(steps.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(i < at ? "Terminé" : i == at ? "En cours" : "À venir").font(.caption2)
                            .foregroundStyle(i < at ? .green : i == at ? .orange : .secondary)
                        Text(steps[i]).font(.caption.weight(.semibold))
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(white: i == at ? 0.20 : 0.15), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            Text(r.rlStage.isEmpty ? "Préparation…" : r.rlStage).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold))
        }
    }

    private var thermalText: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Frais"
        case .fair: return "Tiède"
        case .serious: return "Chaud"
        case .critical: return "Très chaud"
        @unknown default: return "?"
        }
    }

    // ---- lancement ----

    private func launch() {
        guard gameInstalled, download == nil, !r.running, !r.finished, !preparing,
              epic.loggedIn, jitReady || r.arenaReady else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                try await epic.stageLaunchArguments()
            } catch {
                epic.lastError = "Code Epic indisponible : \(error.localizedDescription)"
                return
            }
            r.rlSansEpic = false
            r.runRocketLeague()
        }
    }
}

// Commandes tactiles (16 nov.) : manette virtuelle d'iOS (GCVirtualController). Elle apparaît comme une vraie manette :
// input-ios la transmet au jeu comme n'importe quelle manette. Seulement en jeu, et seulement sans manette physique.
@MainActor
final class TouchPad {
    static let shared = TouchPad()
    private var virtual: GCVirtualController?

    func show() {
        guard UserDefaults.standard.object(forKey: "launcher.touch") as? Bool ?? true, virtual == nil else { return }
        let physical = GCController.controllers().contains { $0.extendedGamepad != nil && !$0.isSnapshot && $0.vendorName != "Virtual Controller" }
        if physical { return }
        let config = GCVirtualController.Configuration()
        config.elements = [GCInputLeftThumbstick, GCInputButtonA, GCInputButtonB, GCInputButtonX, GCInputButtonY,
                           GCInputLeftTrigger, GCInputRightTrigger, GCInputLeftShoulder, GCInputRightShoulder]
        let v = GCVirtualController(configuration: config)
        v.connect()
        virtual = v
    }

    func hide() {
        virtual?.disconnect()
        virtual = nil
    }
}

// Boutons de la manette dans le lanceur (le jeu reçoit la manette par input-ios une fois lancé).
@MainActor
final class LauncherPad: ObservableObject {
    @Published var connected = false
    var onA: (() -> Void)?
    var onY: (() -> Void)?
    private var observers: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.bind() }
        })
        observers.append(nc.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.bind() }
        })
        bind()
    }

    private func bind() {
        let pads = GCController.controllers().compactMap { $0.extendedGamepad }
        connected = !pads.isEmpty
        for p in pads {
            p.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, !Runner.shared.showDesktop else { return }
                Task { @MainActor in self?.onA?() }
            }
            p.buttonY.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, !Runner.shared.showDesktop else { return }
                Task { @MainActor in self?.onY?() }
            }
        }
    }
}

struct LauncherSettings: View {
    @ObservedObject var r = Runner.shared
    @ObservedObject var epic = EpicAccount.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("launcher.touch") private var touch = true

    var body: some View {
        NavigationStack {
            Form {
                Section("Compte Epic") {
                    if let name = epic.displayName, epic.loggedIn {
                        LabeledContent("Connecté", value: name)
                        Button("Se déconnecter d’Epic", role: .destructive) { epic.logout() }
                    } else {
                        Text("Pas de compte connecté")
                    }
                }
                Section("Commandes") {
                    Toggle("Commandes tactiles sans manette", isOn: $touch)
                    Text("Joystick à gauche, A/B/X/Y à droite, gâchettes et boutons d’épaule en haut. Masquées dès qu’une manette est connectée.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Moteur") {
                    Picker("Mémoire JIT (arène)", selection: $r.rlArenaMB) {
                        Text("512 Mio").tag(512)
                        Text("768 Mio").tag(768)
                        Text("1024 Mio").tag(1024)
                        Text("1152 Mio").tag(1152)
                    }
                    .disabled(r.running || r.finished)
                }
                Section("Diagnostics") {
                    NavigationLink("Écran de test et journaux") { MainView() }
                }
            }
            .navigationTitle("Réglages")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
    }
}
