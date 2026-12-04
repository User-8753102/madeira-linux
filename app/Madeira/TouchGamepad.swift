import Foundation
import SwiftUI
import UIKit

// MARK: - Pure touch state (also compiled by the host regression test)
struct GamepadSample: Equatable, Sendable {
    var buttons: UInt16 = 0
    var lt: UInt8 = 0, rt: UInt8 = 0
    var lx: Int16 = 0, ly: Int16 = 0, rx: Int16 = 0, ry: Int16 = 0

    static func axis(_ value: Double) -> Int16 {
        guard value.isFinite else { return 0 }
        let v = max(-1, min(1, value))
        return Int16((v * (v < 0 ? 32768 : 32767)).rounded())
    }

    /// Same arbitration as the fork: a physical stick outside its XInput
    /// dead zone wins; otherwise use a deflected touch stick. A resting touch
    /// stick must not erase a small physical deflection.
    static func merge(physical p: Self, touch t: Self) -> Self {
        var result = p
        result.buttons |= t.buttons
        result.lt = max(p.lt, t.lt); result.rt = max(p.rt, t.rt)
        if hypot(Double(p.lx), Double(p.ly)) <= 7849 && (t.lx != 0 || t.ly != 0) {
            result.lx = t.lx; result.ly = t.ly
        }
        if hypot(Double(p.rx), Double(p.ry)) <= 8689 && (t.rx != 0 || t.ry != 0) {
            result.rx = t.rx; result.ry = t.ry
        }
        return result
    }
}

enum TouchPadAction {
    static let buttons: [String: UInt16] = [
        "A": 0x1000, "B": 0x2000, "X": 0x4000, "Y": 0x8000,
        "D↑": 1, "D↓": 2, "D←": 4, "D→": 8,
        "LB": 0x0100, "RB": 0x0200, "L3": 0x0040, "R3": 0x0080,
        "Menu": 0x0010, "View": 0x0020, "Guide": 0x0400
    ]
    static func supported(_ name: String) -> Bool {
        buttons[name] != nil || ["LT", "RT", "LS", "RS", SteeringWheel.action].contains(name)
    }
    static func vector(x: Double, y: Double) -> (Double, Double) {
        guard x.isFinite && y.isFinite else { return (0, 0) }
        let length = max(1, hypot(x, y))
        return (x / length, y / length)
    }
    static func sample(_ name: String, x: Double = 0, y: Double = 0) -> GamepadSample {
        var result = GamepadSample()
        result.buttons = buttons[name] ?? 0
        if name == "LT" { result.lt = 255 }
        if name == "RT" { result.rt = 255 }
        let (x, y) = vector(x: x, y: y)
        if name == "LS" { result.lx = GamepadSample.axis(x); result.ly = GamepadSample.axis(y) }
        if name == "RS" { result.rx = GamepadSample.axis(x); result.ry = GamepadSample.axis(y) }
        // The wheel steers the left stick's X axis only; `x` is its turn, -1...1.
        if name == SteeringWheel.action { result.lx = GamepadSample.axis(x) }
        return result
    }
}

/// On-screen steering wheel (pad action "Wheel"). Turning the finger around the
/// wheel's centre, not dragging it, steers: the left stick's X axis follows the
/// wheel's angle in proportion, full deflection at `lockDegrees` either way.
/// The wheel starts straight under every new touch and the overlay drops the
/// hold on release, so the stick returns to centre when the finger lifts.
struct SteeringWheel: Equatable {
    static let action = "Wheel"
    /// Turn, in degrees, that gives full lock (stick X at ±1).
    static let lockDegrees = 90.0
    /// Inside this fraction of the radius the finger's angle swings wildly for a
    /// tiny move, so it is not tracked there; leaving the hub re-anchors without a jump.
    static let hubFraction = 0.2

    /// Current wheel angle in degrees, clockwise positive, within ±lockDegrees.
    private(set) var degrees = 0.0
    private var lastAngle: Double?

    /// -1 (full left) ... 1 (full right).
    var turn: Double { degrees / Self.lockDegrees }

