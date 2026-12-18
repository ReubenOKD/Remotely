import Foundation
import Network
import Security
import CryptoKit

// MARK: - Minimal protobuf

enum PB {
    enum Value { case varint(UInt64), bytes([UInt8]) }

    static func varint(_ value: UInt64) -> [UInt8] {
        var v = value
        var out = [UInt8]()
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        out.append(UInt8(v))
        return out
    }

    static func field(_ number: Int, varint v: UInt64) -> [UInt8] {
        varint(UInt64(number << 3)) + varint(v)
    }

    static func field(_ number: Int, bytes b: [UInt8]) -> [UInt8] {
        varint(UInt64(number << 3 | 2)) + varint(UInt64(b.count)) + b
    }

    static func field(_ number: Int, string s: String) -> [UInt8] {
        field(number, bytes: Array(s.utf8))
    }

    static func readVarint(_ data: [UInt8], _ pos: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while pos < data.count {
            let b = data[pos]
            pos += 1
            if shift == 63 && b > 1 { return nil }
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return result }
            shift += 7
            if shift > 63 { return nil }
        }
        return nil
    }

    /// Top-level fields of a message: field number -> values (repeated fields keep order).
    static func parse(_ data: [UInt8]) -> [Int: [Value]] {
        var out: [Int: [Value]] = [:]
        var pos = 0
        while pos < data.count {
            guard let tag = readVarint(data, &pos) else { break }
            let number = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                guard let v = readVarint(data, &pos) else { return out }
                out[number, default: []].append(.varint(v))
            case 2:
                guard let len = readVarint(data, &pos), len <= UInt64(data.count - pos) else { return out }
                out[number, default: []].append(.bytes(Array(data[pos..<pos + Int(len)])))
                pos += Int(len)
            case 1: pos += 8
            case 5: pos += 4
            default: return out
            }
        }
        return out
    }

    static func bytes(_ m: [Int: [Value]], _ n: Int) -> [UInt8]? {
        if case .bytes(let b)? = m[n]?.first { return b }
        return nil
    }

    static func int(_ m: [Int: [Value]], _ n: Int) -> UInt64? {
        if case .varint(let v)? = m[n]?.first { return v }
        return nil
    }
}

// MARK: - TLS + framing

/// TLS connection that presents our client certificate, accepts the TV's self-signed one,
/// and reads/writes varint-length-prefixed protobuf messages.
final class FramedConnection {
    private final class CertBox { var cert: SecCertificate? }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let certBox: CertBox
    private var buffer = [UInt8]()
    private let certLock = NSLock()
    private var _serverCert: SecCertificate?

    var serverCertificate: SecCertificate? {
        certLock.lock(); defer { certLock.unlock() }
        return _serverCert
    }

    init(host: String, port: UInt16) {
        let q = DispatchQueue(label: "atv.connection")
        let box = CertBox()
        let tls = NWProtocolTLS.Options()
        let opts = tls.securityProtocolOptions
        if let identity = ATVIdentity.identity, let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(opts, secIdentity)
        }
        sec_protocol_options_set_verify_block(opts, { metadata, _, complete in
            sec_protocol_metadata_access_peer_certificate_chain(metadata) { cert in
                if box.cert == nil { box.cert = sec_certificate_copy_ref(cert).takeRetainedValue() }
            }
            complete(true)
        }, q)
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        self.queue = q
        self.certBox = box
        self.connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
    }

    func open(timeout: TimeInterval = 8) async throws {
        guard ATVIdentity.identity != nil else { throw TVError.badResponse("unable to create a private pairing key in Keychain") }
        let gate = Gate<Void>()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: gate.succeed(())
            case .failed(let e): gate.fail(TVError.unreachable(e.localizedDescription))
            case .cancelled: gate.fail(TVError.unreachable("closed"))
            default: break
            }
        }
        connection.start(queue: queue)
        do {
            try await gate.wait(timeout: timeout)
        } catch {
            connection.cancel()
            if let e = error as? TVError { throw e }
            throw TVError.unreachable("connection")
        }
        certLock.withLock { _serverCert = certBox.cert }
    }

    func close() { connection.cancel() }

    func send(_ message: [UInt8]) {
        let framed = PB.varint(UInt64(message.count)) + message
        connection.send(content: Data(framed), completion: .contentProcessed { _ in })
    }

    func write(_ message: [UInt8]) async throws {
        let gate = Gate<Void>()
        let data = Data(PB.varint(UInt64(message.count)) + message)
        connection.send(content:data,completion:.contentProcessed { error in
            if let error { gate.fail(error) } else { gate.succeed(()) }
        })
        try await gate.wait(timeout:4)
    }

    /// Reads one complete message. `timeout == nil` waits forever (used by the long-lived reader).
    func readMessage(timeout: TimeInterval?) async throws -> [UInt8] {
        while true {
            var pos = 0
            let length = PB.readVarint(buffer, &pos)
            if (length ?? 0) > 1_048_576 || (length == nil && pos >= 4) {
                throw TVError.badResponse("invalid Android TV frame")
            }
            if let len = length, buffer.count >= pos + Int(len) {
                let msg = Array(buffer[pos..<pos + Int(len)])
                buffer.removeFirst(pos + Int(len))
                return msg
            }
            let gate = Gate<Data>()
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error { gate.fail(TVError.unreachable(error.localizedDescription)) }
                else if let data, !data.isEmpty { gate.succeed(data) }
                else { gate.fail(TVError.unreachable("closed")) }
            }
            buffer.append(contentsOf: try await gate.wait(timeout: timeout))
        }
    }
}

