import Foundation
import Security

/// Ephemeral certificates and private keys live in memory for the fixture only.
enum LoopbackTLSIdentity {
    enum FixtureError: Error { case keyGeneration, certificate, listener, protocolMismatch }

    static func make(host: String) throws -> (identity: SecIdentity, anchor: Data) {
        let rootKey = try key()
        let leafKey = try key()
        let rootName = name("Prism Loopback Test CA")
        let leafName = name(host)
        let root = try certificate(subject: rootName, key: rootKey, issuer: rootName, signer: rootKey, host: nil)
        let leaf = try certificate(subject: leafName, key: leafKey, issuer: rootName, signer: rootKey, host: host)
        guard let cert = SecCertificateCreateWithData(nil, leaf as CFData),
              let identity = SecIdentityCreate(nil, cert, leafKey) else { throw FixtureError.certificate }
        return (identity, root)
    }

    private static func key() throws -> SecKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecAttrIsPermanent as String: false
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else { throw FixtureError.keyGeneration }
        return key
    }

    private static func certificate(subject: Data, key: SecKey, issuer: Data, signer: SecKey, host: String?) throws -> Data {
        let signatureAlgorithm = sequence(Data([0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b]),
                                          Data([0x05, 0x00]))
        let rsaAlgorithm = sequence(Data([0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]),
                                    Data([0x05, 0x00]))
        guard let publicKey = SecKeyCopyPublicKey(key),
              let publicBytes = SecKeyCopyExternalRepresentation(publicKey, nil)
        else { throw FixtureError.keyGeneration }
        let publicInfo = sequence(rsaAlgorithm, field(0x03, Data([0]) + (publicBytes as Data)))
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyMMddHHmmss'Z'"
        let now = Date.now
        let validity = sequence(field(0x17, Data(format.string(from: now.addingTimeInterval(-3_600)).utf8)),
                                field(0x17, Data(format.string(from: now.addingTimeInterval(86_400)).utf8)))
        let extensions: Data
        if let host {
            let san = sequence(Data([0x06, 0x03, 0x55, 0x1d, 0x11]),
                               field(0x04, sequence(field(0x82, Data(host.utf8)),
                                                    field(0x87, Data([127, 0, 0, 1])))))
            let serverAuth = sequence(Data([0x06, 0x03, 0x55, 0x1d, 0x25]), field(0x04,
                sequence(Data([0x06, 0x08, 0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01]))))
            extensions = sequence(san, serverAuth)
        } else {
            extensions = sequence(sequence(Data([0x06, 0x03, 0x55, 0x1d, 0x13]),
                                           Data([0x01, 0x01, 0xff]),
                                           field(0x04, sequence(Data([0x01, 0x01, 0xff])))))
        }
        let tbs = sequence(field(0xa0, Data([0x02, 0x01, 0x02])),
                           Data([0x02, 0x01, host == nil ? 1 : 2]),
                           signatureAlgorithm, issuer, validity, subject, publicInfo, field(0xa3, extensions))
        guard let signature = SecKeyCreateSignature(signer, .rsaSignatureMessagePKCS1v15SHA256, tbs as CFData, nil)
        else { throw FixtureError.certificate }
        return sequence(tbs, signatureAlgorithm, field(0x03, Data([0]) + (signature as Data)))
    }

    private static func name(_ commonName: String) -> Data {
        sequence(field(0x31, sequence(Data([0x06, 0x03, 0x55, 0x04, 0x03]),
                                      field(0x0c, Data(commonName.utf8)))))
    }

    private static func sequence(_ fields: Data...) -> Data { field(0x30, fields.reduce(Data(), +)) }

    private static func field(_ tag: UInt8, _ value: Data) -> Data {
        let count = value.count
        let length: [UInt8]
        switch count {
        case 0..<128: length = [UInt8(count)]
        case 128..<256: length = [0x81, UInt8(count)]
        default: length = [0x82, UInt8(count >> 8), UInt8(truncatingIfNeeded: count)]
        }
        return Data([tag] + length) + value
    }
}
