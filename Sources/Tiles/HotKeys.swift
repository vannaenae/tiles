import Carbon
import Foundation
import TilesCore

/// System-wide keyboard shortcuts via Carbon's RegisterEventHotKey. Works
/// without any extra permission and swallows the key press so apps never see it.
final class HotKeyCenter {
    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1
    private var handlerRef: EventHandlerRef?
    private static let signature: OSType = 0x5449_4C53 // "TILS"

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr else { return status }
            let center = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
            center.fire(hotKeyID.id)
            return noErr
        }, 1, &spec, refcon, &handlerRef)
    }

    deinit {
        unregisterAll()
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    /// Returns false if the key is unknown or the shortcut is already taken.
    @discardableResult
    func register(_ shortcut: Shortcut, action: @escaping () -> Void) -> Bool {
        guard let keyCode = KeyCodes.code(for: shortcut.key) else { return false }
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(keyCode), Self.carbonModifiers(shortcut.modifiers),
            EventHotKeyID(signature: HotKeyCenter.signature, id: id),
            GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else { return false }
        refs.append(ref)
        actions[id] = action
        return true
    }

    func unregisterAll() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        actions.removeAll()
    }

    fileprivate func fire(_ id: UInt32) {
        actions[id]?()
    }

    private static func carbonModifiers(_ modifiers: Shortcut.Modifiers) -> UInt32 {
        var mods = 0
        if modifiers.contains(.command) { mods |= cmdKey }
        if modifiers.contains(.option) { mods |= optionKey }
        if modifiers.contains(.control) { mods |= controlKey }
        if modifiers.contains(.shift) { mods |= shiftKey }
        return UInt32(mods)
    }

    /// The ones macOS uses for itself (Mission Control, screenshots, keyboard language…). It gets the
    /// keys first, so Tiles never hears about them.
    static func usedByMacOS(_ shortcuts: [Shortcut]) -> [Shortcut] {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        let taken = Set(keys.compactMap { key -> [Int]? in
            guard key[kHISymbolicHotKeyEnabled] as? Bool == true,
                  let code = key[kHISymbolicHotKeyCode] as? Int, let mods = key[kHISymbolicHotKeyModifiers] as? Int else { return nil }
            return [code, mods]
        })
        return shortcuts.filter { shortcut in
            guard let code = KeyCodes.code(for: shortcut.key),
                  taken.contains([code, Int(carbonModifiers(shortcut.modifiers))]) else { return false }
            // ⌃⌥Space switches keyboard language, which only does something with two of them.
            return shortcut.key != "space" || KeyCodes.languages > 1
        }
    }
}

/// Maps key names from the config file to macOS virtual key codes. Letters are wherever the keyboard
/// in use has them, so ⌃⌥Z is the key marked Z on a German keyboard too. So is punctuation on a keyboard
/// that has all of it (Dvorak, Colemak). Everything else is a position.
enum KeyCodes {
    static func code(for key: String) -> Int? {
        if isLetter(key) || (punctuation.contains(key) && punctuation.isSubset(of: typed.values)),
           let hit = typed.first(where: { $0.value == key }) { return hit.key }
        return table[key]
    }

    /// Reverse lookup for the shortcut recorder. "+" and "enter" are aliases, so skip them.
    /// Nil for a key that has no name here, such as "," on a French keyboard.
    static func name(for code: Int) -> String? {
        if let letter = typed[code], isLetter(letter) { return letter }
        return table.keys.first { $0 != "+" && $0 != "enter" && self.code(for: $0) == code }
    }

    /// What's printed on the key, for showing a shortcut: "/" is the "-" key in Germany.
    static func label(for key: String) -> String {
        guard key.count == 1, key.rangeOfCharacter(from: .alphanumerics) == nil,
              let code = code(for: key), let typed = typed[code] else { return key.uppercased() }
        return typed.uppercased().count == typed.count ? typed.uppercased() : typed
    }

    /// How many keyboard languages you can switch between.
    static var languages: Int {
        let filter: [String: Any] = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
                                     kTISPropertyInputSourceIsSelectCapable as String: true]
        guard let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() else { return 1 }
        return CFArrayGetCount(list)
    }

    /// Key code → what it types without modifiers, on the keyboard in use.
    private static var typed: [Int: String] = readKeyboard()

    /// Call when the keyboard language changes. True if any key moved.
    static func followKeyboard() -> Bool {
        let now = readKeyboard()
        defer { typed = now }
        return now != typed
    }

    private static let punctuation: Set<String> = ["-", "=", "[", "]", ";", "'", ",", ".", "/", "\\", "`"]

    private static func isLetter(_ key: String) -> Bool { key.count == 1 && ("a"..."z").contains(key) }

    private static func readKeyboard() -> [Int: String] {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var result: [Int: String] = [:]
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for code in 0...50 {
                var dead: UInt32 = 0, length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
                if status == noErr, length > 0 { result[code] = String(utf16CodeUnits: chars, count: length).lowercased() }
            }
        }
        return result
    }

    private static let table: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E,
        "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J,
        "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
        "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y,
        "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "return": kVK_Return, "enter": kVK_ANSI_KeypadEnter, "space": kVK_Space, "tab": kVK_Tab,
        "delete": kVK_Delete, "escape": kVK_Escape,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "+": kVK_ANSI_Equal,
        "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, ";": kVK_ANSI_Semicolon,
        "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
        "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5,
        "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10,
        "f11": kVK_F11, "f12": kVK_F12, "f13": kVK_F13, "f14": kVK_F14, "f15": kVK_F15,
        "f16": kVK_F16, "f17": kVK_F17, "f18": kVK_F18, "f19": kVK_F19, "f20": kVK_F20,
    ]
}
