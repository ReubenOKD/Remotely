import Foundation

// Panasonic VIERA (2011-2017 style unencrypted network remote) and Kodi (JSON-RPC).

final class PanasonicClient: TVClient {
    let device: TVDevice
    private let http: LocalHTTP
    private static let urn = "urn:panasonic-com:service:p00NetworkControl:1"
    init(device: TVDevice) {
        self.device = device
        http = LocalHTTP(device, port: device.port ?? 55000)
    }
    func connect() async throws {
        // Any answer from the control endpoint means the TV is reachable and remote control is enabled.
        _ = try await http.request("GET", "/nrc/sdd_0.xml")
    }
    func disconnect() { http.close() }

    private func code(_ key: RemoteKey) -> String? {
        if let d = key.digit { return "NRC_D\(d)-ONOFF" }
        let map: [RemoteKey: String] = [
            .power: "POWER", .up: "UP", .down: "DOWN", .left: "LEFT", .right: "RIGHT", .ok: "ENTER",
            .back: "RETURN", .home: "HOME", .menu: "MENU", .info: "INFO", .guide: "GUIDE", .exit: "CANCEL",
            .input: "CHG_INPUT", .volumeUp: "VOLUP", .volumeDown: "VOLDOWN", .mute: "MUTE",
            .channelUp: "CH_UP", .channelDown: "CH_DOWN", .play: "PLAY", .pause: "PAUSE",
            .rewind: "REW", .fastForward: "FF", .red: "RED", .green: "GREEN", .yellow: "YELLOW", .blue: "BLUE"]
        return map[key].map { "NRC_\($0)-ONOFF" }
    }

    func send(_ key: RemoteKey) async throws {
        guard let code = code(key) else { throw TVError.unsupported(key.title) }
        let body = """
        <?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:X_SendKey xmlns:u="\(Self.urn)"><X_KeyEvent>\(code)</X_KeyEvent></u:X_SendKey></s:Body></s:Envelope>
        """
        try await http.request("POST", "/nrc/control_0", xml: body, action: "\"\(Self.urn)#X_SendKey\"")
    }
}

final class KodiClient: TVClient {
    let device: TVDevice
    private let http: LocalHTTP
    init(device: TVDevice) {
        self.device = device
        http = LocalHTTP(device, port: device.port ?? 8080)
    }
    func connect() async throws {
        _ = try await rpc("JSONRPC.Ping")
    }
    func disconnect() { http.close() }

    @discardableResult private func rpc(_ method: String, _ params: JSON = [:]) async throws -> JSON {
        var body: JSON = ["jsonrpc": "2.0", "method": method, "id": 1]
        if !params.isEmpty { body["params"] = params }
        let reply = try await http.json("POST", "/jsonrpc", body)
        if reply["error"] != nil { throw TVError.badResponse("Kodi rejected \(method)") }
        return reply
    }

    func send(_ key: RemoteKey) async throws {
        switch key {
        case .up: try await rpc("Input.Up")
        case .down: try await rpc("Input.Down")
        case .left: try await rpc("Input.Left")
        case .right: try await rpc("Input.Right")
        case .ok: try await rpc("Input.Select")
        case .back: try await rpc("Input.Back")
        case .home: try await rpc("Input.Home")
        case .menu: try await rpc("Input.ContextMenu")
        case .info: try await rpc("Input.Info")
        case .volumeUp: try await rpc("Application.SetVolume", ["volume": "increment"])
        case .volumeDown: try await rpc("Application.SetVolume", ["volume": "decrement"])
        case .mute: try await rpc("Application.SetMute", ["mute": "toggle"])
        case .play, .pause: try await rpc("Input.ExecuteAction", ["action": "playpause"])
        case .rewind: try await rpc("Input.ExecuteAction", ["action": "rewind"])
        case .fastForward: try await rpc("Input.ExecuteAction", ["action": "fastforward"])
        case .exit: try await rpc("Input.ExecuteAction", ["action": "stop"])
        case .power: try await rpc("System.Suspend")
        default: throw TVError.unsupported(key.title)
        }
    }
    func sendText(_ text: String) async throws {
        try await rpc("Input.SendText", ["text": text, "done": false])
    }
    func backspace() async throws { try await rpc("Input.ExecuteAction", ["action": "backspace"]) }
}
