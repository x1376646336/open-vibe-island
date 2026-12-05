import AppKit
import Carbon.HIToolbox
import Foundation

// MARK: - Modifier mask & global shortcut binding

struct ShortcutModifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt

    static let control = ShortcutModifiers(rawValue: 1 << 0)
    static let option  = ShortcutModifiers(rawValue: 1 << 1)
    static let shift   = ShortcutModifiers(rawValue: 1 << 2)
    static let command = ShortcutModifiers(rawValue: 1 << 3)

    init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    init(cocoaFlags: NSEvent.ModifierFlags) {
        var mask: ShortcutModifiers = []
        if cocoaFlags.contains(.control) { mask.insert(.control) }
        if cocoaFlags.contains(.option) { mask.insert(.option) }
        if cocoaFlags.contains(.shift) { mask.insert(.shift) }
        if cocoaFlags.contains(.command) { mask.insert(.command) }
        self = mask
    }

    var carbonFlags: UInt32 {
        var flags: UInt32 = 0
        if contains(.control) { flags |= UInt32(controlKey) }
        if contains(.option) { flags |= UInt32(optionKey) }
        if contains(.shift) { flags |= UInt32(shiftKey) }
        if contains(.command) { flags |= UInt32(cmdKey) }
        return flags
    }

    var displaySymbols: [String] {
        var symbols: [String] = []
        if contains(.control) { symbols.append("⌃") }
        if contains(.option) { symbols.append("⌥") }
        if contains(.shift) { symbols.append("⇧") }
        if contains(.command) { symbols.append("⌘") }
        return symbols
    }

    /// Global hotkeys must include at least one non-shift modifier so plain typing is never hijacked.
    var hasPrimaryModifier: Bool {
        contains(.control) || contains(.option) || contains(.command)
    }
}

struct GlobalShortcutBinding: Equatable, Hashable, Codable, Sendable {
    var keyCode: UInt32
    var modifiers: ShortcutModifiers

    static let defaultToggle = GlobalShortcutBinding(
        keyCode: UInt32(kVK_Space),
        modifiers: [.control, .option]
    )

    static let presets: [GlobalShortcutBinding] = [
        .defaultToggle,
        GlobalShortcutBinding(keyCode: UInt32(kVK_Space), modifiers: [.control, .shift]),
        GlobalShortcutBinding(keyCode: UInt32(kVK_ANSI_I), modifiers: [.command, .option]),
        GlobalShortcutBinding(keyCode: UInt32(kVK_ANSI_O), modifiers: [.command, .control]),
    ]

    var displayTokens: [String] {
        modifiers.displaySymbols + [Self.keyDisplayName(for: keyCode)]
    }

    var displayString: String {
        displayTokens.joined()
    }

    static func from(
        keyCode: UInt16,
        cocoaModifiers: NSEvent.ModifierFlags
    ) -> GlobalShortcutBinding? {
        let code = UInt32(keyCode)
        guard !isModifierOnlyKeyCode(code), code != UInt32(kVK_Escape) else {
            return nil
        }

        let modifiers = ShortcutModifiers(cocoaFlags: cocoaModifiers)
        guard modifiers.hasPrimaryModifier else {
            return nil
        }

        return GlobalShortcutBinding(keyCode: code, modifiers: modifiers)
    }

    private static func isModifierOnlyKeyCode(_ keyCode: UInt32) -> Bool {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift,
             kVK_Option, kVK_RightOption, kVK_Control, kVK_RightControl,
             kVK_CapsLock, kVK_Function:
            true
        default:
            false
        }
    }

    static func keyDisplayName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space:            return "Space"
        case kVK_Return:           return "⏎"
        case kVK_ANSI_KeypadEnter: return "⌤"
        case kVK_Tab:              return "⇥"
        case kVK_Delete:           return "⌫"
        case kVK_ForwardDelete:    return "⌦"
        case kVK_Escape:           return "⎋"
        case kVK_UpArrow:          return "↑"
        case kVK_DownArrow:        return "↓"
        case kVK_LeftArrow:        return "←"
        case kVK_RightArrow:       return "→"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus:        return "-"
        case kVK_ANSI_Equal:        return "="
        case kVK_ANSI_LeftBracket:  return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash:    return "\\"
        case kVK_ANSI_Semicolon:    return ";"
        case kVK_ANSI_Quote:        return "'"
        case kVK_ANSI_Comma:        return ","
        case kVK_ANSI_Period:       return "."
        case kVK_ANSI_Slash:        return "/"
        case kVK_ANSI_Grave:        return "`"
        case kVK_F1:  return "F1"
        case kVK_F2:  return "F2"
        case kVK_F3:  return "F3"
        case kVK_F4:  return "F4"
        case kVK_F5:  return "F5"
        case kVK_F6:  return "F6"
        case kVK_F7:  return "F7"
        case kVK_F8:  return "F8"
        case kVK_F9:  return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default:      return "#\(keyCode)"
        }
    }
}

