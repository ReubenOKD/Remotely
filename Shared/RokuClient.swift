import Foundation

/// Roku External Control Protocol: plain HTTP on port 8060, no pairing.
final class RokuClient: TVClient {
    let device: TVDevice
    init(device: TVDevice) { self.device = device }

    private func url(_ path: String) -> URL {
        URL(string: "http://\(device.host):8060/\(path)")!
    }

    @discardableResult
    private func call(_ method: String, _ path: String) async throws -> Data {
        var req = URLRequest(url: url(path))
        req.httpMethod = method
        req.timeoutInterval = 4
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let code = (resp as? HTTPURLResponse)?.statusCode, code >= 400 {
                throw TVError.badResponse("HTTP \(code)")
            }
            return data
        } catch let e as TVError {
            throw e
        } catch {
            throw TVError.unreachable(device.host)
        }
    }

    func connect() async throws { try await call("GET", "query/device-info") }
    func disconnect() {}

    func send(_ key: RemoteKey) async throws {
        guard let name = key.roku else { throw TVError.unsupported(key.title) }
        try await call("POST", "keypress/\(name)")
    }

    func sendText(_ text: String) async throws {
        for ch in text {
            try await call("POST", "keypress/Lit_\(String(ch).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")")
        }
    }

    func backspace() async throws { try await call("POST", "keypress/Backspace") }

    func apps() async throws -> [TVApp] {
        let data = try await call("GET", "query/apps")
        return MiniXML.parse(data, record: "app").compactMap { r in
            guard let id = r["id"], let name = r["_text"], !name.isEmpty else { return nil }
            return TVApp(id: id, name: name)
        }
    }

    func launch(_ app: TVApp) async throws { try await call("POST", "launch/\(app.id)") }

    func channels() async throws -> [TVChannel] {
        // Only Roku TVs with a tuner answer this; sticks return an error, which we treat as "none".
        guard let data = try? await call("GET", "query/tv-channels") else { return [] }
        return MiniXML.parse(data, record: "channel").compactMap { r in
            guard let number = r["number"] else { return nil }
            return TVChannel(id: number, number: number, name: r["name"] ?? number)
        }
    }

    func tune(_ channel: TVChannel) async throws {
        try await call("POST", "launch/tvinput.dtv?ch=\(channel.number.urlEncoded)")
    }
}