    /// Feed the finger's offset from the wheel's centre in SCREEN coordinates
    /// (y grows downward, so a growing atan2 angle is a clockwise turn).
    /// Returns the new turn.
    @discardableResult
    mutating func track(dx: Double, dy: Double, radius: Double) -> Double {
        guard dx.isFinite, dy.isFinite, radius > 0,
              hypot(dx, dy) >= radius * Self.hubFraction else { lastAngle = nil; return turn }
        let angle = atan2(dy, dx) * 180 / .pi
        if let last = lastAngle {
            var delta = angle - last
            if delta > 180 { delta -= 360 } else if delta < -180 { delta += 360 }
            degrees = min(max(degrees + delta, -Self.lockDegrees), Self.lockDegrees)
        }
        lastAngle = angle
        return turn
    }
}

struct TouchGamepadState {
    private struct Hold { var control: UUID; var value: GamepadSample }
    private var allowed = Set<UUID>()
    private var holds: [UUID: Hold] = [:]
    private var suspendedConnection = false
    private(set) var acceptingInput = true
    /// Player 1 stays connected at rest for the whole session, even with no
    /// visible touch control (GamepadInput.reserveSessionSlot). Layout changes
    /// and lifecycle clearing release holds but keep the reservation.
    var reserved = false
    var connected: Bool { reserved || (!allowed.isEmpty && (acceptingInput || suspendedConnection)) }

    mutating func configure(_ controls: Set<UUID>, acceptingInput: Bool = true) {
        // Menus temporarily suppress controls, not the controller identity.
        // Preserve an already exposed pad, without connecting one early while
        // the session is still launching. Hiding/removing all controls disconnects.
        suspendedConnection = connected && !controls.isEmpty && !acceptingInput
        self.acceptingInput = acceptingInput
        allowed = controls
        // Layout changes invalidate all in-flight gestures, including remaps
        // which preserve the control's ID.
        clear()
    }
    mutating func update(owner: UUID, control: UUID, value: GamepadSample?) {
        guard acceptingInput, allowed.contains(control), let value else { holds[owner] = nil; return }
        holds[owner] = Hold(control: control, value: value)
    }
    mutating func clear() { holds.removeAll() }
    var sample: GamepadSample {
        var result = GamepadSample()
        for hold in holds.values {
            let s = hold.value
            result.buttons |= s.buttons
            result.lt = max(result.lt, s.lt); result.rt = max(result.rt, s.rt)
            // Duplicate stick controls choose the stronger vector; lexical
            // tie-breaking makes equal opposite inputs deterministic.
            func stronger(_ x: Int16, _ y: Int16, _ a: Int16, _ b: Int16) -> Bool {
                let n = Int64(x) * Int64(x) + Int64(y) * Int64(y)
                let m = Int64(a) * Int64(a) + Int64(b) * Int64(b)
                return n > m || (n == m && (x > a || (x == a && y > b)))
            }
            if stronger(s.lx, s.ly, result.lx, result.ly) { result.lx = s.lx; result.ly = s.ly }
            if stronger(s.rx, s.ry, result.rx, result.ry) { result.rx = s.rx; result.ry = s.ry }
        }
        return result
    }
}
/// Slide between controller buttons: a finger that leaves a button releases it,
/// and the button it slides onto is pressed, without lifting (A/B/A/B through a
/// cutscene, or B held then rolled onto A). Buttons and triggers only; sticks
/// and the wheel keep their finger. Frames are in one shared coordinate space.
enum PadSlideHit {
    /// A held button keeps the finger this far outside its edge, so a thumb
    /// resting on the rim does not flicker between pressed and released.
    static let keepSlop = 10.0

    static func isSlideButton(_ name: String) -> Bool {
        TouchPadAction.buttons[name] != nil || name == "LT" || name == "RT"
    }

