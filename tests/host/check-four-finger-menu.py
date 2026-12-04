#!/usr/bin/env python3
"""Exercise the four-finger menu's gesture rule (Library.swift, FourFingerMenu) without an iOS SDK."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
library = (root / 'app/Madeira/Library.swift').read_text()
pure = library.split('// MARK: - Four-finger menu (pure)', 1)[1].split('// MARK: - Four-finger menu (UIKit)', 1)[0]
assert 'UIKit' not in pure and 'SwiftUI' not in pure, 'the rule stays Foundation-only'
assert '!fourFingerMenu { LibraryFloatingItem(isMenu: true' in library, 'the option hides the floating menu button'
assert '@AppStorage(FourFingerMenu.key) private var fourFingerMenu = false' in library, 'off by default'
tests = r'''
func row(_ xs: [Double], y: Double = 200, rise: Double = 0, t: [Double] = [0, 0.05, 0.1, 0.12, 0.15]) -> [(point: CGPoint, down: Double)] {
    xs.enumerated().map { (i, x) in (point: CGPoint(x: x, y: y + (i == 1 ? rise : 0)), down: t[i]) }
}
assert(FourFingerMenu.matches(row([300, 360, 420, 480])))             // four fingers side by side
assert(FourFingerMenu.matches(row([480, 300, 420, 360])))             // in any order
assert(FourFingerMenu.matches(row([300, 360, 420, 480], rise: 60)))  // a hand's natural curve
assert(!FourFingerMenu.matches(row([300, 360, 420])))                 // three fingers
assert(!FourFingerMenu.matches(row([300, 360, 420, 480, 540])))       // five
assert(!FourFingerMenu.matches(row([100, 160, 700, 760])))            // two thumbs each with a friend
assert(!FourFingerMenu.matches(row([300, 360, 420, 480], rise: 200))) // not in a row
assert(!FourFingerMenu.matches(row([300, 305, 420, 480])))            // two reports of one finger
assert(!FourFingerMenu.matches(row([300, 360, 420, 480], t: [0, 0.1, 0.2, 1.5]))) // not together
assert(!FourFingerMenu.matches(row([.nan, 360, 420, 480])))
print("PASS: four-finger menu rule (count, row, spacing, timing)")
'''
with tempfile.TemporaryDirectory(prefix='madeira-four-finger-') as tmp:
    src, exe = Path(tmp) / 'main.swift', Path(tmp) / 'check'
    src.write_text('import Foundation\n#if canImport(CoreGraphics)\nimport CoreGraphics\n#endif\n' + pure + tests)
    subprocess.run([os.environ.get('SWIFTC', 'swiftc'), str(src), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
