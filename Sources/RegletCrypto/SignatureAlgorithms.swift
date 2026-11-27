/// Checks a signature value of a signer or certificate with the public key of a certificate.
package enum SignatureAlgorithms {
    /// - Parameters:
    ///   - algorithmOid / parameters: the signature algorithm identifier.
    ///   - fallbackHash: the digest to use when the algorithm identifier names only the key type.
    /// - Returns: `true`/`false` for a checked signature; throws `SignatureFormatError` with the reason
    ///   when the algorithm or the key is not supported.
    package static func verify(
        algorithmOid oid: String, parameters: [UInt8]?, fallbackHash: HashAlgorithm,
        data: [UInt8], signature: [UInt8], certificate: X509Certificate
    ) throws -> Bool {
        if oid == "1.2.840.113549.1.1.10" {
            var hash = fallbackHash
            var salt = 20
            if let parameters, let node = try? DerNode.parse(parameters), node.tag == 0x30 {
                for parameter in (try? node.children()) ?? [] {
                    if parameter.tag == 0xA0, let id = try parameter.children().first?.children().first {
                        hash = HashAlgorithm(oid: id.oid) ?? fallbackHash
                    } else if parameter.tag == 0xA2, let value = try parameter.children().first {
                        salt = Int(value.integerValue)
                    }
                }
            }
            guard let key = certificate.rsaKey else { throw SignatureFormatError("the certificate has no RSA public key.") }
            return key.verifyPss(data, signature: signature, hash: hash, saltLength: salt)
        }

        let hash: HashAlgorithm
        switch oid {
        case "1.2.840.113549.1.1.5", "1.2.840.10045.4.1": hash = .sha1
        case "1.2.840.113549.1.1.11", "1.2.840.10045.4.3.2": hash = .sha256
        case "1.2.840.113549.1.1.12", "1.2.840.10045.4.3.3": hash = .sha384
        case "1.2.840.113549.1.1.13", "1.2.840.10045.4.3.4": hash = .sha512
        default: hash = fallbackHash
        }
        if oid.hasPrefix("1.2.840.113549.1.1.") {
            guard let key = certificate.rsaKey else { throw SignatureFormatError("the certificate has no RSA public key.") }
            return key.verifyPkcs1(data, signature: signature, hash: hash)
        }
        if oid == "1.2.840.10045.2.1" || oid.hasPrefix("1.2.840.10045.4.") {
            guard let key = certificate.ecKey else {
                throw SignatureFormatError("the certificate has no ECDSA public key (P-256, P-384 and P-521 are supported).")
            }
            return key.verify(data, derSignature: signature, hash: hash)
        }
        throw SignatureFormatError("the signature algorithm \(oid) is not supported (RSA and ECDSA are).")
    }
}
