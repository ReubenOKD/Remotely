import Foundation
import Security
import CryptoKit
import Compression

/// Newer Hisense VIDAA TVs (e.g. U6K, transport protocol 3290+) refuse the MQTT TLS
/// handshake unless the phone presents the VIDAA app's client certificate
/// ("tlsv13 alert certificate required"). The certificate is never stored in this repo:
/// it is imported once from a PEM file (certificate + private key), or added at build
/// time as Resources/vidaa_client.pem, and then kept in the shared Keychain.
enum VidaaIdentity {
    static let label = "Remotely VIDAA client"
    private static let tag = Data("com.reuben.remotely.vidaa.key".utf8)

    enum Failure: LocalizedError {
        case noCertificate, noKey, badKey, mismatch, keychain(OSStatus)
        var errorDescription: String? {
            switch self {
            case .noCertificate: return "No certificate found. Pick the .pem certificate file."
            case .noKey: return "No private key found. Pick the .key file as well."
            case .badKey: return "The private key could not be read."
            case .mismatch: return "The certificate and key do not belong together."
            case .keychain(let s): return "Keychain error \(s)."
            }
        }
    }

    private static func scoped(_ q: [String: Any]) -> [String: Any] {
        var q = q
        #if os(iOS)
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: DeviceStore.groupID) != nil {
            q[kSecAttrAccessGroup as String] = DeviceStore.groupID
        }
        #endif
        return q
    }

    static var installed: Bool { lookup() != nil }

    /// The client identity, installing a bundled PEM on first use if one was built in.
    static func identity() -> SecIdentity? {
        if let id = lookup() { return id }
        for bundle in [Bundle.main, Bundle(for: Marker.self)] {
            if let url = bundle.url(forResource: "vidaa_client", withExtension: "pem"),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                try? install(pem: text)
                if let id = lookup() { return id }
            }
        }
        return nil
    }
    private final class Marker {}

    private static func lookup() -> SecIdentity? {
        let q = scoped([kSecClass as String: kSecClassIdentity,
                        kSecAttrLabel as String: label,
                        kSecReturnRef as String: true,
                        kSecMatchLimit as String: kSecMatchLimitOne])
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let out,
              CFGetTypeID(out) == SecIdentityGetTypeID() else { return nil }
        return (out as! SecIdentity)
    }

    static func remove() {
        SecItemDelete(scoped([kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: label]) as CFDictionary)
        SecItemDelete(scoped([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: tag]) as CFDictionary)
    }

    // The same certificate every VIDAA remote app ships. Rather than keep it in this
    // public repo, it is taken from the published vidaa-control 1.1.0 wheel on PyPI,
    // and only if the download matches this exact SHA-256.
    static let wheelURL = URL(string: "https://files.pythonhosted.org/packages/65/e6/1e550b27425fc031ddc089fd61b7f8e70a4bc61c1f2876efd551e2213efe/vidaa_control-1.1.0-py3-none-any.whl")!
    static let wheelSHA256 = "4b54659e400a6509965bc928519750efa8849683d7c0d1f4d9b291a22a11c1e1"

    /// Downloads the wheel once, verifies it and installs the certificate. No user step.
    static func fetch() async throws {
        var request = URLRequest(url: wheelURL)
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw TVError.badResponse("certificate download failed") }
        try install(wheel: data)
    }

    static func install(wheel data: Data) throws {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == wheelSHA256 else { throw TVError.badResponse("certificate package did not match") }
        guard let key = unzip(data, "vidaa/certs/vidaa_client.key"),
              let cert = unzip(data, "vidaa/certs/vidaa_client.pem") else { throw Failure.noCertificate }
        try install(pem: String(decoding: key, as: UTF8.self) + "\n" + String(decoding: cert, as: UTF8.self))
    }

    /// Minimal zip reader: finds one entry through the central directory (stored or deflate).
    static func unzip(_ zip: Data, _ name: String) -> Data? {
        let b = [UInt8](zip)
        func u16(_ i: Int) -> Int { i + 2 <= b.count ? Int(b[i]) | Int(b[i + 1]) << 8 : 0 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard b.count > 22 else { return nil }
        var eocd = b.count - 22
        while eocd >= max(0, b.count - 65_557) && u32(eocd) != 0x0605_4b50 { eocd -= 1 }
        guard eocd >= 0, u32(eocd) == 0x0605_4b50 else { return nil }
        var p = u32(eocd + 16)
        for _ in 0..<u16(eocd + 10) {
            guard p + 46 <= b.count, u32(p) == 0x0201_4b50 else { return nil }
            let method = u16(p + 10), packed = u32(p + 20), size = u32(p + 24)
            let n = u16(p + 28), extra = u16(p + 30), comment = u16(p + 32), local = u32(p + 42)
            guard p + 46 + n <= b.count else { return nil }
            if String(decoding: b[(p + 46)..<(p + 46 + n)], as: UTF8.self) == name {
                guard local + 30 <= b.count, u32(local) == 0x0403_4b50 else { return nil }
                let start = local + 30 + u16(local + 26) + u16(local + 28)
                guard start + packed <= b.count, size <= 1_000_000 else { return nil }
                let body = Array(b[start..<(start + packed)])
                if method == 0 { return Data(body) }
                guard method == 8 else { return nil }
                var out = [UInt8](repeating: 0, count: size)
                let written = compression_decode_buffer(&out, size, body, body.count, nil, COMPRESSION_ZLIB)
                return written == size ? Data(out) : nil
            }
            p += 46 + n + extra + comment
        }
        return nil
    }

    /// Accepts the text of the certificate and key files (either order, one or two files).
    static func install(pem: String) throws {
        let (certData, keyData) = try parse(pem)
        guard let cert = SecCertificateCreateWithData(nil, certData as CFData) else { throw Failure.noCertificate }
        let attrs: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                    kSecAttrKeyClass as String: kSecAttrKeyClassPrivate]
        guard let key = SecKeyCreateWithData(keyData as CFData, attrs as CFDictionary, nil) else { throw Failure.badKey }
        guard let certPub = SecCertificateCopyKey(cert).flatMap({ SecKeyCopyExternalRepresentation($0, nil) as Data? }),
              let keyPub = SecKeyCopyPublicKey(key).flatMap({ SecKeyCopyExternalRepresentation($0, nil) as Data? }),
              certPub == keyPub else { throw Failure.mismatch }
        remove()
        var s = SecItemAdd(scoped([kSecClass as String: kSecClassCertificate,
                                   kSecValueRef as String: cert,
                                   kSecAttrLabel as String: label]) as CFDictionary, nil)
        guard s == errSecSuccess || s == errSecDuplicateItem else { throw Failure.keychain(s) }
        s = SecItemAdd(scoped([kSecClass as String: kSecClassKey,
                               kSecValueRef as String: key,
                               kSecAttrLabel as String: label,
                               kSecAttrApplicationTag as String: tag,
                               kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]) as CFDictionary, nil)
        guard s == errSecSuccess || s == errSecDuplicateItem else { throw Failure.keychain(s) }
        guard lookup() != nil else { throw Failure.keychain(errSecItemNotFound) }
    }

    /// Returns (certificate DER, PKCS#1 RSA private key DER).
    static func parse(_ pem: String) throws -> (Data, Data) {
        var cert: Data?, key: Data?
        let pattern = #"-----BEGIN ([A-Z ]+)-----([A-Za-z0-9+/=\s]+)-----END \1-----"#
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = pem as NSString
        for m in regex.matches(in: pem, range: NSRange(location: 0, length: ns.length)) {
            let kind = ns.substring(with: m.range(at: 1))
            let body = ns.substring(with: m.range(at: 2)).filter { !$0.isWhitespace }
            guard let der = Data(base64Encoded: body) else { continue }
            switch kind {
            case "CERTIFICATE": if cert == nil { cert = der }
            case "RSA PRIVATE KEY": key = der
            case "PRIVATE KEY": key = pkcs1(fromPKCS8: [UInt8](der))
            default: break
            }
        }
        guard let cert else { throw Failure.noCertificate }
        guard let key else { throw Failure.noKey }
        return (cert, key)
    }

    /// PrivateKeyInfo ::= SEQUENCE { version INTEGER, algorithm SEQUENCE, privateKey OCTET STRING }
    static func pkcs1(fromPKCS8 d: [UInt8]) -> Data? {
        var i = 0
        func header() -> (UInt8, Int)? {
            guard i + 2 <= d.count else { return nil }
            let tag = d[i]; var len = Int(d[i + 1]); i += 2
            if len & 0x80 != 0 {
                let n = len & 0x7F
                guard n >= 1, n <= 4, i + n <= d.count else { return nil }
                len = 0
                for _ in 0..<n { len = len << 8 | Int(d[i]); i += 1 }
            }
            return (tag, len)
        }
        guard let (t0, _) = header(), t0 == 0x30 else { return nil }
        guard let (t1, l1) = header(), t1 == 0x02 else { return nil }
        i += l1
        guard let (t2, l2) = header(), t2 == 0x30 else { return nil }
        i += l2
        guard let (t3, l3) = header(), t3 == 0x04, i + l3 <= d.count else { return nil }
        return Data(d[i..<(i + l3)])
    }
}
