import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A global hotkey combination, stored as a Carbon key code + modifiers so
/// it can go straight into RegisterEventHotKey, plus the key's character
/// for display.
struct Hotkey: Codable, Equatable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let key: String

    /// Not ⇧⌘T: most apps use that to reopen a closed tab or window.
    static let `default` = Hotkey(
        keyCode: UInt32(kVK_ANSI_C),
        carbonModifiers: UInt32(cmdKey | shiftKey),
        key: "C"
    )

    init(keyCode: UInt32, carbonModifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.key = key
    }

    /// Builds a hotkey from a recorded key event. Returns nil when there is
    /// no chording modifier (plain typing, or shift alone) — a global hotkey
    /// must not swallow regular keys.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        guard modifiers & ~UInt32(shiftKey) != 0,
              let character = event.charactersIgnoringModifiers?.first else { return nil }
        self.init(
            keyCode: UInt32(event.keyCode),
            carbonModifiers: modifiers,
            key: Self.namedKeys[Int(event.keyCode)] ?? String(character).uppercased()
        )
    }

    /// Keys whose character is whitespace and would display as nothing.
    private static let namedKeys: [Int: String] = [
        kVK_Tab: "⇥",
        kVK_Space: "Space",
        kVK_Return: "↩"
    ]

    /// The same key with Shift added, for stepping the switcher
    /// backwards. Nil when the hotkey already uses Shift.
    var shifted: Hotkey? {
        guard carbonModifiers & UInt32(shiftKey) == 0 else { return nil }
        return Hotkey(keyCode: keyCode, carbonModifiers: carbonModifiers | UInt32(shiftKey), key: key)
    }

    /// Escape under the same modifiers: what cancels the switcher while
    /// its modifiers are still held.
    var escape: Hotkey {
        Hotkey(keyCode: UInt32(kVK_Escape), carbonModifiers: carbonModifiers & ~UInt32(shiftKey), key: "esc")
    }

    /// True while every modifier of this hotkey but Shift is physically
    /// down, read from the keyboard's current state rather than from
    /// events, which julia would need Accessibility permission to see.
    var areModifiersHeld: Bool {
        let flags = NSEvent.modifierFlags
        if carbonModifiers & UInt32(cmdKey) != 0, !flags.contains(.command) { return false }
        if carbonModifiers & UInt32(optionKey) != 0, !flags.contains(.option) { return false }
        if carbonModifiers & UInt32(controlKey) != 0, !flags.contains(.control) { return false }
        return true
    }

    /// "⌃⌥⇧⌘T"-style string in the standard macOS modifier order.
    var displayString: String {
        var result = ""
        if carbonModifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        return result + key
    }

    /// SwiftUI equivalent for menu items; nil when the key has no simple
    /// character form (function keys and the like).
    var keyboardShortcut: KeyboardShortcut? {
        guard let character = key.lowercased().first else { return nil }
        guard Self.namedKeys[Int(keyCode)] == nil else { return nil }
        var modifiers: SwiftUI.EventModifiers = []
        if carbonModifiers & UInt32(cmdKey) != 0 { modifiers.insert(.command) }
        if carbonModifiers & UInt32(shiftKey) != 0 { modifiers.insert(.shift) }
        if carbonModifiers & UInt32(optionKey) != 0 { modifiers.insert(.option) }
        if carbonModifiers & UInt32(controlKey) != 0 { modifiers.insert(.control) }
        return KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers)
    }

    // MARK: - Persistence

    static let paletteDefaultsKey = "globalHotkey"
    static let jumpToAgentDefaultsKey = "jumpToAgentHotkey"
    static let switcherDefaultsKey = "switcherHotkey"

    static let switcherDefault = Hotkey(
        keyCode: UInt32(kVK_Tab),
        carbonModifiers: UInt32(optionKey),
        key: "⇥"
    )

    static let jumpToAgentDefault = Hotkey(
        keyCode: UInt32(kVK_ANSI_J),
        carbonModifiers: UInt32(cmdKey | optionKey),
        key: "J"
    )

    static func saved(_ key: String, defaultingTo fallback: Hotkey) -> Hotkey {
        guard let data = UserDefaults.standard.data(forKey: key),
              let hotkey = try? JSONDecoder().decode(Hotkey.self, from: data) else {
            return fallback
        }
        return hotkey
    }

    static var savedPalette: Hotkey { saved(paletteDefaultsKey, defaultingTo: .default) }
    static var savedJumpToAgent: Hotkey { saved(jumpToAgentDefaultsKey, defaultingTo: .jumpToAgentDefault) }
    static var savedSwitcher: Hotkey { saved(switcherDefaultsKey, defaultingTo: .switcherDefault) }

    func save(_ key: String) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
