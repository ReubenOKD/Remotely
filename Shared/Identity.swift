import Foundation
import Security

/// Each installation creates its own Android TV client identity. The key is
/// never included in the application bundle or synced to another phone.
enum PairingIdentity {
    static func load() -> SecIdentity? {
        let slot = "android.client.rsa.v2"
        let key: SecKey
        let attrs: [String:Any] = [kSecAttrKeyType as String:kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String:2048,
                                   kSecAttrKeyClass as String:kSecAttrKeyClassPrivate]
        if let saved = Vault.get(slot), let bytes = Data(base64Encoded:saved),
           let privateKey = SecKeyCreateWithData(bytes as CFData, attrs as CFDictionary,nil) {
            key = privateKey
        } else {
            guard let privateKey = generate(),
                  let data = SecKeyCopyExternalRepresentation(privateKey,nil) as Data?,
                  Vault.put(data.base64EncodedString(),slot) else { return nil }
            key = privateKey
        }
        return identity(key)
    }

    static func generate() -> SecKey? {
        let attrs: [String:Any] = [kSecAttrKeyType as String:kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String:2048, kSecUseDataProtectionKeychain as String:true]
        return SecKeyCreateRandomKey(attrs as CFDictionary,nil)
    }

    static func identity(_ key: SecKey) -> SecIdentity? {
        guard let pub = SecKeyCopyPublicKey(key), let bytes = SecKeyCopyExternalRepresentation(pub,nil) as Data? else { return nil }
        func der(_ tag: UInt8, _ value: [UInt8]) -> [UInt8] {
            let count = value.count
            let n: [UInt8] = count < 128 ? [UInt8(count)] : count < 256 ? [0x81,UInt8(count)] : [0x82,UInt8(count >> 8),UInt8(count & 255)]
            return [tag] + n + value
        }
        func seq(_ value: [UInt8]) -> [UInt8] { der(0x30,value) }
        func algorithm(_ last: UInt8) -> [UInt8] {
            seq(der(6,[42,134,72,134,247,13,1,1,last]) + [5,0])
        }
        let name = seq(der(0x31, seq(der(6,[85,4,3]) + der(12,Array("Remotely".utf8)))))
        let valid = seq(der(23,Array("240101000000Z".utf8)) + der(23,Array("491231235959Z".utf8)))
        let spki = seq(algorithm(1) + der(3,[0] + bytes))
        var tbs = der(0xa0,[2,1,2]) + der(2,[1])
        tbs += algorithm(11)
        tbs += name + valid + name
        tbs += spki
        let message = seq(tbs)
        guard let sig = SecKeyCreateSignature(key,.rsaSignatureMessagePKCS1v15SHA256,Data(message) as CFData,nil) as Data? else { return nil }
        let certificate = seq(message + algorithm(11) + der(3,[0] + sig))
        guard let parsed = SecCertificateCreateWithData(nil,Data(certificate) as CFData) else { return nil }
        return SecIdentityCreate(nil,parsed,key)
    }
}
