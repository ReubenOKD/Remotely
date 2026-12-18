import Foundation
import Network
import CryptoKit

// Hisense VIDAA remote protocol: MQTT 3.1.1 on port 36669, usually over TLS.
// Modern TVs show a four digit code on screen the first time; after pairing the
// TV hands out an access token that is used as the MQTT password.
// The credential scheme follows the open-source "vidaa-control" library.

enum VidaaCrypto {
    enum Method: String, CaseIterable { case modern, middle, legacy }
    struct Creds { let clientID: String; let username: String; let password: String }

    private static let pattern = "38D65DC30F45109A369A86FCE866A85B"
    private static let modernSuffix = "h!i@s#$v%i^d&a*a"
    private static let legacySuffix = "h*i&s%e!r^v0i1c9"
    private static let xorConstant: UInt64 = 0x5698_1477_2b03_a968

    static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02X", $0) }.joined()
    }

    static func randomUUID() -> String {
        (0..<6).map { _ in String(format: "%02X", UInt8.random(in: 0...255)) }.joined(separator: ":")
    }

    static func method(forProtocol version: Int?) -> Method {
        guard let version else { return .modern }
        return version >= 3290 ? .modern : (version >= 3000 ? .middle : .legacy)
    }

    static func creds(uuid: String, method: Method, timestamp: UInt64 = UInt64(Date().timeIntervalSince1970)) -> Creds {
        let brand = "his"
        let race = String(md5("\(pattern)$\(uuid)").prefix(6))
        let clientID = "\(uuid)$\(brand)$\(race)_vidaacommon_001"
        let stamp = method == .legacy ? timestamp : (timestamp ^ xorConstant)
        let username = "\(brand)$\(stamp)"
        let remainder = String(timestamp).compactMap { $0.wholeNumberValue }.reduce(0, +) % 10
        let suffix = method == .modern ? modernSuffix : legacySuffix
        let value = String(md5("\(brand)\(remainder)\(suffix)").prefix(6))
        let password = md5("\(timestamp)$\(value)")
        return Creds(clientID: clientID, username: username, password: password)
    }

    /// Reads the TV's transport protocol version from its UPnP description.
    static func detectProtocol(host: String) async -> Int? {
        guard let url = URL(string: "http://\(host):38400/MediaServer/rendererdevicedesc.xml") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let text = String(data: data, encoding: .utf8),
              let range = text.range(of: #"transport_protocol[=:>]\s*\d+"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return Int(text[range].filter { $0.isNumber })
    }
}

/// Saved pairing, stored in the Keychain as the device token.
struct VidaaToken: Codable {
    var client: String
    var user: String
    var access: String
    var refresh: String?
    var tls: Bool
    var legacy: Bool?
    static func decode(_ text: String?) -> VidaaToken? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(VidaaToken.self, from: data)
    }
    var encoded: String { String(decoding: (try? JSONEncoder().encode(self)) ?? Data(), as: UTF8.self) }
}

enum MQTT {
    static func string(_ text: String) throws -> [UInt8] {
        let bytes = Array(text.utf8)
        guard bytes.count <= 65_535 else { throw TVError.badResponse("MQTT field too long") }
        return [UInt8(bytes.count >> 8), UInt8(bytes.count & 255)] + bytes
    }
    static func packet(_ type: UInt8, _ payload: [UInt8]) -> Data {
        Data([type] + PB.varint(UInt64(payload.count)) + payload)
    }
    static func connect(id: String, user: String, password: String) throws -> Data {
        var b = try string("MQTT") + [4, 0xC2, 0, 60]
        b += try string(id) + string(user) + string(password)
        return packet(0x10, b)
    }
    static func subscribe(_ topic: String, id: UInt16) throws -> Data {
        packet(0x82, [UInt8(id >> 8), UInt8(id & 255)] + (try string(topic)) + [0])
    }
    static func publish(_ topic: String, _ payload: String) throws -> Data {
        packet(0x30, (try string(topic)) + Array(payload.utf8))
    }
    static func unpack(_ bytes: inout [UInt8]) throws -> (UInt8, [UInt8])? {
        guard let type = bytes.first else { return nil }
        var i = 1
        guard let len = PB.readVarint(bytes, &i) else {
            if i > 4 { throw TVError.badResponse("invalid MQTT header") }
            return nil
        }
        guard len <= 1_048_576, i <= 5 else { throw TVError.badResponse("MQTT packet too large") }
        let end = i + Int(len)
        guard bytes.count >= end else { return nil }
        let body = Array(bytes[i..<end])
        bytes.removeFirst(end)
        return (type, body)
    }
}

