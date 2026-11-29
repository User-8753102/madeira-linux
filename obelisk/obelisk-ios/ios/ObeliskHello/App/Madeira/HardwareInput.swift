// SPDX-License-Identifier: GPL-3.0-or-later
// Adapté de Madeira, app/Madeira/HardwareInput.swift, révision 8b52c181.
// GCKeyboard fournit les transitions HID. wsd attend des codes Mac kVK_*.
import GameController
import UIKit

enum HardwareKeyMap {
    private static let letters: [UInt32] = [
        0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E,
        0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06,
    ]
    private static let digits: [UInt32] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1D]
    private static let functionKeys: [UInt32] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F]
    private static let modifiers: [UInt32] = [0x3B, 0x38, 0x3A, 0x37, 0x3E, 0x3C, 0x3D, 0x36]

    static func key(forHIDUsage usage: Int) -> UInt32? {
        switch usage {
        case 0x04...0x1D: return letters[usage - 0x04]
        case 0x1E...0x27: return digits[usage - 0x1E]
        case 0x28: return 0x24 // Return
        case 0x29: return 0x35 // Escape
        case 0x2A: return 0x33 // Backspace
        case 0x2B: return 0x30 // Tab
        case 0x2C: return 0x31 // Space
        case 0x2D: return 0x1B // -
        case 0x2E: return 0x18 // =
        case 0x2F: return 0x21 // [
        case 0x30: return 0x1E // ]
        case 0x31, 0x32: return 0x2A // Backslash
        case 0x33: return 0x29 // ;
        case 0x34: return 0x27 // '
        case 0x35: return 0x32 // Grave
        case 0x36: return 0x2B // ,
        case 0x37: return 0x2F // .
        case 0x38: return 0x2C // /
        case 0x39: return 0x39 // Caps Lock
        case 0x3A...0x45: return functionKeys[usage - 0x3A]
        case 0x46: return 0x69 // Print Screen / F13
        case 0x47: return 0x6B // Scroll Lock / F14
        case 0x48: return 0x71 // Pause / F15
        case 0x49: return 0x72 // Insert / Help
        case 0x4A: return 0x73 // Home
        case 0x4B: return 0x74 // Page Up
        case 0x4C: return 0x75 // Forward Delete
        case 0x4D: return 0x77 // End
        case 0x4E: return 0x79 // Page Down
        case 0x4F: return 0x7C // Right
        case 0x50: return 0x7B // Left
        case 0x51: return 0x7D // Down
        case 0x52: return 0x7E // Up
        case 0x53: return 0x47 // Keypad Clear
        case 0x54: return 0x4B // Keypad divide
        case 0x55: return 0x43 // Keypad multiply
        case 0x56: return 0x4E // Keypad subtract
        case 0x57: return 0x45 // Keypad add
        case 0x58: return 0x4C // Keypad Enter
        case 0x59...0x5F: return UInt32(0x53 + usage - 0x59)
        case 0x60...0x61: return UInt32(0x5B + usage - 0x60)
        case 0x62: return 0x52 // Keypad 0
        case 0x63: return 0x41 // Keypad decimal
        case 0x64: return 0x0A // ISO Section
        case 0x67: return 0x51 // Keypad equals
        case 0x68: return 0x69 // F13
        case 0x69: return 0x6B // F14
        case 0x6A: return 0x71 // F15
        case 0x6B: return 0x6A // F16
        case 0x6C: return 0x40 // F17
        case 0x6D: return 0x4F // F18
        case 0x6E: return 0x50 // F19
        case 0x6F: return 0x5A // F20
        case 0xE0...0xE7: return modifiers[usage - 0xE0]
        default: return nil
        }
    }

    // Adaptation de PasteText.key(for:) de Madeira pour le clavier logiciel.
    static func key(for ch: Character) -> (code: UInt32, shift: Bool)? {
        if ch == "\r\n" { return (0x24, false) }
        guard let a = ch.asciiValue else { return nil }
        switch a {
        case 10, 13: return (0x24, false)
        case 9: return (0x30, false)
        case 32: return (0x31, false)
        case 65...90: return (letters[Int(a - 65)], true)
        case 97...122: return (letters[Int(a - 97)], false)
        case 48...57: return (digits[Int((a - 48 + 9) % 10)], false)
        default: break
        }
        let plain = "-=[]\\;',./`"
        let shifted = "_+{}|:\"<>?~"
        let keys: [UInt32] = [0x1B, 0x18, 0x21, 0x1E, 0x2A, 0x29, 0x27, 0x2B, 0x2F, 0x2C, 0x32]
        if let i = Array(plain).firstIndex(of: ch) { return (keys[i], false) }
        if let i = Array(shifted).firstIndex(of: ch) { return (keys[i], true) }
        if let i = Array("!@#$%^&*()").firstIndex(of: ch) { return (digits[i], true) }
        return nil
    }
}

// Transitions physiques uniquement quand le bureau est au premier plan.
final class HardwareInput {
    private weak var keyboard: GCKeyboard?
    private var held: Set<Int> = []

    func bind() {
        let current = GCKeyboard.coalesced
        guard keyboard !== current else { return }
        unbind()
        guard let current else { return }
        keyboard = current
        current.handlerQueue = .main
        current.keyboardInput?.keyChangedHandler = { [weak self, weak current] _, _, key, pressed in
            guard let self, let current, self.keyboard === current else { return }
            self.key(key.rawValue, pressed: pressed)
        }
    }

    func unbind() {
        keyboard?.keyboardInput?.keyChangedHandler = nil
        keyboard = nil
        held.removeAll()
        wsd_ios_release_keys()
    }

    private func key(_ usage: Int, pressed: Bool) {
        guard let code = HardwareKeyMap.key(forHIDUsage: usage) else { return }
        if pressed {
            guard held.insert(usage).inserted else { return }
        } else {
            guard held.remove(usage) != nil else { return }
        }
        // Même disposition que NSEventModifierFlags >> 16 dans wsd v1.
        var modifiers: UInt32 = 0
        if held.contains(0xE1) || held.contains(0xE5) { modifiers |= 2 }
        if held.contains(0xE0) || held.contains(0xE4) { modifiers |= 4 }
        if held.contains(0xE2) || held.contains(0xE6) { modifiers |= 8 }
        if held.contains(0xE3) || held.contains(0xE7) { modifiers |= 16 }
        wsd_ios_key(code, pressed ? 1 : 0, modifiers)
    }
}
