import Foundation

/// Samsung Tizen TVs (2016+): secure WebSocket on port 8002. First connect shows an Allow prompt on the TV;
/// the TV then returns a token that we save so it never asks again.
final class SamsungClient: TVClient {
    let device: TVDevice
    var supportsPointer: Bool { true }

    private let delegate = TrustAllDelegate()
    private lazy var session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
    private var task: URLSessionWebSocketTask?
    private var connectGate = Gate<Void>()
    private var appsGate: Gate<[TVApp]>?
    private var token: String?
    private var closed = false

    init(device: TVDevice) {
        self.device = device
        self.token = device.token
    }

    func connect() async throws {
        closed = false
        let name = Data("Remotely".utf8).base64EncodedString()
        var urlString = "wss://\(device.host):8002/api/v2/channels/samsung.remote.control?name=\(name)"
        if let token { urlString += "&token=\(token)" }
        guard let url = URL(string: urlString) else { throw TVError.unreachable(device.host) }

        connectGate = Gate<Void>()
        let t = session.webSocketTask(with: url)
        task = t
        t.resume()
        listen(t)
        do {
            // Long timeout: the user may need to pick up the TV remote and press Allow.
            try await connectGate.wait(timeout: 40)
        } catch let e as TVError {
            disconnect()
            throw e
        } catch {
            disconnect()
            throw TVError.unreachable(device.host)
        }
    }

    func disconnect() {
        closed = true
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connectGate.fail(TVError.unreachable(device.host))
    }

    private func listen(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self, !self.closed, self.task === t else { return }
            switch result {
            case .failure:
                self.connectGate.fail(TVError.unreachable(self.device.host))
            case .success(let message):
                if case .string(let s) = message { self.handle(s) }
                self.listen(t)
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = obj["event"] as? String else { return }
        let payload = obj["data"] as? [String: Any]

        switch event {
        case "ms.channel.connect":
            if let t = payload?["token"] as? String {
                token = t
                DeviceStore.saveToken(t, for: device)
            }
            connectGate.succeed(())
        case "ms.channel.unauthorized", "ms.channel.timeOut":
            connectGate.fail(TVError.pairingDenied)
        case "ed.installedApp.get":
            let list = (payload?["data"] as? [[String: Any]]) ?? []
            let apps: [TVApp] = list.compactMap {
                guard let id = $0["appId"] as? String, let name = $0["name"] as? String else { return nil }
                return TVApp(id: id, name: name)
            }
            appsGate?.succeed(apps)
        default: break
        }
    }

    private func sendJSON(_ obj: [String: Any]) async throws {
        guard let task else { throw TVError.unreachable(device.host) }
        let data = try JSONSerialization.data(withJSONObject: obj)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func control(_ params: [String: Any]) async throws {
        try await sendJSON(["method": "ms.remote.control", "params": params])
    }

    func send(_ key: RemoteKey) async throws {
        try await control(["Cmd": "Click", "DataOfCmd": key.samsung, "Option": "false", "TypeOfRemote": "SendRemoteKey"])
    }

    func sendText(_ text: String) async throws {
        try await sendJSON(["method": "ms.channel.emit", "params": ["event": "custom.remote.textReceived", "to": "broadcast"]])
        try await control(["Cmd": Data(text.utf8).base64EncodedString(), "DataOfCmd": "base64", "TypeOfRemote": "SendInputString"])
        try await control(["TypeOfRemote": "SendInputEnd"])
    }

    func moveCursor(dx: Int, dy: Int) async throws {
        try await control(["Cmd": "Move", "Position": ["x": dx, "y": dy, "Time": "0"], "TypeOfRemote": "ProcessMouseDevice"])
    }

    func click() async throws {
        try await control(["Cmd": "LeftClick", "TypeOfRemote": "ProcessMouseDevice"])
    }

    func apps() async throws -> [TVApp] {
        let gate = Gate<[TVApp]>()
        appsGate = gate
        try await sendJSON(["method": "ms.channel.emit", "params": ["event": "ed.installedApp.get", "to": "host"]])
        // Not every Samsung model answers this; an empty list is fine.
        return (try? await gate.wait(timeout: 4)) ?? []
    }

    func launch(_ app: TVApp) async throws {
        try await sendJSON([
            "method": "ms.channel.emit",
            "params": ["event": "ed.apps.launch", "to": "host",
                       "data": ["action_type": "DEEP_LINK", "appId": app.id, "metaTag": ""]]
        ])
    }
}
