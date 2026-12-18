import Foundation

typealias JSON = [String: Any]

extension RemoteKey {
    var fire: String? {
        [.up:"dpad_up", .down:"dpad_down", .left:"dpad_left", .right:"dpad_right",
         .ok:"select", .back:"back", .home:"home", .menu:"menu", .power:"power"][self]
    }
    var vizio: (Int, Int)? {
        [.up:(3,8), .down:(3,0), .left:(3,1), .right:(3,7), .ok:(3,2), .back:(4,0),
         .home:(4,3), .menu:(4,8), .exit:(9,0), .volumeUp:(5,1), .volumeDown:(5,0),
         .mute:(5,4), .channelUp:(8,1), .channelDown:(8,0), .power:(11,2), .input:(7,1),
         .play:(2,3), .pause:(2,2), .rewind:(2,1), .fastForward:(2,0)][self]
    }
    var philips: String? {
        if let digit { return "Digit\(digit)" }
        return [.power:"Standby", .up:"CursorUp", .down:"CursorDown", .left:"CursorLeft", .right:"CursorRight",
                .ok:"Confirm", .back:"Back", .home:"Home", .menu:"Options", .input:"Source", .guide:"TVGuide",
                .volumeUp:"VolumeUp", .volumeDown:"VolumeDown", .mute:"Mute", .channelUp:"ChannelStepUp",
                .channelDown:"ChannelStepDown", .play:"Play", .pause:"Pause", .rewind:"Rewind",
                .fastForward:"FastForward", .info:"Info", .red:"RedColour", .green:"GreenColour",
                .yellow:"YellowColour", .blue:"BlueColour"][self]
    }
    var sonyNames: [String] {
        let digits = ["Num0","Num1","Num2","Num3","Num4","Num5","Num6","Num7","Num8","Num9"]
        if let index = digit?.wholeNumberValue { return [digits[index]] }
        return [.power:["TvPower","Power"], .ok:["Confirm","DpadCenter","Enter"], .back:["Return","Back"],
                .menu:["Options","ActionMenu"], .info:["Display","Info"], .guide:["GGuide","Guide"],
                .input:["Input","InputSelect"], .rewind:["Rewind","Rew"], .fastForward:["Forward","FastForward"]][self] ?? [rawValue]
    }
    var vidaa: String {
        if let digit { return "KEY_\(digit)" }
        return "KEY_" + ([.back:"RETURNS",.fastForward:"FORWARD",.rewind:"BACK",.guide:"EPG",
                          .input:"INPUT",.channelUp:"CHANNELUP",.channelDown:"CHANNELDOWN"][self] ?? rawValue.uppercased())
    }
}

protocol PINSession: AnyObject {
    func start() async throws
    func confirm(_ code: String) async throws -> String
    func cancel()
}
extension AndroidTVPairing: PINSession {
    func confirm(_ code: String) async throws -> String { try await finish(code: code); return "paired" }
}

final class LocalHTTP {
    private let base: String
    private let headers: [String:String]
    private let session: URLSession
    init(_ device: TVDevice, port: Int, tls: Bool = false, headers: [String:String] = [:], session: URLSession? = nil) {
        base = "\(tls ? "https" : "http")://\(device.host):\(port)"
        self.headers = headers
        self.session = session ?? TVSessionDelegate.session(device)
    }
    deinit { close() }
    func close() { session.invalidateAndCancel() }