// MARK: - Certificates

enum ATVIdentity {
    static let identity = PairingIdentity.load()

    static var certificate: SecCertificate? {
        guard let id = identity else { return nil }
        var cert: SecCertificate?
        SecIdentityCopyCertificate(id, &cert)
        return cert
    }

    /// RSA modulus and exponent as minimal big-endian bytes (what the pairing hash needs).
    static func modulusAndExponent(of cert: SecCertificate) -> (n: [UInt8], e: [UInt8])? {
        guard let key = SecCertificateCopyKey(cert),
              let der = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        let b = [UInt8](der)
        // PKCS#1 RSAPublicKey: SEQUENCE { INTEGER n, INTEGER e }
        var pos = 0
        func readLen() -> Int? {
            guard pos < b.count else { return nil }
            let first = b[pos]; pos += 1
            if first < 0x80 { return Int(first) }
            let count = Int(first & 0x7F)
            guard count > 0, count <= 4, pos + count <= b.count else { return nil }
            var v = 0
            for _ in 0..<count { v = v << 8 | Int(b[pos]); pos += 1 }
            return v
        }
        func readInteger() -> [UInt8]? {
            guard pos < b.count, b[pos] == 0x02 else { return nil }
            pos += 1
            guard let len = readLen(), pos + len <= b.count else { return nil }
            var bytes = Array(b[pos..<pos + len])
            pos += len
            while bytes.first == 0 && bytes.count > 1 { bytes.removeFirst() }
            return bytes
        }
        guard pos < b.count, b[pos] == 0x30 else { return nil }
        pos += 1
        guard readLen() != nil, let n = readInteger(), let e = readInteger() else { return nil }
        return (n, e)
    }
}

// MARK: - Pairing (port 6467)

/// Two-step pairing: `start()` makes the TV show a 6-character code, `finish(code:)` completes it.
final class AndroidTVPairing {
    private let host: String
    private var conn: FramedConnection?

    init(host: String) { self.host = host }

    private func base() -> [UInt8] { PB.field(1, varint: 2) + PB.field(2, varint: 200) }

    private func expect(_ field: Int) async throws {
        guard let conn else { throw TVError.unreachable(host) }
        let raw = try await conn.readMessage(timeout: 10)
        let m = PB.parse(raw)
        if let status = PB.int(m, 2), status != 200 { throw TVError.pairingDenied }
        guard m[field] != nil else { throw TVError.badResponse("unexpected pairing message") }
    }

    func start() async throws {
        let c = FramedConnection(host: host, port: 6467)
        conn = c
        try await c.open()

        let request = PB.field(1, string: "atvremote") + PB.field(2, string: "Remotely")
        c.send(base() + PB.field(10, bytes: request))
        try await expect(11)

        let encoding = PB.field(1, varint: 3) + PB.field(2, varint: 6)   // hexadecimal, 6 symbols
        let options = PB.field(1, bytes: encoding) + PB.field(3, varint: 1)   // role: input
        c.send(base() + PB.field(20, bytes: options))
        try await expect(20)

        let configuration = PB.field(1, bytes: encoding) + PB.field(2, varint: 1)
        c.send(base() + PB.field(30, bytes: configuration))
        try await expect(31)
        // The TV now shows the code.
    }

