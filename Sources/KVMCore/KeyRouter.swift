import Foundation

/// Pure decision logic: which machine gets a key/button. No key may ever get stuck on either Mac:
/// a release always goes to the machine that saw the press.
public struct KeyRouter {
    public enum Decision: Equatable {
        case local            // let macOS on this Mac have it
        case swallow          // nobody gets it
        case remote(flags: UInt64)
        case toggle           // hotkey: Ctrl+Option+M
        case panic            // Ctrl+Option+Cmd+Esc: always come back here
    }

    public static let ctrl: UInt64 = 0x40000, option: UInt64 = 0x80000, shift: UInt64 = 0x20000
    public static let command: UInt64 = 0x100000, fn: UInt64 = 0x800000
    static let keyM: UInt16 = 46, keyEsc: UInt16 = 53, capsLock: UInt16 = 57

    /// Modifier keycode -> (device specific bit, generic bit)
    public static let modifiers: [UInt16: (device: UInt64, generic: UInt64)] = [
        59: (0x1, ctrl), 62: (0x2000, ctrl), 56: (0x2, shift), 60: (0x4, shift),
        55: (0x8, command), 54: (0x10, command), 58: (0x20, option), 61: (0x40, option), 63: (fn, fn),
    ]

    public private(set) var isRemote = false
    private var localKeys = Set<UInt16>(), remoteKeys = Set<UInt16>(), deadKeys = Set<UInt16>()
    private var localButtons = Set<UInt8>(), remoteButtons = Set<UInt8>()

    public init() {}
    public mutating func setRemote(_ on: Bool) { isRemote = on }
    public var anythingHeldRemotely: Bool { !remoteKeys.isEmpty || !remoteButtons.isEmpty }
    public var anyButtonDown: Bool { !localButtons.isEmpty || !remoteButtons.isEmpty }

    /// Hides modifiers that are still being held from before the switch.
    public func remoteFlags(_ flags: UInt64) -> UInt64 {
        var out = flags
        for code in localKeys {
            guard let m = Self.modifiers[code] else { continue }
            out &= ~m.device
            let twinHeld = Self.modifiers.contains { $0.key != code && $0.value.generic == m.generic
                && !localKeys.contains($0.key) && flags & $0.value.device != 0 }
            if !twinHeld { out &= ~m.generic }
        }
        return out
    }

    public mutating func key(_ kind: KeyKind, code: UInt16, flags: UInt64, isRepeat: Bool) -> Decision {
        var isDown = kind == .down
        if kind == .flags {
            guard let m = Self.modifiers[code] else { // caps lock: a toggle, has no "held" state
                return isRemote ? .remote(flags: remoteFlags(flags)) : .local
            }
            isDown = flags & m.device != 0
        }
        if kind == .down {
            let held = flags & (Self.ctrl | Self.option | Self.shift | Self.command)
            if code == Self.keyEsc, held == Self.ctrl | Self.option | Self.command {
                deadKeys.insert(code); return isRepeat ? .swallow : .panic
            }
            if code == Self.keyM, held == Self.ctrl | Self.option {
                deadKeys.insert(code); return isRepeat ? .swallow : .toggle
            }
        }
        if !isDown {
            if deadKeys.remove(code) != nil { return .swallow }
            if localKeys.remove(code) != nil { return .local }
            if remoteKeys.remove(code) != nil { return isRemote ? .remote(flags: remoteFlags(flags)) : .swallow }
            return isRemote ? .remote(flags: remoteFlags(flags)) : .local
        }
        // A key held across a switch keeps auto-repeating: drop those repeats.
        if isRepeat, deadKeys.contains(code) || (isRemote ? localKeys : remoteKeys).contains(code) { return .swallow }
        if isRemote { localKeys.remove(code); remoteKeys.insert(code); return .remote(flags: remoteFlags(flags)) }
        remoteKeys.remove(code); localKeys.insert(code)
        return .local
    }

    public mutating func button(_ button: UInt8, down: Bool, flags: UInt64) -> Decision {
        if down {
            if isRemote { remoteButtons.insert(button); return .remote(flags: remoteFlags(flags)) }
            localButtons.insert(button); return .local
        }
        if localButtons.remove(button) != nil { return .local }
        if remoteButtons.remove(button) != nil { return isRemote ? .remote(flags: remoteFlags(flags)) : .swallow }
        return isRemote ? .remote(flags: remoteFlags(flags)) : .local
    }
}