// MARK: - Carbon global hotkey registrar

@MainActor
protocol GlobalHotKeyRegistrar: AnyObject {
    @discardableResult
    func register(binding: GlobalShortcutBinding, handler: @escaping @MainActor @Sendable () -> Void) -> Bool
    func unregister()
}

private final class HotKeyTrampoline: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@MainActor @Sendable () -> Void)?

    func setHandler(_ handler: (@MainActor @Sendable () -> Void)?) {
        lock.withLock { self.handler = handler }
    }

    func fire() {
        let current = lock.withLock { handler }
        guard let current else { return }
        Task { @MainActor in
            current()
        }
    }
}

@MainActor
final class CarbonGlobalHotKeyManager: GlobalHotKeyRegistrar {
    // 'OISL' FourCharCode
    private static let hotKeySignature: OSType = (0x4F << 24) | (0x49 << 16) | (0x53 << 8) | 0x4C
    private static let toggleHotKeyID: UInt32 = 1

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private let trampoline = HotKeyTrampoline()

    @discardableResult
    func register(
        binding: GlobalShortcutBinding,
        handler: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        unregisterHotKeyOnly()
        trampoline.setHandler(handler)

        guard installEventHandlerIfNeeded() else {
            return false
        }

        let hotKeyID = EventHotKeyID(
            signature: Self.hotKeySignature,
            id: Self.toggleHotKeyID
        )
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            binding.keyCode,
            binding.modifiers.carbonFlags,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &newRef
        )
        guard status == noErr, let newRef else {
            return false
        }
        hotKeyRef = newRef
        return true
    }

    func unregister() {
        unregisterHotKeyOnly()
        trampoline.setHandler(nil)
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private func unregisterHotKeyOnly() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    private func installEventHandlerIfNeeded() -> Bool {
        if eventHandlerRef != nil {
            return true
        }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var installedRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData else {
                    return OSStatus(eventNotHandledErr)
                }
                let trampoline = Unmanaged<HotKeyTrampoline>.fromOpaque(userData).takeUnretainedValue()
                trampoline.fire()
                return noErr
            },
            1,
            &eventSpec,
            Unmanaged.passUnretained(trampoline).toOpaque(),
            &installedRef
        )
        guard status == noErr, let installedRef else {
            return false
        }
        eventHandlerRef = installedRef
        return true
    }

    isolated deinit {
        unregister()
    }
}

// MARK: - In-panel keyboard interpreter

struct IslandKeyboardInput: Equatable, Sendable {
    var keyCode: UInt16
    var charactersIgnoringModifiers: String?
    var modifiers: ShortcutModifiers
    var isEditingTextInput: Bool
}

enum IslandKeyboardCommand: Equatable, Sendable {
    case closePanel
    case moveSelection(Int)
    case confirmPrimaryAction
    case selectOptionNumber(Int)
}

enum IslandKeyboardInterpreter {
    static func interpret(_ input: IslandKeyboardInput) -> IslandKeyboardCommand? {
        if Int(input.keyCode) == kVK_Escape {
            return .closePanel
        }

        guard !input.isEditingTextInput else {
            return nil
        }

        switch Int(input.keyCode) {
        case kVK_UpArrow:
            return .moveSelection(-1)
        case kVK_DownArrow:
            return .moveSelection(1)
        case kVK_Tab:
            return input.modifiers.contains(.shift) ? .moveSelection(-1) : .moveSelection(1)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            return .confirmPrimaryAction
        default:
            break
        }

        // Plain digits 1-9 (without Command/Control/Option) trigger quick choices / approvals.
        let nonShiftModifiers: ShortcutModifiers = input.modifiers.subtracting(.shift)
        if nonShiftModifiers.isEmpty,
           let chars = input.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespaces),
           chars.count == 1,
           let scalar = chars.unicodeScalars.first,
           scalar.value >= UInt32(UnicodeScalar("1").value),
           scalar.value <= UInt32(UnicodeScalar("9").value) {
            let number = Int(scalar.value - UInt32(UnicodeScalar("1").value)) + 1
            return .selectOptionNumber(number)
        }

        return nil
    }
}

struct PanelKeyboardEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case selectQuestionOption(Int) // 0-based index
        case submitQuestion
    }

    let id: UUID
    let sessionID: String
    let kind: Kind

    init(id: UUID = UUID(), sessionID: String, kind: Kind) {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
    }
}