    /// Round controls (a square frame) are hit as circles, the others
    /// (shoulders, Start/Select) as their rectangle.
    static func contains(_ r: CGRect, _ p: CGPoint, slop: Double) -> Bool {
        guard r.width > 0, r.height > 0, p.x.isFinite, p.y.isFinite else { return false }
        if abs(r.width - r.height) < 0.5 {
            return hypot(p.x - r.midX, p.y - r.midY) <= r.width / 2 + slop
        }
        return r.insetBy(dx: -slop, dy: -slop).contains(p)
    }

    /// Which frame the finger at `p` holds: the current one while it is still
    /// within `keepSlop`, else the frame it is inside whose centre is nearest,
    /// else none (the finger is between buttons: nothing is pressed).
    static func pick(_ p: CGPoint, frames: [CGRect], current: Int?) -> Int? {
        if let c = current, frames.indices.contains(c), contains(frames[c], p, slop: keepSlop) { return c }
        var best: (Int, Double)?
        for (i, r) in frames.enumerated() where contains(r, p, slop: 0) {
            let d = hypot(p.x - r.midX, p.y - r.midY)
            if best == nil || d < best!.1 { best = (i, d) }
        }
        return best?.0
    }
}

// MARK: - UIKit touch lifetime

/// Who holds which button while fingers slide between them (PadSlideHit).
/// env.MADEIRA_PAD_SLIDE = 0 turns sliding off: a finger then keeps the button
/// it went down on until it lifts, as before.
@MainActor final class PadSlide {
    static let shared = PadSlide()
    static var enabled: Bool { MadeiraConfig.flag("MADEIRA_PAD_SLIDE") }
    private let views = NSHashTable<TouchPadView>.weakObjects()
    /// Finger owner → the button view it presses now.
    private var target: [UUID: TouchPadView] = [:]

    func register(_ v: TouchPadView) { views.add(v) }
    func unregister(_ v: TouchPadView) { views.remove(v) }

    func holders(of v: TouchPadView) -> Int { target.values.filter { $0 === v }.count }

    /// The button under a finger at `p` (window coordinates).
    func view(at p: CGPoint, owner: UUID) -> TouchPadView? {
        let candidates = views.allObjects.filter { $0.window != nil && !$0.isHidden && PadSlideHit.isSlideButton($0.action) }
        let frames = candidates.map { $0.convert($0.bounds, to: nil) }
        let current = target[owner].flatMap { t in candidates.firstIndex { $0 === t } }
        return PadSlideHit.pick(p, frames: frames, current: current).map { candidates[$0] }
    }

    /// Point `owner`'s finger at `v` (nil: between buttons). The hold is keyed by
    /// the finger, so pressing the new button replaces the old one's hold.
    func move(_ owner: UUID, to v: TouchPadView?, haptic: Bool = true) {
        let old = target[owner]
        guard old !== v else { return }
        target[owner] = v
        if let v {
            GamepadInput.shared.touch(owner: owner, control: v.control, value: TouchPadAction.sample(v.action))
            if haptic, TouchControlsModel.shared.hapticsEnabled {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        } else if let old {
            GamepadInput.shared.touch(owner: owner, control: old.control, value: nil)
        }
        old?.refreshDown(); v?.refreshDown()
    }
    func release(_ owner: UUID) { move(owner, to: nil) }
}

/// UIKit supplies explicit cancellation and independent finger identities;
/// SwiftUI's DragGesture.onEnded alone cannot release every interrupted press.
struct TouchPadSurface: UIViewRepresentable {
    let control: UUID
    let action: String
    let changed: (CGSize, Bool) -> Void
    func makeUIView(context: Context) -> TouchPadView { TouchPadView() }
    func updateUIView(_ view: TouchPadView, context: Context) {
        view.configure(control: control, action: action, changed: changed)
    }
    static func dismantleUIView(_ view: TouchPadView, coordinator: ()) { view.releaseAll() }
}

final class TouchPadView: UIView {
    private struct Finger { var owner: UUID; var start: CGPoint; var wheel = SteeringWheel() }
    private var fingers: [ObjectIdentifier: Finger] = [:]
    private(set) var control = UUID()
    private(set) var action = ""
    /// This finger set slides between buttons (PadSlide); fixed at touch-down.
    private var slides: Set<ObjectIdentifier> = []
    private var changed: ((CGSize, Bool) -> Void)?
    private var previousSize = CGSize.zero