    @discardableResult func request(_ method: String, _ path: String, _ body: JSON? = nil,
                                    xml: String? = nil, action: String? = nil) async throws -> Data {
        guard let url = URL(string: base + path), let host = url.host, LocalAddress.valid(host),
              url.user == nil, url.password == nil else { throw TVError.badResponse("invalid local address") }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        req.httpMethod = method
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        if let xml {
            req.httpBody = Data(xml.utf8)
            req.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue(action, forHTTPHeaderField: "SOAPACTION")
        } else {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        }
        let (data, response) = try await session.data(for: req)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw TVError.unreachable(host) }
        if [401,403].contains(status) { throw TVError.pairingDenied }
        guard (200...299).contains(status) else { throw TVError.badResponse("HTTP \(status)") }
        return data
    }
    @discardableResult func json(_ method: String, _ path: String, _ body: JSON? = nil) async throws -> JSON {
        let data = try await request(method, path, body)
        if data.isEmpty { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? JSON else {
            throw TVError.badResponse("invalid JSON response")
        }
        if let result = (object["STATUS"] as? JSON)?["RESULT"] as? String, result != "SUCCESS" {
            if result.contains("AUTH") || result.contains("CHALLENGE") { throw TVError.pairingDenied }
            throw TVError.badResponse(result)
        }
        return object
    }
}

final class CodePairing: PINSession {
    let device: TVDevice
    let http: LocalHTTP
    private let id = UUID().uuidString
    private var challenge: JSON?
    init(_ device: TVDevice, session: URLSession? = nil) {
        self.device = device
        http = NetworkClient.service(device, pairing: true, session:session)
    }
    func start() async throws {
        if device.brand == .fireTV {
            do { try await http.request("POST", "/v1/FireTV/pin/display", ["friendlyName":"Remotely"]) }
            catch let e as URLError where [.cannotConnectToHost,.timedOut].contains(e.code) {
                try await LocalHTTP(device,port:8009).request("POST","/apps/FireTVRemote")
                try await Task.sleep(nanoseconds:1_200_000_000)
                try await http.request("POST", "/v1/FireTV/pin/display", ["friendlyName":"Remotely"])
            }
        } else {
            let reply = try await http.json("PUT", "/pairing/start", ["DEVICE_ID":id, "DEVICE_NAME":"Remotely"])
            guard let item = reply["ITEM"] as? JSON, let token = item["PAIRING_REQ_TOKEN"] as? NSNumber else {
                throw TVError.badResponse("no pairing challenge")
            }
            challenge = ["DEVICE_ID":id, "CHALLENGE_TYPE":item["CHALLENGE_TYPE"] as? Int ?? 1, "PAIRING_REQ_TOKEN":token]
        }
    }
    func confirm(_ code: String) async throws -> String {
        if device.brand == .fireTV {
            let reply = try await http.json("POST","/v1/FireTV/pin/verify",["pin":code])
            guard let token = reply["description"] as? String, !token.isEmpty else { throw TVError.pairingDenied }
            return token
        }
        guard var payload = challenge else { throw TVError.pairingDenied }
        payload["RESPONSE_VALUE"] = code
        let reply = try await http.json("PUT", "/pairing/pair", payload)
        guard let token = (reply["ITEM"] as? JSON)?["AUTH_TOKEN"] as? String, !token.isEmpty else { throw TVError.pairingDenied }
        challenge = nil
        return token
    }
    func cancel() {
        if var payload = challenge {
            challenge = nil
            payload["RESPONSE_VALUE"] = "1111"
            Task { [http] in _ = try? await http.request("PUT", "/pairing/cancel", payload); http.close() }
        } else { http.close() }
    }
}

