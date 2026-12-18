import Foundation
import Security
import CryptoKit

enum TVBrand: String, Codable, CaseIterable, Identifiable {
    case samsung, lg, roku, androidTV, fireTV, vizio, sony, philips, vidaa, panasonic, kodi, renderer, assistant
    var id: String { rawValue }
    var title: String {
        switch self {
        case .samsung: return "Samsung · Tizen"
        case .lg: return "LG · webOS"
        case .roku: return "Roku / Roku TV"
        case .androidTV: return "Android / Google TV"
        case .fireTV: return "Amazon Fire TV"
        case .vizio: return "Vizio · SmartCast"
        case .sony: return "Sony · BRAVIA IP"
        case .philips: return "Philips · jointSPACE"
        case .vidaa: return "Hisense · VIDAA"
        case .panasonic: return "Panasonic · VIERA"
        case .kodi: return "Kodi · media centre"
        case .renderer: return "DLNA · media controls"
        case .assistant: return "Home Assistant · VIDAA & more"
        }
    }
    var guide: String {
        switch self {
        case .samsung: return "Turn on IP Remote and approve Remotely on the TV. If access was denied, remove the old entry in Device Connection Manager."
        case .lg: return "Enable LG Connect Apps or Mobile TV On, then accept the pairing request on the TV."
        case .roku: return "On the Roku, go to Settings › System › Advanced system settings › Control by mobile apps and enable network access. Sticks may lack volume and power."
        case .androidTV: return "For Google TV and Android TV, including Hisense, Sony, TCL and Philips. Update Android TV Remote Service, then enter the six characters shown on your TV."
        case .fireTV: return "Wake the Fire TV with its physical remote first. Enter the four digits shown on screen. Fire TV sticks may need a separate TV remote for sound and power."
        case .vizio: return "Turn the TV on and enter the four digits shown by SmartCast. Enable Quick Start for standby control."
        case .sony: return "In BRAVIA IP Control choose Pre-Shared Key authentication and enter the same key here. For Sony Google TV you can also use Android / Google TV."
        case .philips: return "For TVs offering the local jointSPACE HTTP API on port 1925. For paired Android models choose Android / Google TV instead."
        case .vidaa: return "For Hisense TVs running VIDAA. Turn the TV on, tap Pair and type the four digit code it shows. Older sets with no code connect straight away."
        case .panasonic: return "For Panasonic VIERA TVs from about 2011 to 2017. On the TV open Menu › Network › TV Remote App Settings and turn on TV Remote and Powered On by Apps. Newer PIN-encrypted models are not supported yet."
        case .kodi: return "Kodi on any device. In Kodi go to Settings › Services › Control and allow remote control via HTTP (port 8080), then enter that device's IP address."
        case .renderer: return "For compatible Hisense VIDAA and other DLNA TVs. Enable content sharing or media renderer. Offers playback and audio where exposed. For navigation on VIDAA use an existing Home Assistant integration."
        case .assistant: return "Enter the local Home Assistant server address and an existing remote entity, such as remote.lounge. For Hisense VIDAA first pair the TV in Home Assistant. Use a dedicated access token. HTTPS requires a trusted server certificate."
        }
    }
    var needsPIN: Bool { [.androidTV, .fireTV, .vizio, .vidaa].contains(self) }
    var keyboard: Bool { [.lg, .roku, .androidTV, .samsung, .vizio, .fireTV, .kodi].contains(self) }
    func supports(_ key: RemoteKey) -> Bool {
        switch self {
        case .roku: return key.roku != nil
        case .fireTV: return key.fire != nil || [.play,.pause,.fastForward,.rewind].contains(key)
        case .vizio: return key.vizio != nil || key.digit != nil
        case .renderer: return [.play,.pause,.volumeUp,.volumeDown,.mute].contains(key)
        case .philips: return key.philips != nil
        case .kodi: return [.up,.down,.left,.right,.ok,.back,.home,.menu,.info,.volumeUp,.volumeDown,.mute,.play,.pause,.rewind,.fastForward,.exit,.power].contains(key)
        default: return true
        }
    }
}

struct TVDevice: Codable, Identifiable, Hashable {
    var name: String
    var brand: TVBrand
    var host: String
    var token: String?
    var mac: String?
    var port: Int?
    var entity: String?
    var secure: Bool?
    var id: String { "\(brand.rawValue)-\(host)" + (entity.map { "-\($0)" } ?? "") }
    var authorised: Bool { !(token ?? "").isEmpty }
}

enum LocalAddress {
    static func valid(_ address: String) -> Bool {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { UInt8($0) }
        guard octets.count == 4, octets.map(String.init).joined(separator: ".") == address else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168) || (octets[0] == 169 && octets[1] == 254)
    }

    static func mac(_ raw: String) -> String? {
        let s = raw.uppercased().filter { $0 != ":" && $0 != "-" }
        guard s.utf8.count == 12, s.allSatisfy({ $0.isHexDigit }), s != "000000000000", s != "FFFFFFFFFFFF" else { return nil }
        let bytes = Array(s)
        return stride(from: 0, to: 12, by: 2).map { String(bytes[$0...($0 + 1)]) }.joined(separator: ":")
    }

    static func entity(_ raw: String) -> Bool {
        raw.range(of: #"^remote\.[a-z0-9_]+$"#, options: .regularExpression) != nil
    }
}

// Keep authentication material out of the device list and iCloud backups.
enum Vault {
    private static func query(_ key: String) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.reuben.remotely.pairing",
            kSecAttrAccount as String: key
        ]
        #if os(iOS)
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: DeviceStore.groupID) != nil {
            q[kSecAttrAccessGroup as String] = DeviceStore.groupID
        }
        #endif
        return q
    }
    static func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    @discardableResult static func put(_ value: String, _ key: String) -> Bool {
        var q = query(key)
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        q.merge(attributes) { _, v in v }
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    static func clear(_ key: String) { SecItemDelete(query(key) as CFDictionary) }
    static func forget(_ device: TVDevice) {
        clear(device.id)
        clear("tls-" + device.id)
    }

    static func check(_ cert: SecCertificate, for device: TVDevice) -> Bool {
        let key = "tls-" + device.id
        let fingerprint = Data(SHA256.hash(data: SecCertificateCopyData(cert) as Data)).base64EncodedString()
        if let trusted = get(key) { return trusted == fingerprint }
        return put(fingerprint, key)
    }
}

/// Accept a self-signed TV certificate only on the selected LAN address, pin it on first use,
/// and never forward tokens or private media to a redirected endpoint.
final class TVSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let device: TVDevice?
    init(_ device: TVDevice? = nil) { self.device = device }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let d = device, d.brand != .assistant,
              challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard LocalAddress.valid(d.host), challenge.protectionSpace.host == d.host,
              let trust = challenge.protectionSpace.serverTrust,
              let cert = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              Vault.check(cert, for: d) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
    static func session(_ device: TVDevice? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 65
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: TVSessionDelegate(device), delegateQueue: nil)
    }
    static let plain = session()
}
