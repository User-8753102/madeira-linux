#!/usr/bin/env python3
"""Exercise Ball Hop's rules (tools/ball-hop/BallHop.swift, BallHopWorld) without an iOS SDK."""
from pathlib import Path
import os
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
source = (root / 'tools/ball-hop/BallHop.swift').read_text()
pure = source.split('// MARK: - Rules (pure)', 1)[1].split('// MARK: - View (UIKit)', 1)[0]
assert 'UIKit' not in pure and 'SwiftUI' not in pure, 'the rules stay Foundation-only'

# The car drawings: 8 rows of 20, only known letters.
shapes = source.split('static let carShapes', 1)[1].split('static let font', 1)[0]
rows = re.findall(r'"([.A-Z]+)"', shapes)
assert len(rows) == 16, rows
assert all(len(r) == 20 for r in rows), [len(r) for r in rows]
assert set(''.join(rows)) <= set('.BDWKHLRS')

# No names or marks of other games or companies in the code that ships.
for word in ['octane', 'fennec', 'psyonix', 'epic games', 'rocket', 'dino', 'chrome', 'google']:
    assert word not in source.lower(), word

tests = r'''
typealias W = BallHopWorld
let dt = 1.0 / 30

// Ready, then a press starts a run with a hop; the ball comes back down.
var w = W(seed: 1)
assert(w.phase == .ready)
w.press(); w.release()
assert(w.phase == .running && w.vy > 0)
for _ in 0..<60 { w.step(dt) }
assert(w.grounded, "lands")

// A ground car met on the ground: crash.
w = W(seed: 2); w.press(); w.release(); for _ in 0..<40 { w.step(dt) }
w.place(.init(x: W.ballX + 8, bottom: 0, shape: 0, paint: 0))
var crashed = false
for _ in 0..<30 where !crashed { crashed = w.step(dt) }
assert(crashed && w.phase == .over, "ground car on the ground")

// The same car, hopped over with a held press: no crash.
w = W(seed: 3); w.press(); w.release(); for _ in 0..<40 { w.step(dt) }
w.place(.init(x: W.ballX + 12, bottom: 0, shape: 1, paint: 1))
w.press()
crashed = false
for i in 0..<45 where !crashed { if i == 12 { w.release() }; crashed = w.step(dt) }
assert(!crashed, "a held hop clears a ground car")

// A high flyer: rolling under it is safe; hopping into it is not.
w = W(seed: 4); w.press(); w.release(); for _ in 0..<40 { w.step(dt) }
w.place(.init(x: W.ballX + 8, bottom: W.highFlight, shape: 0, paint: 2))
crashed = false
for _ in 0..<30 where !crashed { crashed = w.step(dt) }
assert(!crashed, "roll under a high flyer")
w = W(seed: 5); w.press(); w.release(); for _ in 0..<40 { w.step(dt) }
w.place(.init(x: W.ballX + 6, bottom: W.highFlight, shape: 0, paint: 2))
w.press()
crashed = false
for _ in 0..<20 where !crashed { crashed = w.step(dt) }
assert(crashed, "hop into a high flyer")

// A low flyer cannot be rolled under.
w = W(seed: 6); w.press(); w.release(); for _ in 0..<40 { w.step(dt) }
w.place(.init(x: W.ballX + 8, bottom: W.lowFlight, shape: 1, paint: 3))
crashed = false
for _ in 0..<30 where !crashed { crashed = w.step(dt) }
assert(crashed, "low flyer on the ground")

// Fair spacing: a simple pilot (hop early for ground cars and low flyers, never for high ones)
// survives to the top speed on several seeds.
for seed in [7, 11, 23, 42, 99] as [UInt64] {
    w = W(seed: seed); w.press(); w.release()
    var t = 0.0, holding = 0
    while w.phase == .running && w.score < 1500 && t < 600 {
        let threat = w.cars.contains { car in
            car.bottom < W.highFlight && car.x - W.ballX > 0 && car.x - W.ballX < w.speed * 0.2 + 6
        }
        if threat && w.grounded && holding == 0 { w.press(); holding = 9 }
        if holding > 0 { holding -= 1; if holding == 0 { w.release() } }
        w.step(dt); t += dt
    }
    assert(w.score >= 1500, "seed \(seed): pilot fell at \(w.score)")
    assert(w.speed == W.topSpeed)
}
print("PASS: Ball Hop rules (hop, landing, ground cars, low and high flyers, fair spacing)")
'''
with tempfile.TemporaryDirectory(prefix='madeira-ball-hop-') as tmp:
    src, exe = Path(tmp) / 'main.swift', Path(tmp) / 'check'
    src.write_text('import Foundation\n' + pure + tests)
    subprocess.run([os.environ.get('SWIFTC', 'swiftc'), str(src), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