/// One MQTT connection to a VIDAA TV.
final class VidaaLink: @unchecked Sendable {
    private let conn: NWConnection
    private let lock = NSLock()
    private var buffer = [UInt8]()
    private var inbox: [(String, Data)] = []
    private var waiter: Gate<Void>?
    private var closedError: Error?
    private var ping: Task<Void, Never>?
    private var nextID: UInt16 = 1

    init(device: TVDevice, tls: Bool) {
        let params: NWParameters
        if tls {
            let options = NWProtocolTLS.Options()
            sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, trust, done in
                let ref = sec_trust_copy_ref(trust).takeRetainedValue()
                let cert = (SecTrustCopyCertificateChain(ref) as? [SecCertificate])?.first
                done(cert.map { Vault.check($0, for: device) } ?? false)
            }, .global())
            // Newer TVs demand the VIDAA app's client certificate (mutual TLS).
            if let identity = VidaaIdentity.identity(), let local = sec_identity_create(identity) {
                sec_protocol_options_set_local_identity(options.securityProtocolOptions, local)
            }
            let tcp = NWProtocolTCP.Options()
            tcp.connectionTimeout = 6
            params = NWParameters(tls: options, tcp: tcp)
        } else {
            params = .tcp
        }
        conn = NWConnection(host: NWEndpoint.Host(device.host), port: 36669, using: params)
    }

    func open(id: String, user: String, password: String, timeout: TimeInterval = 5) async throws {
        let ready = Gate<Void>()
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: ready.succeed(())
            case .failed(let e): ready.fail(e); self?.close(e)
            case .waiting(let e): ready.fail(e)
            case .cancelled: ready.fail(CancellationError())
            default: break
            }
        }
        conn.start(queue: .global())
        try await ready.wait(timeout: timeout)
        pump()
        try await write(MQTT.connect(id: id, user: user, password: password))
        let (topic, body) = try await take(timeout: timeout) { $0 == "$connack" }
        guard topic == "$connack", body.count >= 2, body[1] == 0 else { throw TVError.pairingDenied }
        ping = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                try? await self?.write(Data([0xC0, 0]))
            }
        }
    }

    func subscribe(_ topics: [String]) async throws {
        for topic in topics {
            try await write(MQTT.subscribe(topic, id: takeID()))
        }
    }

    func publish(_ topic: String, _ payload: String = "") async throws {
        try await write(MQTT.publish(topic, payload))
    }

    private func takeID() -> UInt16 {
        lock.lock(); defer { lock.unlock() }
        let id = nextID; nextID &+= 1
        return id
    }

    func close(_ error: Error = TVError.unreachable("connection closed")) {
        ping?.cancel()
        lock.lock()
        if closedError == nil { closedError = error }
        let w = waiter; waiter = nil
        lock.unlock()
        conn.cancel()
        w?.succeed(())
    }

    private func write(_ data: Data) async throws {
        let gate = Gate<Void>()
        conn.send(content: data, completion: .contentProcessed { e in
            if let e { gate.fail(e) } else { gate.succeed(()) }
        })
        try await gate.wait(timeout: 5)
    }

    private func pump() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.ingest(data) }
            if let error { self.close(error); return }
            if done { self.close(); return }
            self.pump()
        }
    }

    private func ingest(_ data: Data) {
        lock.lock()
        buffer += data
        do {
            while let (type, body) = try MQTT.unpack(&buffer) {
                switch type >> 4 {
                case 2: inbox.append(("$connack", Data(body)))
                case 3:
                    guard body.count >= 2 else { continue }
                    let len = Int(body[0]) << 8 | Int(body[1])
                    guard body.count >= 2 + len else { continue }
                    let topic = String(decoding: body[2..<(2 + len)], as: UTF8.self)
                    let skip = (type >> 1) & 3 > 0 ? 2 : 0
                    inbox.append((topic, Data(body.dropFirst(2 + len + skip))))
                default: break
                }
            }
        } catch {
            closedError = error
        }
        if inbox.count > 300 { inbox.removeFirst(inbox.count - 300) }
        let w = waiter; waiter = nil
        lock.unlock()
        w?.succeed(())
    }

    /// Waits for the first queued message whose topic matches.
    func take(timeout: TimeInterval, _ match: (String) -> Bool) async throws -> (String, Data) {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            switch poll(match) {
            case .found(let item): return item
            case .failed(let e): throw e
            case .wait(let gate):
                let left = deadline.timeIntervalSinceNow
                if left <= 0 { throw TVError.timeout }
                try await gate.wait(timeout: left)
            }
        }
    }

    private enum Poll { case found((String, Data)), failed(Error), wait(Gate<Void>) }
    private func poll(_ match: (String) -> Bool) -> Poll {
        lock.lock(); defer { lock.unlock() }
        if let i = inbox.firstIndex(where: { match($0.0) }) { return .found(inbox.remove(at: i)) }
        if let e = closedError { return .failed(e) }
        let gate = Gate<Void>()
        waiter = gate
        return .wait(gate)
    }
}