    init() {
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted),
            name: UIApplication.willResignActiveNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { NotificationCenter.default.removeObserver(self) }
    func configure(control: UUID, action: String, changed: @escaping (CGSize, Bool) -> Void) {
        if self.control != control || self.action != action { releaseAll() }
        self.control = control; self.action = action; self.changed = changed
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if previousSize != bounds.size { releaseAll(); previousSize = bounds.size }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { releaseAll(); PadSlide.shared.unregister(self) } else { PadSlide.shared.register(self) }
    }
    /// Pressed look while any sliding finger holds this button.
    func refreshDown() { changed?(.zero, PadSlide.shared.holders(of: self) > 0) }
    @objc private func interrupted() { releaseAll(); changed?(.zero, false) }
    func releaseAll() {
        for (key, finger) in fingers {
            if slides.contains(key) { PadSlide.shared.release(finger.owner) }
            GamepadInput.shared.touch(owner: finger.owner, control: control, value: nil)
        }
        fingers.removeAll()
        slides.removeAll()
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            // One hand on the wheel: a second finger would fight the first one's angle.
            if action == SteeringWheel.action && !fingers.isEmpty { continue }
            var finger = Finger(owner: UUID(), start: touch.location(in: self))
            if action == SteeringWheel.action {
                let c = CGPoint(x: bounds.midX, y: bounds.midY)
                finger.wheel.track(dx: Double(finger.start.x - c.x), dy: Double(finger.start.y - c.y),
                                   radius: Double(bounds.width / 2))
            }
            fingers[ObjectIdentifier(touch)] = finger
            if PadSlideHit.isSlideButton(action), PadSlide.enabled {
                slides.insert(ObjectIdentifier(touch))
                PadSlide.shared.move(finger.owner, to: self, haptic: false)
            }
        }
        update(touches)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches) }
    private func update(_ touches: Set<UITouch>) {
        guard UIApplication.shared.applicationState == .active else { interrupted(); return }
        for touch in touches {
            guard var finger = fingers[ObjectIdentifier(touch)] else { continue }
            if slides.contains(ObjectIdentifier(touch)) {
                let slide = PadSlide.shared
                slide.move(finger.owner, to: slide.view(at: touch.location(in: nil), owner: finger.owner))
                continue
            }
            if action == SteeringWheel.action {
                let point = touch.location(in: self), c = CGPoint(x: bounds.midX, y: bounds.midY)
                let before = finger.wheel.turn
                let turn = finger.wheel.track(dx: Double(point.x - c.x), dy: Double(point.y - c.y),
                                              radius: Double(max(1, bounds.width / 2)))
                fingers[ObjectIdentifier(touch)] = finger
                // A light tick when the wheel reaches full lock, so the stop can be felt.
                if abs(turn) >= 1, abs(before) < 1, TouchControlsModel.shared.hapticsEnabled {
                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                }
                GamepadInput.shared.touch(owner: finger.owner, control: control,
                    value: TouchPadAction.sample(action, x: turn))
                changed?(CGSize(width: turn, height: 0), true)
                continue
            }
            let point = touch.location(in: self), radius = max(1, bounds.width * 0.35)
            let (x, y) = TouchPadAction.vector(x: Double((point.x - finger.start.x) / radius),
                                              y: Double((finger.start.y - point.y) / radius))
            GamepadInput.shared.touch(owner: finger.owner, control: control,
                value: TouchPadAction.sample(action, x: x, y: y))
            changed?(CGSize(width: x, height: -y), true)
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches) }
    private func finish(_ touches: Set<UITouch>) {
        for touch in touches {
            guard let finger = fingers.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            if slides.remove(ObjectIdentifier(touch)) != nil {
                PadSlide.shared.release(finger.owner)
                continue
            }
            GamepadInput.shared.touch(owner: finger.owner, control: control, value: nil)
        }
        if fingers.isEmpty && PadSlide.shared.holders(of: self) == 0 { changed?(.zero, false) }
    }
}
