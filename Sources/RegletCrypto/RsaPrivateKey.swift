import Foundation

/// An RSA private key for signing documents, read from PKCS#8 or PKCS#1 (DER or PEM, unencrypted).
/// The arithmetic is not constant-time: use it to sign on a machine you control, not as a service
/// that signs for strangers.
public struct RsaPrivateKey: Sendable {
    private let n: BigUInt, e: BigUInt, p: BigUInt, q: BigUInt, dp: BigUInt, dq: BigUInt, qInverse: BigUInt

    /// Reads a key from its DER encoding (`PrivateKeyInfo` or `RSAPrivateKey`).
    /// - Throws: if the bytes are not an unencrypted RSA key with its CRT parameters.
    public init(der: [UInt8]) throws {
        var node = try DerNode.parse(der)
        guard node.tag == 0x30 else { throw SignatureFormatError("the private key is not a DER SEQUENCE.") }
        var parts = try node.children()
        if parts.count >= 3, parts[0].tag == 0x02, parts[1].tag == 0x30, parts[2].tag == 0x04 {
            // PKCS#8: version, algorithm, OCTET STRING with the RSAPrivateKey.
            guard try parts[1].children().first?.oid == "1.2.840.113549.1.1.1" else {
                throw SignatureFormatError("the private key is not an RSA key (RSA is what signatures use).")
            }
            node = try DerNode.parse(parts[2].octetValue())
            parts = try node.children()
        }
        // RSAPrivateKey: version, n, e, d, p, q, dp, dq, qinv.
        guard parts.count >= 9, parts[0..<9].allSatisfy({ $0.tag == 0x02 }) else {
            throw SignatureFormatError("the private key is not an RSA key (an encrypted key is not supported).")
        }
        func value(_ index: Int) -> BigUInt { BigUInt(bytes: parts[index].unsignedInteger) }
        n = value(1); e = value(2); p = value(4); q = value(5); dp = value(6); dq = value(7); qInverse = value(8)
        guard n.bitWidth >= 1024, n.bitWidth <= 16_384, !p.isZero, !q.isZero else {
            throw SignatureFormatError("the RSA key has an unusable size.")
        }
    }

    /// Reads a key from PEM text (`PRIVATE KEY` or `RSA PRIVATE KEY`).
    public init(pem: String) throws {
        let lines = pem.split(whereSeparator: \.isNewline).map(String.init)
        guard let begin = lines.firstIndex(where: { $0.hasPrefix("-----BEGIN") }),
              !lines[begin].contains("ENCRYPTED"),
              let end = lines[begin...].firstIndex(where: { $0.hasPrefix("-----END") }),
              let data = Data(base64Encoded: lines[(begin + 1)..<end].joined())
        else { throw SignatureFormatError("the PEM text holds no unencrypted private key.") }
        try self.init(der: [UInt8](data))
    }

    /// The public key that belongs to it.
    package var publicKey: RsaPublicKey { RsaPublicKey(modulus: n, exponent: e) }

    /// Whether the certificate carries the public half of this key.
    public func matches(_ certificate: X509Certificate) -> Bool {
        guard let key = certificate.rsaKey else { return false }
        return key.modulus == n && key.exponent == e
    }

    /// RSASSA-PKCS1-v1_5 over `data` with the digest. The result is checked with the public key
    /// before it is returned (a faulty computation must not produce a signature).
    package func signPkcs1(_ data: [UInt8], hash: HashAlgorithm) throws -> [UInt8] {
        let size = (n.bitWidth + 7) / 8
        let digestInfo = hash.digestInfoPrefix + hash.hash(data)
        guard size >= digestInfo.count + 11 else { throw SignatureFormatError("the RSA key is too small for the digest.") }
        let encoded = [0x00, 0x01] + [UInt8](repeating: 0xFF, count: size - digestInfo.count - 3) + [0x00] + digestInfo
        let message = BigUInt(bytes: encoded)
        let m1 = message.modPow(dp, p), m2 = message.modPow(dq, q)
        let difference = m1 >= m2 % p ? m1 - (m2 % p) : m1 + p - (m2 % p)
        let signature = m2 + (qInverse.modMul(difference, p) * q)
        let bytes = signature.bytes(count: size)
        guard publicKey.verifyPkcs1(data, signature: bytes, hash: hash) else {
            throw SignatureFormatError("the private key does not match the public key of the certificate.")
        }
        return bytes
    }
}