enum VidaaTopic {
    static func tv(_ service: String, _ id: String, _ path: String) -> String { "/remoteapp/tv/\(service)/\(id)/\(path)" }
    static func mobile(_ id: String) -> [String] {
        ["/remoteapp/mobile/\(id)/ui_service/data/applist",
         "/remoteapp/mobile/\(id)/ui_service/data/authentication",
         "/remoteapp/mobile/\(id)/ui_service/data/authenticationcode",
         "/remoteapp/mobile/\(id)/platform_service/data/tokenissuance",
         "/remoteapp/mobile/broadcast/ui_service/state"]
    }
    static func json(_ object: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data(), as: UTF8.self)
    }
}

/// Shows the four digit code on the TV, then trades it for an access token.
final class VidaaPairing: PINSession {
    private let device: TVDevice
    private var link: VidaaLink?
    private var token: VidaaToken?
    private var legacy = false
    init(_ device: TVDevice) { self.device = device }
    static let needsCertificate = TVError.needsSetup(
        "This TV needs the VIDAA certificate, which Remotely downloads automatically. Check the iPhone is online and tap Get another code, or tap Import certificate.")

    /// VIDAA replies are JSON, sometimes wrapped in a JSON string.
    static func object(_ data: Data) -> JSON? {
        let any = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        if let text = any as? String, let inner = text.data(using: .utf8) { return object(inner) }
        return any as? JSON
    }

    func start() async throws {
        Vault.clear("tls-" + device.id)
        let uuid = VidaaCrypto.randomUUID()
        // Newer TVs need the VIDAA client certificate; fetch it automatically the first time.
        if VidaaIdentity.identity() == nil { try? await VidaaIdentity.fetch() }
        let hasIdentity = VidaaIdentity.identity() != nil
        let detected = await VidaaCrypto.detectProtocol(host: device.host)
        let first = VidaaCrypto.method(forProtocol: detected)
        let methods = [first] + VidaaCrypto.Method.allCases.filter { $0 != first }
        var last: Error = TVError.unreachable("no answer on port 36669")
        for method in (detected == nil ? methods : [first]) {
            let creds = VidaaCrypto.creds(uuid: uuid, method: method)
            let candidate = VidaaLink(device: device, tls: true)
            do {
                try await candidate.open(id: creds.clientID, user: creds.username, password: creds.password)
                try await candidate.subscribe(VidaaTopic.mobile(creds.clientID))
                try await candidate.publish(VidaaTopic.tv("ui_service", creds.clientID, "actions/vidaa_app_connect"),
                                            VidaaTopic.json(["app_version": 2, "connect_result": 0, "device_type": "Mobile App"]))
                link = candidate
                token = VidaaToken(client: creds.clientID, user: creds.username, access: "", refresh: nil, tls: true)
                return
            } catch { candidate.close(); last = error }
        }
        // Older TVs: unencrypted MQTT with fixed credentials and no code.
        let plain = VidaaLink(device: device, tls: false)
        do {
            try await plain.open(id: "remotely-\(uuid)", user: "hisenseservice", password: "multimqttservice")
            plain.close()
            legacy = true
            return
        } catch { plain.close() }
        if !hasIdentity { throw VidaaPairing.needsCertificate }
        throw last
    }