/// Request/response TV protocols. Commands never follow redirects, even during pairing.
final class NetworkClient: TVClient {
    let device: TVDevice
    let http: LocalHTTP
    private var keys = [String:String]()
    private var apiVersion = 1
    init(device: TVDevice, http: LocalHTTP? = nil) {
        self.device = device
        self.http = http ?? Self.service(device)
    }
    static func service(_ device: TVDevice, pairing: Bool = false, session: URLSession? = nil) -> LocalHTTP {
        let token = pairing ? nil : device.token
        switch device.brand {
        case .fireTV:
            var headers = ["X-Api-Key":"0987654321"]
            headers["X-Client-Token"] = token
            return LocalHTTP(device, port: 8080, tls: true, headers: headers, session:session)
        case .vizio: return LocalHTTP(device, port: device.port ?? 7345, tls: true, headers: token.map { ["AUTH":$0] } ?? [:],session:session)
        case .sony: return LocalHTTP(device, port: 80, headers: token.map { ["X-Auth-PSK":$0] } ?? [:],session:session)
        case .philips: return LocalHTTP(device, port: 1925,session:session)
        case .assistant: return LocalHTTP(device, port: device.port ?? 8123, tls: device.secure ?? true,
            headers: token.map { ["Authorization":"Bearer \($0)"] } ?? [:],session:session)
        default: return LocalHTTP(device, port: 80)
        }
    }
    private func sony(_ service: String, _ method: String, _ params: [JSON] = []) async throws -> [Any] {
        let result = try await http.json("POST", "/sony/" + service, ["method":method,"params":params,"id":1,"version":"1.0"])
        guard let values = result["result"] as? [Any] else { throw TVError.badResponse("BRAVIA refused \(method). Check IP Control and the pre-shared key.") }
        return values
    }
    func connect() async throws {
        if device.brand.needsPIN && !device.authorised { throw TVError.pairingDenied }
        switch device.brand {
        case .sony:
            let items = try await sony("system", "getRemoteControllerInfo")
            guard let list = items.last as? [JSON] else { throw TVError.badResponse("missing IRCC keys") }
            for row in list {
                if let name = row["name"] as? String, let value = row["value"] as? String,
                   Data(base64Encoded: value) != nil { keys[name.lowercased()] = value }
            }
            if keys.isEmpty { throw TVError.unsupported("BRAVIA remote keys") }
        case .philips:
            for version in [6,5,1] {
                if let info = try? await http.json("GET", "/\(version)/system"),
                   info["model"] != nil || info["name"] != nil || info["api_version"] != nil {
                    apiVersion = version
                    return
                }
            }
            throw TVError.badResponse("No jointSPACE HTTP service. Try Android / Google TV on compatible models.")
        case .vizio:
            let result = try await http.json("GET", "/state/device/power_mode")
            guard result["STATUS"] != nil else { throw TVError.badResponse("no SmartCast status") }
        case .fireTV:
            let info = try await http.json("GET","/v1/FireTV/status")
            guard !info.isEmpty else { throw TVError.badResponse("no Fire TV status") }
        case .assistant:
            guard let entity = device.entity, LocalAddress.entity(entity), device.authorised else { throw TVError.pairingDenied }
            let result = try await http.json("GET", "/api/states/\(entity)")
            guard result["entity_id"] as? String == entity, let state = result["state"] as? String, state != "unavailable" else {
                throw TVError.unreachable("Home Assistant remote unavailable")
            }
        default: throw TVError.unsupported("This connection")
        }
    }
    func disconnect() { http.close() }

    private func vizioKeys(_ pairs: [(Int, Int)]) async throws {
        let list: [JSON] = pairs.map { ["CODESET":$0.0, "CODE":$0.1, "ACTION":"KEYPRESS"] }
        try await http.json("PUT", "/key_command/", ["KEYLIST":list])
    }
    func send(_ key: RemoteKey) async throws {
        switch device.brand {
        case .sony:
            guard let code = key.sonyNames.compactMap({ keys[$0.lowercased()] }).first else { throw TVError.unsupported(key.title) }
            let ns = "urn:schemas-sony-com:service:IRCC:1"
            let xml = """
            <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:X_SendIRCC xmlns:u="\(ns)"><IRCCCode>\(code)</IRCCCode></u:X_SendIRCC></s:Body></s:Envelope>
            """
            try await http.request("POST","/sony/IRCC",xml:xml,action:"\"\(ns)#X_SendIRCC\"")
        case .philips:
            guard let command = key.philips else { throw TVError.unsupported(key.title) }
            try await http.request("POST", "/\(apiVersion)/input/key", ["key":command])
        case .fireTV:
            if let command = key.fire { try await http.request("POST","/v1/FireTV?action=\(command)") }
            else if key == .play || key == .pause { try await http.request("POST","/v1/media?action=play") }
            else if key == .rewind || key == .fastForward {
                try await http.request("POST","/v1/media?action=scan",["direction":key == .rewind ? "backward" : "forward",
                                                                         "durationInSeconds":"10","speed":"1"])
            } else { throw TVError.unsupported(key.title) }
        case .vizio:
            if let code = key.vizio { try await vizioKeys([code]) }
            else if let digit = key.digit { try await sendText(String(digit)) }
            else { throw TVError.unsupported(key.title) }
        case .assistant:
            guard let entity = device.entity, LocalAddress.entity(entity) else { throw TVError.badResponse("invalid remote entity") }
            try await http.request("POST", "/api/services/remote/send_command", ["entity_id":entity, "command":[key.vidaa]])
        default: throw TVError.unsupported(key.title)
        }
    }