    func finish(code: String) async throws {
        guard let conn else { throw TVError.unreachable(host) }
        let clean = code.trimmingCharacters(in: .whitespaces).uppercased()
        var codeBytes = [UInt8]()
        var idx = clean.startIndex
        while idx < clean.endIndex {
            guard let next = clean.index(idx, offsetBy: 2, limitedBy: clean.endIndex),
                  let b = UInt8(clean[idx..<next], radix: 16) else { throw TVError.pairingDenied }
            codeBytes.append(b)
            idx = next
        }
        guard codeBytes.count == 3 else { throw TVError.pairingDenied }

        guard let clientCert = ATVIdentity.certificate,
              let serverCert = conn.serverCertificate,
              let client = ATVIdentity.modulusAndExponent(of: clientCert),
              let server = ATVIdentity.modulusAndExponent(of: serverCert) else {
            throw TVError.badResponse("couldn't read certificates")
        }

        var hasher = SHA256()
        hasher.update(data: Data(client.n))
        hasher.update(data: Data(client.e))
        hasher.update(data: Data(server.n))
        hasher.update(data: Data(server.e))
        hasher.update(data: Data(codeBytes[1...]))
        let digest = Array(hasher.finalize())
        guard digest[0] == codeBytes[0] else { throw TVError.pairingDenied }

        conn.send(base() + PB.field(40, bytes: PB.field(1, bytes: digest)))
        try await expect(41)
        let d = TVDevice(name:"TV",brand:.androidTV,host:host)
        guard Vault.check(serverCert, for:d) else { throw TVError.pairingDenied }
        conn.close()
    }

    func cancel() { conn?.close() }
}

// MARK: - Remote (port 6466)

final class AndroidTVClient: TVClient {
    let device: TVDevice
    private var conn: FramedConnection?
    private var readerTask: Task<Void, Never>?
    private let stateLock = NSLock()
    private var features: UInt64 = 622
    private var imeCounter = 0
    private var fieldCounter = 0
    private var hasTextField = false

    init(device: TVDevice) { self.device = device }