    func confirm(_ code: String) async throws -> String {
        if legacy {
            return VidaaToken(client: "remotely-\(device.host)", user: "hisenseservice", access: "multimqttservice",
                              refresh: nil, tls: false, legacy: true).encoded
        }
        guard let link, var saved = token, let pin = Int(code) else { throw TVError.pairingDenied }
        let id = saved.client
        try await link.publish(VidaaTopic.tv("ui_service", id, "actions/authenticationcode"), VidaaTopic.json(["authNum": pin]))
        // Skip notices such as {"statetype":"authenticationcode"}; wait for the PIN result.
        let deadline = Date().addingTimeInterval(10)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw TVError.timeout }
            let (_, reply) = try await link.take(timeout: left) {
                $0.hasSuffix("/data/authentication") || $0.hasSuffix("/data/authenticationcode")
            }
            guard let result = Self.object(reply)?["result"] else { continue }
            guard (result as? Int) == 1 || (result as? String) == "1" else { throw TVError.pairingDenied }
            break
        }
        try await link.publish(VidaaTopic.tv("platform_service", id, "data/gettoken"), VidaaTopic.json(["refreshtoken": ""]))
        try? await link.publish(VidaaTopic.tv("ui_service", id, "actions/authenticationcodeclose"), "")
        let (_, tokenReply) = try await link.take(timeout: 10) { $0.contains("tokenissuance") }
        guard let object = Self.object(tokenReply),
              let access = object["accesstoken"] as? String, !access.isEmpty else { throw TVError.pairingDenied }
        saved.access = access
        saved.refresh = object["refreshtoken"] as? String
        link.close()
        self.link = nil
        return saved.encoded
    }

    func cancel() { link?.close(); link = nil }
}

final class VidaaClient: TVClient {
    let device: TVDevice
    private var link: VidaaLink?
    private var saved: VidaaToken?
    init(device: TVDevice) { self.device = device }

    private var id: String { saved?.client ?? "" }

    func connect() async throws {
        guard var token = VidaaToken.decode(device.token) else { throw TVError.pairingDenied }
        saved = token
        let candidate = VidaaLink(device: device, tls: token.tls)
        do {
            try await candidate.open(id: token.client, user: token.user, password: token.access)
        } catch TVError.pairingDenied {
            // Access token expired: reconnect with the refresh token and swap it for a new one.
            candidate.close()
            guard let refresh = token.refresh, !refresh.isEmpty else { throw TVError.pairingDenied }
            let second = VidaaLink(device: device, tls: token.tls)
            try await second.open(id: token.client, user: token.user, password: refresh)
            try await second.subscribe(VidaaTopic.mobile(token.client))
            try await second.publish(VidaaTopic.tv("platform_service", token.client, "data/gettoken"),
                                     VidaaTopic.json(["refreshtoken": refresh]))
            let (_, reply) = try await second.take(timeout: 8) { $0.contains("tokenissuance") }
            guard let object = VidaaPairing.object(reply),
                  let access = object["accesstoken"] as? String, !access.isEmpty else { second.close(); throw TVError.pairingDenied }
            token.access = access
            token.refresh = (object["refreshtoken"] as? String) ?? refresh
            DeviceStore.saveToken(token.encoded, for: device)
            saved = token
            link = second
            return
        }
        try await candidate.subscribe(VidaaTopic.mobile(token.client))
        link = candidate
    }

    func disconnect() { link?.close(); link = nil }

    func send(_ key: RemoteKey) async throws {
        guard let link else { throw TVError.unreachable("not connected") }
        let name = key == .fastForward ? "KEY_FORWARDS" : key.vidaa
        try await link.publish(VidaaTopic.tv("remote_service", id, "actions/sendkey"), name)
    }

    func apps() async throws -> [TVApp] {
        guard let link else { return [] }
        try await link.publish(VidaaTopic.tv("ui_service", id, "actions/applist"), "")
        let (_, reply) = try await link.take(timeout: 6) { $0.hasSuffix("/data/applist") }
        let object = try? JSONSerialization.jsonObject(with: reply)
        let list = (object as? [JSON]) ?? ((object as? JSON)?["applist"] as? [JSON]) ?? []
        return list.compactMap { row in
            guard let title = row["name"] as? String else { return nil }
            let slim: JSON = ["appId": row["appId"] ?? "", "name": title, "url": row["url"] ?? ""]
            return TVApp(id: VidaaTopic.json(slim), name: title)
        }
    }

    func launch(_ app: TVApp) async throws {
        guard let link else { throw TVError.unreachable("not connected") }
        try await link.publish(VidaaTopic.tv("ui_service", id, "actions/launchapp"), app.id)
    }
}
