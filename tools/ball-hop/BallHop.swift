import Foundation
import UIKit
import QuartzCore

// Ball Hop: a one-touch runner. A ball rolls along a pitch; tap (hold for higher) to hop over
// small cars on the ground, and to stay under or clear the boosting cars in the air.
// Own pixel art, drawn in code; no sound, no assets, no JIT, no Metal.
//
// Cost: a 192x72 bitmap drawn with Core Graphics on the main thread at 30 frames a second (15 when
// the phone is hot or in Low Power Mode), only while a run is on. Ready and game over draw one
// frame and stop. BallHopView is the whole game; the best score is kept in UserDefaults.
//
// Standalone for now (tools/ball-hop); Madeira's starting screen will use it later.

// MARK: - Rules (pure)


/// The game's rules, in pixels of the 192x72 picture, y counted up from the ground.
struct BallHopWorld {
    static let width = 192.0, height = 72.0
    static let groundY = 62.0            // the ground's top row, counted down from the top
    static let ballX = 30.0, radius = 5.0
    static let gravity = 560.0, jumpSpeed = 200.0, cutSpeed = 100.0
    static let startSpeed = 72.0, topSpeed = 160.0
    /// Flying cars: low ones must be hopped over, high ones let the ball roll under.
    static let lowFlight = 7.0, highFlight = 15.0
    static let carWidth = 20.0, carHeight = 8.0
    static let flyingFrom = 150, pairsFrom = 400

    enum Phase: Equatable { case ready, running, over }
    struct Car: Equatable {
        var x: Double
        var bottom: Double      // 0 on the ground
        var shape: Int          // 0 wedge, 1 tall
        var paint: Int
        var flying: Bool { bottom > 0 }
    }

    private(set) var phase = Phase.ready
    private(set) var y = 0.0               // the ball's lowest point above the ground
    private(set) var vy = 0.0
    private(set) var held = false
    private(set) var speed = startSpeed
    private(set) var distance = 0.0
    private(set) var cars: [Car] = []
    private(set) var spin = 0.0
    private(set) var squash = 0.0          // seconds of the landing squash left
    private var nextGap = 140.0
    private var buffered = 0.0             // a press just before landing still hops
    private var rng: UInt64

    init(seed: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) { rng = seed | 1 }

    var score: Int { Int(distance / 8) }
    var grounded: Bool { y < 0.5 }

    mutating func random() -> Double {
        rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
        return Double(rng >> 11) / Double(1 << 53)
    }

    /// A touch went down. Starts a run from ready or game over.
    mutating func press() {
        held = true
        switch phase {
        case .ready, .over:
            let seed = rng
            self = BallHopWorld(seed: seed)
            held = true
            phase = .running
            hop()
        case .running:
            if y < 3 { hop() } else { buffered = 0.12 }
        }
    }
    mutating func release() {
        held = false
        if phase == .running, vy > Self.cutSpeed { vy = Self.cutSpeed }
    }
    private mutating func hop() { vy = Self.jumpSpeed; buffered = 0 }

    /// Moves the world on by dt seconds. True when the ball hit a car this step.
    @discardableResult mutating func step(_ dt: Double) -> Bool {
        guard phase == .running, dt > 0 else { return false }
        let dt = min(dt, 1.0 / 15)
        speed = min(Self.topSpeed, Self.startSpeed + distance * 0.012)
        distance += speed * dt
        spin += speed * dt / Self.radius
        squash = max(0, squash - dt)
        buffered = max(0, buffered - dt)
        // The ball.
        vy -= Self.gravity * dt
        y += vy * dt
        if y <= 0 {
            y = 0
            if vy < -150 { vy = -vy * 0.28; squash = 0.08 } else { vy = 0 }
            if buffered > 0 { hop() }
        }
        // The cars.
        for i in cars.indices { cars[i].x -= (cars[i].flying ? speed + 20 : speed) * dt }
        cars.removeAll { $0.x < -Self.carWidth - 12 }
        nextGap -= speed * dt
        if nextGap <= 0 { spawn() }
        if cars.contains(where: hits) { phase = .over; held = false; return true }
        return false
    }

