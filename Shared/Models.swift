import Foundation

enum TVBrand: String, Codable, CaseIterable, Identifiable {
    case samsung, lg, roku, androidTV
    var id: String { rawValue }
    var title: String {
        switch self {
        case .samsung: return "Samsung"
        case .lg: return "LG webOS"
        case .roku: return "Roku"
        case .androidTV: return "Android / Google TV"
        }
    }
}

struct TVDevice: Codable, Identifiable, Hashable {
    var name: String
    var brand: TVBrand
    var host: String
    /// Samsung token or LG client-key, saved after the first pairing.
    var token: String? = nil
    /// Wi-Fi MAC address, used for Wake-on-LAN power on.
    var mac: String? = nil
    var id: String { "\(brand.rawValue)-\(host)" }
}

struct TVApp: Identifiable, Hashable {
    let id: String
    let name: String
}

struct TVChannel: Identifiable, Hashable {
    let id: String
    let number: String
    let name: String
}

enum TVError: LocalizedError {
    case unreachable(String)
    case timeout
    case pairingDenied
    case unsupported(String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .unreachable(let s): return "Can't reach the TV (\(s)). Is it on and on the same Wi-Fi?"
        case .timeout: return "The TV didn't answer in time."
        case .pairingDenied: return "Pairing was declined or the code was wrong."
        case .unsupported(let s): return "\(s) isn't supported on this TV."
        case .badResponse(let s): return "Unexpected reply from the TV: \(s)"
        }
    }
}

/// Every button the remote can press. Each TV brand maps these to its own codes.
enum RemoteKey: String, Codable, CaseIterable, Identifiable {
    case power, up, down, left, right, ok, back, home, menu, info, guide, exit, input
    case volumeUp, volumeDown, mute, channelUp, channelDown
    case play, pause, rewind, fastForward
    case red, green, yellow, blue
    case n0, n1, n2, n3, n4, n5, n6, n7, n8, n9

    var id: String { rawValue }

    var digit: Character? {
        switch self {
        case .n0: return "0"; case .n1: return "1"; case .n2: return "2"; case .n3: return "3"
        case .n4: return "4"; case .n5: return "5"; case .n6: return "6"; case .n7: return "7"
        case .n8: return "8"; case .n9: return "9"
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .power: return "Power"
        case .up: return "Up"
        case .down: return "Down"
        case .left: return "Left"
        case .right: return "Right"
        case .ok: return "OK"
        case .back: return "Back"
        case .home: return "Home"
        case .menu: return "Menu"
        case .info: return "Info"
        case .guide: return "Guide"
        case .exit: return "Exit"
        case .input: return "Input"
        case .volumeUp: return "Volume Up"
        case .volumeDown: return "Volume Down"
        case .mute: return "Mute"
        case .channelUp: return "Channel Up"
        case .channelDown: return "Channel Down"
        case .play: return "Play"
        case .pause: return "Pause"
        case .rewind: return "Rewind"
        case .fastForward: return "Fast Forward"
        case .red: return "Red"
        case .green: return "Green"
        case .yellow: return "Yellow"
        case .blue: return "Blue"
        default: return digit.map { "Number \($0)" } ?? rawValue
        }
    }

    // MARK: Per-brand codes

    var samsung: String {
        switch self {
        case .power: return "KEY_POWER"
        case .up: return "KEY_UP"
        case .down: return "KEY_DOWN"
        case .left: return "KEY_LEFT"
        case .right: return "KEY_RIGHT"
        case .ok: return "KEY_ENTER"
        case .back: return "KEY_RETURN"
        case .home: return "KEY_HOME"
        case .menu: return "KEY_MENU"
        case .info: return "KEY_INFO"
        case .guide: return "KEY_GUIDE"
        case .exit: return "KEY_EXIT"
        case .input: return "KEY_SOURCE"
        case .volumeUp: return "KEY_VOLUP"
        case .volumeDown: return "KEY_VOLDOWN"
        case .mute: return "KEY_MUTE"
        case .channelUp: return "KEY_CHUP"
        case .channelDown: return "KEY_CHDOWN"
        case .play: return "KEY_PLAY"
        case .pause: return "KEY_PAUSE"
        case .rewind: return "KEY_REWIND"
        case .fastForward: return "KEY_FF"
        case .red: return "KEY_RED"
        case .green: return "KEY_GREEN"
        case .yellow: return "KEY_YELLOW"
        case .blue: return "KEY_CYAN"
        default: return "KEY_\(digit ?? "0")"
        }
    }

    /// Roku ECP key name, nil if Roku has no such key.
    var roku: String? {
        switch self {
        case .power: return "Power"
        case .up: return "Up"
        case .down: return "Down"
        case .left: return "Left"
        case .right: return "Right"
        case .ok: return "Select"
        case .back: return "Back"
        case .home: return "Home"
        case .menu: return "Info"
        case .info: return "Info"
        case .input: return "InputTuner"
        case .volumeUp: return "VolumeUp"
        case .volumeDown: return "VolumeDown"
        case .mute: return "VolumeMute"
        case .channelUp: return "ChannelUp"
        case .channelDown: return "ChannelDown"
        case .play, .pause: return "Play"
        case .rewind: return "Rev"
        case .fastForward: return "Fwd"
        case .guide, .exit, .red, .green, .yellow, .blue: return nil
        default: return "Lit_\(digit ?? "0")"
        }
    }

    /// webOS pointer-socket button name, nil if handled another way.
    var lgButton: String? {
        switch self {
        case .up: return "UP"
        case .down: return "DOWN"
        case .left: return "LEFT"
        case .right: return "RIGHT"
        case .ok: return "ENTER"
        case .back: return "BACK"
        case .home: return "HOME"
        case .menu: return "MENU"
        case .info: return "INFO"
        case .guide: return "GUIDE"
        case .exit: return "EXIT"
        case .play: return "PLAY"
        case .pause: return "PAUSE"
        case .rewind: return "REWIND"
        case .fastForward: return "FASTFORWARD"
        case .red: return "RED"
        case .green: return "GREEN"
        case .yellow: return "YELLOW"
        case .blue: return "BLUE"
        case .channelUp: return "CHANNELUP"
        case .channelDown: return "CHANNELDOWN"
        case .volumeUp: return "VOLUMEUP"
        case .volumeDown: return "VOLUMEDOWN"
        case .mute: return "MUTE"
        case .power, .input: return nil
        default: return digit.map { String($0) }
        }
    }

    /// Android KeyEvent code used by the Android TV remote protocol.
    var android: Int {
        switch self {
        case .power: return 26
        case .up: return 19
        case .down: return 20
        case .left: return 21
        case .right: return 22
        case .ok: return 23
        case .back: return 4
        case .home: return 3
        case .menu: return 82
        case .info: return 165
        case .guide: return 172
        case .exit: return 4
        case .input: return 178
        case .volumeUp: return 24
        case .volumeDown: return 25
        case .mute: return 164
        case .channelUp: return 166
        case .channelDown: return 167
        case .play: return 126
        case .pause: return 127
        case .rewind: return 89
        case .fastForward: return 90
        case .red: return 183
        case .green: return 184
        case .yellow: return 185
        case .blue: return 186
        default: return 7 + Int(String(digit ?? "0"))!
        }
    }
}
