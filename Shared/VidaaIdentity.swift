import Foundation
import Security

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
