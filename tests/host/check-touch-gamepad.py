#!/usr/bin/env python3
"""Exercise the production touch ownership/arbitration logic without an iOS SDK."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
source = (root / 'app/Madeira/TouchGamepad.swift').read_text()
pure = source.split('// MARK: - Pure touch state', 1)[1].split('// MARK: - UIKit touch lifetime', 1)[0]
pure = pure[pure.index('struct GamepadSample'):]
tests = r'''
let a = UUID(), b = UUID(), owner1 = UUID(), owner2 = UUID()
var state = TouchGamepadState()
assert(!state.connected)
state.configure([a, b])
assert(state.connected && state.sample == GamepadSample())
state.update(owner: owner1, control: a, value: TouchPadAction.sample("A"))
state.update(owner: owner2, control: b, value: TouchPadAction.sample("A"))
state.update(owner: owner1, control: a, value: nil)
assert(state.sample.buttons == 0x1000) // one release cannot cancel another finger
state.update(owner: owner2, control: b, value: nil)
assert(state.sample.buttons == 0)
state.update(owner: owner1, control: UUID(), value: TouchPadAction.sample("B"))
assert(state.sample.buttons == 0) // stale/removed control cannot create a hold
state.update(owner: owner1, control: a, value: TouchPadAction.sample("LT"))
state.update(owner: owner2, control: b, value: TouchPadAction.sample("RT"))
assert(state.sample.lt == 255 && state.sample.rt == 255)
state.clear() // background/cancel: neutral but virtual pad stays connected
assert(state.connected && state.sample == GamepadSample())
state.update(owner: owner1, control: a, value: TouchPadAction.sample("X"))
state.configure([]) // hidden/editing/portrait/disappeared
assert(!state.connected && state.sample == GamepadSample())
state.update(owner: owner1, control: a, value: TouchPadAction.sample("X"))
assert(state.sample == GamepadSample())
state.configure([a])
state.update(owner: owner1, control: a, value: TouchPadAction.sample("B"))
state.configure([a]) // remap preserving the same ID must release old action
assert(state.sample == GamepadSample())
let left = TouchPadAction.sample("LS", x: -1, y: 0)
let up = TouchPadAction.sample("RS", x: 0, y: 1)
assert(left.lx == -32768 && left.ly == 0)
assert(up.ry == 32767 && up.rx == 0)
let diagonal = TouchPadAction.sample("LS", x: 1, y: 1)
assert(diagonal.lx == 23170 && diagonal.ly == 23170)
assert(TouchPadAction.sample("LS", x: .nan, y: 1) == GamepadSample())
assert(GamepadSample.axis(-2) == -32768 && GamepadSample.axis(2) == 32767)
var physical = GamepadSample(buttons: 0x1000, lt: 37, lx: 1000, ly: 2000)
assert(GamepadSample.merge(physical: physical, touch: GamepadSample()) == physical)
var touch = TouchPadAction.sample("B")
touch.lt = 255; touch.rx = 10000
var combined = GamepadSample.merge(physical: physical, touch: touch)
assert(combined.buttons == 0x3000 && combined.lt == 255 && combined.rx == 10000)
assert(combined.lx == 1000 && combined.ly == 2000)
physical.lx = 20000
combined = GamepadSample.merge(physical: physical, touch: left)
assert(combined.lx == 20000) // deflected physical stick wins arbitration
physical.lx = 0; physical.ly = 0
assert(GamepadSample.merge(physical: physical, touch: left).lx == -32768)
assert(GamepadSample.merge(physical: physical, touch: GamepadSample()).buttons == 0x1000)
for (name, mask) in TouchPadAction.buttons {
    assert(TouchPadAction.supported(name) && TouchPadAction.sample(name).buttons == mask)
}
assert(!TouchPadAction.supported("unknown"))
// Multiple touches on analogue controls aggregate deterministically.
state.configure([a, b])
state.update(owner: owner1, control: a, value: left)
state.update(owner: owner2, control: b, value: TouchPadAction.sample("LS", x: 0.5))
assert(state.sample.lx == -32768)
state.update(owner: owner1, control: a, value: nil)
assert(state.sample.lx == 16384)
// ml1990: a session reservation keeps player 1 connected at rest.
var session = TouchGamepadState()
session.reserved = true
assert(session.connected && session.sample == GamepadSample())
session.configure([a])
session.update(owner: owner1, control: a, value: TouchPadAction.sample("A"))
assert(session.sample.buttons == 0x1000)
session.configure([]) // hidden/editing/portrait: holds released, slot kept
assert(session.connected && session.sample == GamepadSample())
session.update(owner: owner1, control: a, value: TouchPadAction.sample("A"))
assert(session.sample == GamepadSample())
session.clear()
assert(session.connected)
// Opening the session menu to show the keyboard must not hot-unplug the pad.
var keyboardMenu = TouchGamepadState()
keyboardMenu.configure([a], acceptingInput: false) // game still launching
assert(!keyboardMenu.connected) // do not change the opt-in early-slot policy
keyboardMenu.configure([a])
keyboardMenu.update(owner: owner1, control: a, value: TouchPadAction.sample("A"))
assert(keyboardMenu.connected && keyboardMenu.sample.buttons == 0x1000)
for _ in 0..<3 {
    keyboardMenu.configure([a], acceptingInput: false) // menu / control editor
    assert(keyboardMenu.connected && keyboardMenu.sample == GamepadSample())
    keyboardMenu.update(owner: owner2, control: a, value: TouchPadAction.sample("B"))
    assert(keyboardMenu.sample == GamepadSample()) // delayed touches stay blocked
    keyboardMenu.clear() // lifecycle interruption retains the suspended identity
    assert(keyboardMenu.connected)
    keyboardMenu.configure([a]) // menu closed, keyboard shown then dismissed
    assert(keyboardMenu.connected && keyboardMenu.sample == GamepadSample())
    keyboardMenu.update(owner: owner1, control: a, value: TouchPadAction.sample("LS", x: 1))
    assert(keyboardMenu.sample.lx == 32767) // fresh input reaches the same pad
}
keyboardMenu.configure([], acceptingInput: false) // user actually hides/removes controls
assert(!keyboardMenu.connected && keyboardMenu.sample == GamepadSample())
keyboardMenu.configure([a], acceptingInput: false)
assert(!keyboardMenu.connected) // hidden source cannot resurrect during a menu
// Steering wheel: the finger's turn around the centre steers the left stick's X axis.
assert(TouchPadAction.supported("Wheel"))
let wheelRight = TouchPadAction.sample("Wheel", x: 1)
assert(wheelRight.lx == 32767 && wheelRight.ly == 0 && wheelRight.rx == 0 && wheelRight.buttons == 0)
assert(TouchPadAction.sample("Wheel", x: -0.5).lx == -16384)
func polar(_ degrees: Double, _ r: Double = 100) -> (Double, Double) {
    (r * cos(degrees * .pi / 180), r * sin(degrees * .pi / 180))   // screen coords: +angle is clockwise
}
var wheel = SteeringWheel()
var (px, py) = polar(-90)        // grab the top of the rim
assert(wheel.track(dx: px, dy: py, radius: 100) == 0)   // grabbing does not steer
(px, py) = polar(-45)            // turn 45 degrees clockwise
assert(abs(wheel.track(dx: px, dy: py, radius: 100) - 0.5) < 1e-9)
(px, py) = polar(30)             // past full lock: clamped
assert(wheel.track(dx: px, dy: py, radius: 100) == 1)
(px, py) = polar(-90)            // back to the top: 120 degrees anticlockwise from the clamp
assert(abs(wheel.track(dx: px, dy: py, radius: 100) - (-30.0 / 90.0)) < 1e-9)
// Crossing the +-180 degree seam does not jump.
var seam = SteeringWheel()
(px, py) = polar(170); seam.track(dx: px, dy: py, radius: 100)
(px, py) = polar(-170)
assert(abs(seam.track(dx: px, dy: py, radius: 100) - (20.0 / 90.0)) < 1e-9)
// Through the hub: not tracked, and leaving it re-anchors without a jump.
var hub = SteeringWheel()
(px, py) = polar(0); hub.track(dx: px, dy: py, radius: 100)
assert(hub.track(dx: 1, dy: 1, radius: 100) == 0)
(px, py) = polar(180)
assert(hub.track(dx: px, dy: py, radius: 100) == 0)
assert(hub.track(dx: .nan, dy: 0, radius: 100) == 0)
// Slide between buttons: leaving a button releases it, the one slid onto is pressed.
assert(PadSlideHit.isSlideButton("A") && PadSlideHit.isSlideButton("RT") && PadSlideHit.isSlideButton("D↑"))
assert(!PadSlideHit.isSlideButton("LS") && !PadSlideHit.isSlideButton("RS") && !PadSlideHit.isSlideButton("Wheel"))
let buttonA = CGRect(x: 0, y: 0, width: 50, height: 50)      // round
let buttonB = CGRect(x: 60, y: 0, width: 50, height: 50)     // round, 10 pt gap
let bumper = CGRect(x: 0, y: 100, width: 90, height: 40)     // wide: hit as a rectangle
let frames = [buttonA, buttonB, bumper]
assert(PadSlideHit.pick(CGPoint(x: 25, y: 25), frames: frames, current: nil) == 0)
assert(PadSlideHit.pick(CGPoint(x: 2, y: 2), frames: frames, current: nil) == nil)    // round: the corner is outside
assert(PadSlideHit.pick(CGPoint(x: 2, y: 102), frames: frames, current: nil) == 2)  // wide: the corner is inside
assert(PadSlideHit.pick(CGPoint(x: 55, y: 25), frames: frames, current: 0) == 0)    // rim slop keeps A held
assert(PadSlideHit.pick(CGPoint(x: 55, y: 25), frames: frames, current: nil) == nil) // but does not grab it
assert(PadSlideHit.pick(CGPoint(x: 70, y: 25), frames: frames, current: 0) == 1)    // slid onto B
assert(PadSlideHit.pick(CGPoint(x: 85, y: 70), frames: frames, current: 1) == nil)  // between buttons: nothing
assert(PadSlideHit.pick(CGPoint(x: CGFloat.nan, y: 0), frames: frames, current: nil) == nil)
// The hold is keyed by the finger, so the new button replaces the old one's.
var slide = TouchGamepadState()
let ca = UUID(), cb = UUID(), finger = UUID()
slide.configure([ca, cb])
slide.update(owner: finger, control: ca, value: TouchPadAction.sample("A"))
slide.update(owner: finger, control: cb, value: TouchPadAction.sample("B"))
assert(slide.sample.buttons == 0x2000)
slide.update(owner: finger, control: cb, value: nil)
assert(slide.sample.buttons == 0)
print("PASS: touch mappings, independent holds, lifecycle clearing, analogue ranges, physical merge and session slot")
'''
with tempfile.TemporaryDirectory(prefix='madeira-touch-pad-') as tmp:
    src, exe = Path(tmp) / 'main.swift', Path(tmp) / 'check'
    src.write_text('import Foundation\n#if canImport(CoreGraphics)\nimport CoreGraphics\n#endif\n' + pure + tests)
    subprocess.run([os.environ.get('SWIFTC', 'swiftc'), str(src), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
