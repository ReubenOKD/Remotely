import Foundation

/// LG webOS: SSAP over WebSocket (wss 3001, falling back to ws 3000) plus a second "pointer" socket for buttons.
/// First connect shows a pairing prompt on the TV; the returned client-key is saved.
final class LGClient: TVClient {
    let device: TVDevice
    var supportsPointer: Bool { true }

    private lazy var session = TVSessionDelegate.session(device)
    deinit { session.invalidateAndCancel() }
    private var task: URLSessionWebSocketTask?
    private var inputTask: URLSessionWebSocketTask?
    private var clientKey: String?

    private var firstGate = Gate<Void>()
    private var registerGate = Gate<Void>()
    private var lastRegisterError = ""

    private let lock = NSLock()
    private var pending: [String: Gate<[String: Any]>] = [:]
    private var counter = 0
    private var closed = false

    init(device: TVDevice) {
        self.device = device
        self.clientKey = device.token
    }

    // MARK: Connection

    func connect() async throws {
        closed = false
        var lastError: Error = TVError.unreachable(device.host)
        for urlString in ["wss://\(device.host):3001", "ws://\(device.host):3000"] {
            if urlString.hasPrefix("ws:"), Vault.get("tls-" + device.id) != nil { break }
            guard let url = URL(string: urlString) else { continue }
            do {
                try await open(url)
                return
            } catch {
                lastError = error
                task?.cancel(with: .goingAway, reason: nil)
                task = nil
                if let e = error as? TVError, case .pairingDenied = e { break }
            }
        }
        throw lastError
    }

    private func open(_ url: URL) async throws {
        let t = session.webSocketTask(with: url)
        task = t
        t.resume()
        listen(t)

        for signed in [true, false] {
            firstGate = Gate<Void>()
            registerGate = Gate<Void>()
            lastRegisterError = ""
            try await sendRaw(registerMessage(signed: signed))
            // The TV answers right away; if not, this isn't a webOS TV on this port.
            _ = try await firstGate.wait(timeout: 4)
            do {
                // Then up to a minute for the user to press OK on the TV.
                try await registerGate.wait(timeout: 60)
                return
            } catch let e as TVError {
                if case .pairingDenied = e, signed, !lastRegisterError.lowercased().contains("denied") { continue }
                throw e
            }
        }
        throw TVError.pairingDenied
    }

    func disconnect() {
        closed = true
        failAllPending()
        task?.cancel(with: .goingAway, reason: nil)
        inputTask?.cancel(with: .goingAway, reason: nil)
        task = nil
        inputTask = nil
        firstGate.fail(TVError.unreachable(device.host))
        registerGate.fail(TVError.unreachable(device.host))
    }

