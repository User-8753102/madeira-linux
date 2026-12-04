import SwiftUI

// A test app around BallHopView: the game in a card, its best score and what a touch does.
// Build and run with ./run.sh (iOS Simulator, no Xcode project).

@main struct BallHopApp: App {
    var body: some Scene { WindowGroup { BallHopScreen().preferredColorScheme(.dark) } }
}

final class BallHopState: ObservableObject {
    @Published var phase = BallHopWorld.Phase.ready
    @Published var score = 0
    @Published var best = UserDefaults.standard.integer(forKey: BallHopView.bestKey)
}

private struct BallHopCanvas: UIViewRepresentable {
    let state: BallHopState
    func makeUIView(context: Context) -> BallHopView {
        let view = BallHopView(frame: .zero)
        view.onPhase = { phase, score in
            state.phase = phase
            if phase == .over { state.score = score; state.best = max(state.best, score) }
        }
        return view
    }
    func updateUIView(_ view: BallHopView, context: Context) {}
}

struct BallHopScreen: View {
    @StateObject private var state = BallHopState()
    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.08, blue: 0.11).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "gamecontroller.fill").foregroundStyle(.secondary)
                    Text("Ball Hop").font(.headline)
                    if state.best > 0 { Text("Best \(state.best)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
                }
                BallHopCanvas(state: state)
                    .aspectRatio(BallHopWorld.width / BallHopWorld.height, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        if state.phase != .running {
                            Text(state.phase == .over ? "\(state.score) · Tap to play again" : "Tap to play")
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(.black.opacity(0.45), in: Capsule())
                                .allowsHitTesting(false)
                        }
                    }
                Text("Tap to hop over the cars, hold for a higher hop. Boosting cars: hop the low ones, stay under the high ones.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .frame(maxWidth: 620)
            .padding(20)
        }
        .foregroundStyle(.white)
    }
}