    private mutating func spawn() {
        let minGap = 70 + speed * 0.55
        nextGap = minGap * (1 + random() * 0.8)
        let paint = Int(random() * 5) % 5, shape = random() < 0.5 ? 0 : 1
        let x = Self.width + 4
        if score >= Self.flyingFrom, random() < 0.3 {
            cars.append(Car(x: x, bottom: random() < 0.5 ? Self.lowFlight : Self.highFlight, shape: shape, paint: paint))
            return
        }
        cars.append(Car(x: x, bottom: 0, shape: shape, paint: paint))
        if score >= Self.pairsFrom, random() < 0.2 {
            cars.append(Car(x: x + Self.carWidth + 2, bottom: 0, shape: 1 - shape, paint: (paint + 2) % 5))
            nextGap += Self.carWidth + 2
        }
    }

    /// The ball (a circle a pixel smaller than drawn) against the car's body (a pixel inside its sprite).
    func hits(_ car: Car) -> Bool {
        let r = Self.radius - 1
        let cx = Self.ballX, cy = y + Self.radius
        let left = car.x + 1, right = car.x + Self.carWidth - 1
        let bottom = car.bottom + (car.flying ? 1 : 0), top = car.bottom + Self.carHeight - 1
        let nx = min(max(cx, left), right), ny = min(max(cy, bottom), top)
        return (cx - nx) * (cx - nx) + (cy - ny) * (cy - ny) < r * r
    }

    /// Test hooks: put a car somewhere, or the ball at a height.
    mutating func place(_ car: Car) { cars = [car]; nextGap = 1e9 }
    mutating func lift(_ height: Double, speed vy: Double = 0) { y = height; self.vy = vy }
}

// MARK: - View (UIKit)

/// The picture: a 192x72 bitmap scaled up without smoothing. Touches down and up are the one button.
final class BallHopView: UIView {
    static let bestKey = "ballHopBest"
    private var world = BallHopWorld()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private let context: CGContext?
    private var best = UserDefaults.standard.integer(forKey: BallHopView.bestKey)
    var onPhase: ((BallHopWorld.Phase, Int) -> Void)?
    /// The game waits for the player's answer: the run is frozen.
    var frozen = false { didSet { if frozen != oldValue { updateLink() } } }