    private func registerMessage(signed: Bool) throws -> [String: Any] {
        guard let url = Bundle.main.url(forResource: "lg_manifest", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var payload = root[signed ? "signed" : "unsigned"] as? [String: Any] else {
            throw TVError.badResponse("lg_manifest.json missing from the app bundle")
        }
        if let key = clientKey { payload["client-key"] = key }
        return ["type": "register", "id": "register_0", "payload": payload]
    }

    private func listen(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self, !self.closed, self.task === t else { return }
            switch result {
            case .failure:
                self.firstGate.fail(TVError.unreachable(self.device.host))
                self.registerGate.fail(TVError.unreachable(self.device.host))
                self.failAllPending()
            case .success(let message):
                if case .string(let s) = message { self.handle(s) }
                self.listen(t)
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }
        let id = obj["id"] as? String ?? ""

        if id == "register_0" || type == "registered" {
            switch type {
            case "response":
                firstGate.succeed(())
            case "registered":
                firstGate.succeed(())
                if let key = (obj["payload"] as? [String: Any])?["client-key"] as? String {
                    clientKey = key
                    guard DeviceStore.saveToken(key, for: device) else {
                        registerGate.fail(TVError.badResponse("could not save pairing key"))
                        return
                    }
                }
                registerGate.succeed(())
            case "error":
                lastRegisterError = obj["error"] as? String ?? ""
                firstGate.succeed(())
                registerGate.fail(TVError.pairingDenied)
            default: break
            }
            return
        }

        lock.lock()
        let gate = pending[id]
        lock.unlock()
        gate?.succeed(obj)
    }

    private func addPending(_ gate: Gate<[String: Any]>) -> String {
        lock.lock()
        defer { lock.unlock() }
        counter += 1
        let id = "req_\(counter)"
        pending[id] = gate
        return id
    }

    private func removePending(_ id: String) {
        lock.lock()
        pending.removeValue(forKey: id)
        lock.unlock()
    }

    private func failAllPending() {
        lock.lock()
        let all = pending.values
        pending.removeAll()
        lock.unlock()
        for g in all { g.fail(TVError.unreachable(device.host)) }
    }

    // MARK: Sending

    private func sendRaw(_ obj: [String: Any]) async throws {
        guard let task else { throw TVError.unreachable(device.host) }
        let data = try JSONSerialization.data(withJSONObject: obj)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    @discardableResult
    private func request(_ uri: String, _ payload: [String: Any] = [:]) async throws -> [String: Any] {
        let gate = Gate<[String: Any]>()
        let id = addPending(gate)
        defer { removePending(id) }

        try await sendRaw(["id": id, "type": "request", "uri": "ssap://\(uri)", "payload": payload])
        let reply = try await gate.wait(timeout: 8)
        if (reply["type"] as? String) == "error" {
            throw TVError.badResponse(reply["error"] as? String ?? "request failed")
        }
        return reply["payload"] as? [String: Any] ?? [:]
    }

    private func input(_ message: String) async throws {
        if inputTask == nil {
            let reply = try await request("com.webos.service.networkinput/getPointerInputSocket")
            guard let path = reply["socketPath"] as? String, let url = URL(string: path), url.host == device.host, ["ws","wss"].contains(url.scheme) else {
                throw TVError.badResponse("no pointer socket")
            }
            let t = session.webSocketTask(with: url)
            inputTask = t
            t.resume()
        }
        try await inputTask?.send(.string(message))
    }

    // MARK: TVClient

    func send(_ key: RemoteKey) async throws {
        switch key {
        case .power:
            try await request("system/turnOff")
        case .input:
            try await request("system.launcher/launch", ["id": "com.webos.app.inputpicker"])
        case .volumeUp:
            try await request("audio/volumeUp")
        case .volumeDown:
            try await request("audio/volumeDown")
        default:
            guard let name = key.lgButton else { throw TVError.unsupported(key.title) }
            try await input("type:button\nname:\(name)\n\n")
        }
    }

    func search() async throws { try await input("type:button\nname:SEARCH\n\n") }

    func sendText(_ text: String) async throws {
        try await request("com.webos.service.ime/insertText", ["text": text, "replace": 0])
    }

    func backspace() async throws {
        try await request("com.webos.service.ime/deleteCharacters", ["count": 1])
    }

    func moveCursor(dx: Int, dy: Int) async throws {
        try await input("type:move\ndx:\(dx)\ndy:\(dy)\ndown:0\n\n")
    }

    func click() async throws { try await input("type:click\n\n") }

    func apps() async throws -> [TVApp] {
        let reply = try await request("com.webos.applicationManager/listLaunchPoints")
        let points = reply["launchPoints"] as? [[String: Any]] ?? []
        return points.compactMap {
            guard let id = $0["id"] as? String, let title = $0["title"] as? String else { return nil }
            return TVApp(id: id, name: title)
        }
    }

    func launch(_ app: TVApp) async throws {
        try await request("system.launcher/launch", ["id": app.id])
    }

    func channels() async throws -> [TVChannel] {
        guard let reply = try? await request("tv/getChannelList") else { return [] }
        let list = reply["channelList"] as? [[String: Any]] ?? []
        return list.compactMap {
            guard let id = $0["channelId"] as? String else { return nil }
            let number = $0["channelNumber"] as? String ?? ""
            return TVChannel(id: id, number: number, name: $0["channelName"] as? String ?? number)
        }
    }

    func tune(_ channel: TVChannel) async throws {
        try await request("tv/openChannel", ["channelId": channel.id])
    }
}