    func sendText(_ text: String) async throws {
        switch device.brand {
        case .vizio:
            guard text.utf8.allSatisfy({ $0 < 128 }) else { throw TVError.unsupported("Non-ASCII text") }
            try await vizioKeys(text.utf8.map { (0,Int($0)) })
        case .fireTV:
            do { try await http.request("POST", "/v1/FireTV/keyboard", ["text":text]) }
            catch TVError.badResponse("HTTP 404") { try await http.request("POST", "/v1/FireTV/text", ["text":text]) }
        default: throw TVError.unsupported("Keyboard")
        }
    }
    func backspace() async throws {
        guard device.brand == .vizio else { throw TVError.unsupported("Backspace") }
        try await vizioKeys([(0,8)])
    }
    func apps() async throws -> [TVApp] {
        switch device.brand {
        case .fireTV:
            if let data = try? await http.request("GET","/v1/FireTV/appsV2"),
               let result = try? JSONSerialization.jsonObject(with:data) {
                let rows = result as? [JSON] ?? (result as? JSON)?["apps"] as? [JSON] ?? []
                let apps = rows.compactMap { row -> TVApp? in
                    guard let id = (row["packageName"] ?? row["appId"] ?? row["package"]) as? String,
                          let name = (row["displayName"] ?? row["name"] ?? row["appName"] ?? row["label"]) as? String else { return nil }
                    return TVApp(id:id,name:name)
                }
                if !apps.isEmpty { return apps }
            }
            return [TVApp(id:"com.amazon.firetv.youtube",name:"YouTube"), .init(id:"com.netflix.ninja",name:"Netflix"),
                              .init(id:"com.disney.disneyplus",name:"Disney+"), .init(id:"com.apple.atve.amazon.appletv",name:"Apple TV"),
                              .init(id:"com.amazon.bueller.music",name:"Amazon Music"), .init(id:"com.hulu.plus",name:"Hulu")]
        case .vizio: return [TVApp(id:"4",name:"Prime Video"),.init(id:"9",name:"Plex"),.init(id:"3",name:"Hulu"),.init(id:"6",name:"iHeartRadio")]
        case .sony:
            let list = try await sony("appControl","getApplicationList").first as? [JSON] ?? []
            return list.compactMap { item in
                guard let id = item["uri"] as? String, let title = item["title"] as? String else { return nil }
                return TVApp(id:id,name:title)
            }
        default: return []
        }
    }
    func launch(_ app: TVApp) async throws {
        switch device.brand {
        case .fireTV:
            guard app.id.range(of: #"^[a-zA-Z0-9_]+(\.[a-zA-Z0-9_]+)+$"#, options:.regularExpression) != nil else {
                throw TVError.badResponse("invalid Fire TV package")
            }
            try await http.request("POST","/v1/FireTV/app/\(app.id)")
        case .vizio: try await http.json("PUT","/app/launch",["VALUE":["NAME_SPACE":2,"APP_ID":app.id,"MESSAGE":""] as JSON])
        case .sony: _ = try await sony("appControl", "setActiveApp", [["uri":app.id]])
        default: throw TVError.unsupported("App launcher")
        }
    }
}