    override init(frame: CGRect) {
        context = CGContext(data: nil, width: Int(BallHopWorld.width), height: Int(BallHopWorld.height), bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        super.init(frame: frame)
        context?.interpolationQuality = .none
        context?.setShouldAntialias(false)
        layer.magnificationFilter = .nearest
        layer.contentsGravity = .resize
        isMultipleTouchEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "Ball Hop"
        accessibilityHint = "Tap to hop over the cars. Hold for a higher hop."
        accessibilityTraits = .allowsDirectInteraction
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(updateLink), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(updateLink), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(updateLink), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(updateLink), name: .NSProcessInfoPowerStateDidChange, object: nil)
        render()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { link?.invalidate() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, world.phase == .running {
            // Gone with the starting screen: the run ends there.
            world.release(); world = BallHopWorld(); onPhase?(.ready, 0)
        }
        updateLink()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !frozen else { return }
        let was = world.phase
        world.press()
        if was != .running { last = 0; onPhase?(.running, 0) }
        updateLink()
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { world.release() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { world.release() }

    /// Runs only while a run is on, the view is on screen and the app is active.
    @objc private func updateLink() {
        let run = world.phase == .running && !frozen && window != nil && UIApplication.shared.applicationState != .background
        guard run else { link?.invalidate(); link = nil; last = 0; render(); return }
        let slow = ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let rate = Float(slow ? 15 : 30)
        if link == nil {
            let link = CADisplayLink(target: WeakTick(self), selector: #selector(WeakTick.tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: rate, preferred: rate)
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = last == 0 ? 1.0 / 30 : now - last
        last = now
        if world.step(dt) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onPhase?(.over, world.score)
            best = max(best, world.score)   // the HI of the next run
            UserDefaults.standard.set(best, forKey: Self.bestKey)
            updateLink()
            return
        }
        render()
    }

    private func render() {
        guard let c = context else { return }
        BallHopDraw.frame(world, best: best, into: c)
        layer.contents = c.makeImage()
    }
}

/// The display link holds its target strongly; this holds the view weakly.
private final class WeakTick: NSObject {
    weak var view: BallHopView?
    init(_ view: BallHopView) { self.view = view }
    @objc func tick(_ link: CADisplayLink) {
        if let view { view.tick(link) } else { link.invalidate() }
    }
}

// MARK: - Drawing


/// One frame of the game into the 192x72 bitmap. CG's y goes up from the bottom; the sprites'
/// rows and BallHopWorld's `top` values go down from the top.
enum BallHopDraw {
    static func frame(_ world: BallHopWorld, best: Int, into c: CGContext) {
        let h = BallHopWorld.height, ground = BallHopWorld.groundY
        let art = BallHopArt.shared
        c.draw(art.sky, in: CGRect(x: 0, y: 0, width: BallHopWorld.width, height: h))
        let hills = -(world.distance * 0.2).truncatingRemainder(dividingBy: BallHopWorld.width).rounded()
        c.draw(art.hills, in: CGRect(x: hills, y: h - ground, width: BallHopWorld.width, height: 16))
        c.draw(art.hills, in: CGRect(x: hills + BallHopWorld.width, y: h - ground, width: BallHopWorld.width, height: 16))
        // The pitch: mown bands that slide with the ball, a bright edge, a dashed line.
        let band = 24.0, shift = (world.distance).truncatingRemainder(dividingBy: band * 2)
        fill(c, BallHopArt.grass, 0, ground, BallHopWorld.width, h - ground)
        var x = -shift.rounded()
        while x < BallHopWorld.width { fill(c, BallHopArt.grassDark, x, ground + 1, band, h - ground - 1); x += band * 2 }
        fill(c, BallHopArt.grassEdge, 0, ground, BallHopWorld.width, 1)
        x = -(world.distance.truncatingRemainder(dividingBy: 16)).rounded()
        while x < BallHopWorld.width { fill(c, BallHopArt.line, x, ground + 5, 8, 1); x += 16 }
        // Cars, with a shadow under the flying ones and their boost flame behind.
        for car in world.cars {
            let top = ground - car.bottom - BallHopWorld.carHeight
            let cx = car.x.rounded()
            if car.flying {
                fill(c, BallHopArt.shadow, cx + 4, ground, 12, 1)
                let flicker = Int(world.distance / 3) % 3
                fill(c, BallHopArt.flame[2], cx + 20, top + 3, Double(5 + flicker), 2)
                fill(c, BallHopArt.flame[1], cx + 20, top + 3, Double(3 + flicker), 2)
                fill(c, BallHopArt.flame[0], cx + 20, top + 3, 2, 2)
            }
            blit(c, art.cars[car.shape][car.paint], cx, top)
        }
        // The ball: its shadow, then the frame for its turn, squashed for a moment on landing.
        let frames = art.ball.count
        let turn = Int((world.spin / (2 * .pi) * Double(frames)).rounded(.down)) % frames
        let ballTop = ground - world.y.rounded() - 2 * BallHopWorld.radius
        if !world.grounded { fill(c, BallHopArt.shadow, BallHopWorld.ballX - 3, ground, 6, 1) }
        let left = BallHopWorld.ballX - BallHopWorld.radius
        if world.squash > 0 {
            c.draw(art.ball[turn], in: CGRect(x: left - 1, y: h - ground, width: 12, height: 8))
        } else {
            blit(c, art.ball[turn], left, ballTop)
        }
        // The score at the top right; the best of earlier runs before it.
        digits(c, world.score, right: BallHopWorld.width - 3, color: BallHopArt.text)
        if best > 0 {
            let hiRight = BallHopWorld.width - 3 - 24 - 6
            digits(c, best, right: hiRight, color: BallHopArt.textDim)
            glyph(c, BallHopArt.font["I"]!, hiRight - 24 - 4, BallHopArt.textDim)
            glyph(c, BallHopArt.font["H"]!, hiRight - 24 - 8, BallHopArt.textDim)
        }
    }
    private static func fill(_ c: CGContext, _ color: CGColor, _ x: Double, _ top: Double, _ w: Double, _ hgt: Double) {
        c.setFillColor(color)
        c.fill(CGRect(x: x, y: BallHopWorld.height - top - hgt, width: w, height: hgt))
    }
    private static func blit(_ c: CGContext, _ image: CGImage, _ x: Double, _ top: Double) {
        let w = Double(image.width), hgt = Double(image.height)
        c.draw(image, in: CGRect(x: x, y: BallHopWorld.height - top - hgt, width: w, height: hgt))
    }
    /// Five digits, padded with zeros, right-aligned at `right`, 3 rows from the top.
    private static func digits(_ c: CGContext, _ value: Int, right: Double, color: CGColor) {
        let text = String(format: "%05d", min(value, 99999))
        for (i, ch) in text.enumerated() {
            if let rows = BallHopArt.font[ch] { glyph(c, rows, right - 24 + Double(i) * 4 + 1, color) }
        }
    }
    private static func glyph(_ c: CGContext, _ rows: [String], _ x: Double, _ color: CGColor) {
        for (r, row) in rows.enumerated() {
            for (col, bit) in row.enumerated() where bit == "1" { fill(c, color, x + Double(col), 3 + Double(r), 1, 1) }
        }
    }
}

/// The sprites, made once from the drawings below.
final class BallHopArt {
    static let shared = BallHopArt()
    static func rgb(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    static let grass = rgb(0x2E7D4F), grassDark = rgb(0x286E45), grassEdge = rgb(0x5FD08A), line = rgb(0xD9E6DA)
    static let shadow = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35)
    static let flame = [rgb(0xFFE08A), rgb(0xFFA03A), rgb(0xE8502A)]
    static let text = rgb(0xEEF1FF), textDim = rgb(0x8E97BF)
    /// Body and its shade: orange, blue, green, purple, red.
    static let paints: [(UInt32, UInt32)] = [(0xF28C28, 0xB35F12), (0x3D7DF2, 0x24499E), (0x46C46E, 0x2A7D45),
                                             (0xA061E8, 0x6A3AA6), (0xE85050, 0x9E2E2E)]
    /// Two cars of our own, nose to the left (they drive at the ball). B body, D shade, W glass,
    /// K tyre, H hub, L headlight, R tail light, S wing.
    static let carShapes: [[String]] = [
        [   // A low wedge with a rear wing.
            "......DDDDDD....SSS.",
            "....DDWWWWWBD....S..",
            "..DDBWWWWWWBBDDDDSD.",
            "LBBBBBBBBBBBBBBBBBBR",
            "BBBBBBBBBBBBBBBBBBBD",
            "DDDKKKDDDDDDDDKKKDDD",
            "..KKHKK......KKHKK..",
            "...KKK........KKK...",
        ],
        [   // A tall, square one on big tyres.
            "...DDDDDDDDDDD......",
            "..DWWWWBWWWWWWD.....",
            ".DWWWWWBWWWWWWWD....",
            "LBBBBBBBBBBBBBBBBBBR",
            "BBBBBBBBBBBBBBBBBBBD",
            "DKKKKDDDDDDDDDKKKKDD",
            ".KKHHKK......KKHHKK.",
            "..KKKK........KKKK..",
        ],
    ]
    static let font: [Character: [String]] = [
        "0": ["111", "101", "101", "101", "111"], "1": ["010", "110", "010", "010", "111"],
        "2": ["111", "001", "111", "100", "111"], "3": ["111", "001", "111", "001", "111"],
        "4": ["101", "101", "111", "001", "001"], "5": ["111", "100", "111", "001", "111"],
        "6": ["111", "100", "111", "101", "111"], "7": ["111", "001", "010", "010", "010"],
        "8": ["111", "101", "111", "101", "111"], "9": ["111", "101", "111", "001", "111"],
        "H": ["101", "101", "111", "101", "101"], "I": ["111", "010", "010", "010", "111"],
    ]

    let sky: CGImage, hills: CGImage
    let cars: [[CGImage]]
    let ball: [CGImage]

    private init() {
        sky = Self.paint(192, 72) { px in
            for y in 0..<72 {
                let t = Double(y) / 72
                let color = (UInt32(14 + 16 * t) << 16) | (UInt32(20 + 22 * t) << 8) | UInt32(48 + 37 * t)
                for x in 0..<192 { px(x, y, color) }
            }
            var seed: UInt32 = 0x5EED
            for _ in 0..<26 {
                seed = seed &* 1103515245 &+ 12345; let x = Int(seed >> 16) % 192
                seed = seed &* 1103515245 &+ 12345; let y = Int(seed >> 16) % 34
                px(x, y, (seed >> 8) & 1 == 0 ? 0xC8D0FF : 0x7F8AC0)
            }
        }
        hills = Self.paint(192, 16) { px in
            for x in 0..<192 {
                let far = 8 + 4 * sin(Double(x) / 192 * 2 * .pi * 2) + 2 * sin(Double(x) / 192 * 2 * .pi * 5)
                let near = 11 + 3 * sin(Double(x) / 192 * 2 * .pi * 3 + 1)
                for y in 0..<16 {
                    let fromBottom = 16 - Double(y)
                    if fromBottom <= near - 6 { px(x, y, 0x22305A) } else if fromBottom <= far { px(x, y, 0x1A2448) }
                }
            }
        }
        cars = Self.carShapes.map { rows in
            Self.paints.map { body, shade in
                let colors: [Character: UInt32] = ["B": body, "D": shade, "W": 0x9FD8FF, "K": 0x1B1D22, "H": 0x8A90A0,
                                                   "L": 0xFFE680, "R": 0xFF4A4A, "S": shade]
                return Self.paint(rows[0].count, rows.count) { px in
                    for (y, row) in rows.enumerated() {
                        for (x, ch) in row.enumerated() { if let color = colors[ch] { px(x, y, color) } }
                    }
                }
            }
        }
        // Eight turns of the ball: a light ball with an orange band and a dark spot that roll
        // with it, under a light that stays put (top left).
        ball = (0..<8).map { frame in
            let angle = Double(frame) / 8 * 2 * .pi
            return Self.paint(10, 10) { px in
                for y in 0..<10 {
                    for x in 0..<10 {
                        let dx = Double(x) - 4.5, dy = Double(y) - 4.5, d = dx * dx + dy * dy
                        guard d <= 25 else { continue }
                        if d > 17 { px(x, y, 0x3A3F4C); continue }
                        let u = dx * cos(angle) + dy * sin(angle), v = -dx * sin(angle) + dy * cos(angle)
                        if (u + 1.8) * (u + 1.8) + (v + 2.4) * (v + 2.4) < 1.6 { px(x, y, 0x2B2F3A) }
                        else if abs(v) < 1.1 { px(x, y, dx + dy > 3 ? 0xC86A2C : 0xFF8A3D) }
                        else { px(x, y, dx + dy > 3 ? 0xC9CDD6 : 0xF2F2F2) }
                    }
                }
            }
        }
    }

    /// A w x h image from a function that sets pixels (rows counted down from the top).
    private static func paint(_ w: Int, _ h: Int, _ draw: ((Int, Int, UInt32) -> Void) -> Void) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setShouldAntialias(false)
        draw { x, y, color in
            c.setFillColor(rgb(color))
            c.fill(CGRect(x: x, y: h - 1 - y, width: 1, height: 1))
        }
        return c.makeImage()!
    }
}

