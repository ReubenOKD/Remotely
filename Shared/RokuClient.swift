import Foundation

/// Roku External Control Protocol: plain HTTP on port 8060, no pairing.
final class RokuClient: TVClient {
    let device: TVDevice
    init(device: TVDevice, session: URLSession = TVSessionDelegate.session()) { self.device = device; self.session = session }

    private let session: URLSession
    private func url(_ path: String) throws -> URL {
        guard LocalAddress.valid(device.host), let url = URL(string: "http://\(device.host):8060/\(path)") else { throw TVError.badResponse("invalid Roku address") }
        return url
    }

    @discardableResult
    private func call(_ method: String, _ path: String) async throws -> Data {
        var req = URLRequest(url: try url(path))
        req.httpMethod = method
        req.timeoutInterval = 4
        do {
            let (data, resp) = try await session.data(for: req)
            if let code = (resp as? HTTPURLResponse)?.statusCode, !(200...299).contains(code) {
                throw TVError.badResponse("HTTP \(code)")
            }
            return data
        } catch let e as TVError {
            throw e
        } catch {
            throw TVError.unreachable(device.host)
        }
    }

    func connect() async throws {
        let data = try await call("GET", "query/device-info")
        guard !MiniXML.parse(data, record: "device-info").isEmpty else { throw TVError.badResponse("no Roku device information") }
    }
    func replay() async throws { try await call("POST","keypress/InstantReplay") }
    func search() async throws { try await call("POST","keypress/Search") }
    func disconnect() { session.invalidateAndCancel() }

    func send(_ key: RemoteKey) async throws {
        guard let name = key.roku else { throw TVError.unsupported(key.title) }
        try await call("POST", "keypress/\(name)")
    }

    func sendText(_ text: String) async throws {
        for ch in text {
            try Task.checkCancellation()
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