    func connect() async throws {
        let c = FramedConnection(host: device.host, port: 6466)
        conn = c
        try await c.open()
        guard let cert = c.serverCertificate, Vault.check(cert, for: device) else { c.close(); throw TVError.pairingDenied }

        let ready = Gate<Void>()
        readerTask = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let raw = try await c.readMessage(timeout: nil)
                    self?.handle(PB.parse(raw), connection: c, ready: ready)
                }
            } catch {
                c.close()
                ready.fail(TVError.pairingDenied)
            }
        }
        do { _ = try await ready.wait(timeout: 10) } catch {
            disconnect()
            // A TV that hasn't paired with us closes the socket right away.
            throw TVError.pairingDenied
        }
    }

    func disconnect() {
        readerTask?.cancel()
        readerTask = nil
        conn?.close()
        conn = nil
    }

    private func handle(_ m: [Int: [PB.Value]], connection c: FramedConnection, ready: Gate<Void>) {
        if let cfg = PB.bytes(m, 1) {
            features = (PB.int(PB.parse(cfg), 1) ?? 622) & 622
            let info = PB.field(3, varint: 1) + PB.field(4, string: "1") + PB.field(5, string: "atvremote") + PB.field(6, string: "1.0.0")
            c.send(PB.field(1, bytes: PB.field(1, varint: features) + PB.field(2, bytes: info)))
        } else if m[2] != nil {
            c.send(PB.field(2, bytes: PB.field(1, varint: features)))
        } else if m[40] != nil {
            ready.succeed(())
        } else if let ping = PB.bytes(m, 8) {
            let val = PB.int(PB.parse(ping), 1) ?? 0
            c.send(PB.field(9, bytes: PB.field(1, varint: val)))
        } else if let inject = PB.bytes(m, 20) {
            // Text field focus info: needed to type text.
            let p = PB.parse(inject)
            let appInfo = PB.bytes(p, 1).map(PB.parse) ?? [:]
            let field = PB.bytes(p, 2).map(PB.parse) ?? [:]
            setIME(counter: Int(clamping: PB.int(appInfo, 1) ?? 0), field: Int(clamping: PB.int(field, 1) ?? 0))
        } else if let show = PB.bytes(m, 22) {
            let status = PB.bytes(PB.parse(show), 2).map(PB.parse) ?? [:]
            setIME(counter: nil, field: Int(clamping: PB.int(status, 1) ?? 0))
        } else if let edit = PB.bytes(m, 21) {
            let batch = PB.parse(edit)
            let current = imeState()
            setIME(counter: current.0 == 0 ? Int(clamping: PB.int(batch,1) ?? 0) : nil,
                   field: current.1 == 0 ? Int(clamping: PB.int(batch,2) ?? 0) : current.1)
        } else if m[3] != nil {
            ready.fail(TVError.pairingDenied)
        }
    }

    private func setIME(counter: Int?, field: Int) {
        stateLock.lock()
        if let counter, counter != 0 { imeCounter = counter }
        if field != 0 { fieldCounter = field }
        hasTextField = true
        stateLock.unlock()
    }

    private func imeState() -> (Int, Int, Bool) {
        stateLock.lock(); defer { stateLock.unlock() }
        return (imeCounter, fieldCounter, hasTextField)
    }

    private func transmit(_ message: [UInt8]) async throws {
        guard let conn else { throw TVError.unreachable(device.host) }
        try await conn.write(message)
    }

    private func sendKey(_ code: Int) async throws {
        let inject = PB.field(1, varint: UInt64(code)) + PB.field(2, varint: 3)   // SHORT press
        try await transmit(PB.field(10, bytes: inject))
    }

    // MARK: TVClient

    func send(_ key: RemoteKey) async throws { try await sendKey(key.android) }

    func sendText(_ text: String) async throws {
        let (counter, field, active) = imeState()
        if active {
            let status = PB.field(1, varint: UInt64(text.utf16.count)) + PB.field(2, varint: UInt64(text.utf16.count)) + PB.field(3, string: text)
            let edit = PB.field(1, varint: 1) + PB.field(2, bytes: status)
            let batch = PB.field(1, varint: UInt64(counter)) + PB.field(2, varint: UInt64(field)) + PB.field(3, bytes: edit)
            try await transmit(PB.field(21, bytes: batch))
            return
        }
        // No text field reported: fall back to pressing letter keys.
        guard text.lowercased().allSatisfy({Self.keyCode(for:$0) != nil}) else { throw TVError.unsupported("These characters without a focused TV keyboard") }
        for ch in text.lowercased() {
            if let code = Self.keyCode(for: ch) {
                try await sendKey(code)
                try await Task.sleep(nanoseconds: 60_000_000)
            }
        }
    }

    func togglePlayback() async throws { try await sendKey(85) }
    func search() async throws { try await sendKey(84) }
    func backspace() async throws { try await sendKey(67) }

    private static func keyCode(for ch: Character) -> Int? {
        if let a = ch.asciiValue {
            if a >= 97 && a <= 122 { return 29 + Int(a - 97) }
            if a >= 48 && a <= 57 { return 7 + Int(a - 48) }
        }
        switch ch {
        case " ": return 62
        case ".": return 56
        case ",": return 55
        case "-": return 69
        case "/": return 76
        case "'": return 75
        case "@": return 77
        case "\n": return 66
        default: return nil
        }
    }

    /// Android TV can't list installed apps over this protocol, so offer common ones plus custom links.
    func apps() async throws -> [TVApp] {
        [
            TVApp(id: "https://www.youtube.com", name: "YouTube"),
            TVApp(id: "https://www.netflix.com/title", name: "Netflix"),
            TVApp(id: "https://app.primevideo.com", name: "Prime Video"),
            TVApp(id: "https://www.disneyplus.com", name: "Disney+"),
            TVApp(id: "market://launch?id=com.apple.atve.androidtv.appletv", name: "Apple TV"),
            TVApp(id: "market://launch?id=com.spotify.tv.android", name: "Spotify"),
            TVApp(id: "market://launch?id=com.plexapp.android", name: "Plex"),
            TVApp(id: "market://launch?id=com.google.android.youtube.tvmusic", name: "YouTube Music"),
        ]
    }

    func launch(_ app: TVApp) async throws {
        try await transmit(PB.field(90, bytes: PB.field(1, string: app.id)))
    }
}
