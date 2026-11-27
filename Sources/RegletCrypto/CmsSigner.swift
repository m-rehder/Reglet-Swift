import Foundation

/// An RFC 3161 time-stamp authority the signer asks for a token over the signature value.
package struct TimestampAuthority {
    package let policy: String?
    /// Sends the DER `TimeStampReq` and returns the DER `TimeStampResp`.
    package let request: ([UInt8]) throws -> [UInt8]

    package init(policy: String?, request: @escaping ([UInt8]) throws -> [UInt8]) {
        self.policy = policy
        self.request = request
    }

    private static let sha256Oid = "2.16.840.1.101.3.4.2.1"

    /// The token (DER `ContentInfo`) the authority issues for `data`.
    package func token(for data: [UInt8]) throws -> [UInt8] {
        let imprint = DerWriter.sequence([
            DerWriter.sequence([DerWriter.oid(Self.sha256Oid), DerWriter.null]),
            DerWriter.octetString(SHA256.hash(data)),
        ])
        var elements = [DerWriter.integer(1), imprint]
        if let policy, !policy.isEmpty { elements.append(DerWriter.oid(policy)) }
        // A nonce protects against replaying an old token; certReq asks for the certificate of the authority.
        let nonce = SecureRandom.bytes(4)
        elements.append(DerWriter.unsignedInteger([nonce[0] & 0x7F] + nonce.dropFirst()))
        elements.append(DerWriter.tlv(0x01, [0xFF]))
        return try Self.readToken(request(DerWriter.sequence(elements)))
    }

    /// The token of a `TimeStampResp`; a refusal or a malformed answer throws.
    package static func readToken(_ response: [UInt8]) throws -> [UInt8] {
        let outer = try DerNode.parse(response)
        guard outer.tag == 0x30 else { throw SignatureFormatError("The time-stamp response is not a SEQUENCE.") }
        let parts = try outer.children()
        guard parts.count >= 1, parts[0].tag == 0x30, let value = try parts[0].children().first,
              value.tag == 0x02, (1...8).contains(value.content.count) else {
            throw SignatureFormatError("The time-stamp response has no status value.")
        }
        guard value.integerValue == 0 || value.integerValue == 1 else {
            throw SignatureFormatError("The time-stamp authority refused the request (status \(value.integerValue)).")
        }
        guard parts.count >= 2, parts[1].tag == 0x30 else {
            throw SignatureFormatError("The time-stamp response carries no token.")
        }
        return parts[1].raw
    }

    /// The unsigned attribute that carries the token.
    package static func attribute(_ token: [UInt8]) -> [UInt8] {
        DerWriter.sequence([DerWriter.oid("1.2.840.113549.1.9.16.2.14"), DerWriter.setOf([token])])
    }
}

/// Builds a detached CMS SignedData (RFC 5652): RSA with SHA-256 (PKCS#1 v1.5) over signed attributes
/// with the content type, the signing time and the message digest.
package enum CmsSigner {
    private static let signedDataOid = "1.2.840.113549.1.7.2"
    private static let dataOid = "1.2.840.113549.1.7.1"
    private static let sha256Oid = "2.16.840.1.101.3.4.2.1"
    private static let rsaOid = "1.2.840.113549.1.1.1"

    /// - Parameters:
    ///   - pades: the PAdES baseline: no signing-time attribute, and the "signing certificate v2" attribute.
    ///   - timestamp: an authority whose token over the signature value becomes an unsigned attribute (B-T).
    package static func signDetached(
        content: [UInt8], certificate: X509Certificate, key: RsaPrivateKey, signingTime: Date,
        pades: Bool, additionalCertificates: [X509Certificate], timestamp: TimestampAuthority?
    ) throws -> [UInt8] {
        let digest = SHA256.hash(content)
        let contentType = DerWriter.sequence([DerWriter.oid("1.2.840.113549.1.9.3"), DerWriter.setOf([DerWriter.oid(dataOid)])])
        let signingTimeAttribute = DerWriter.sequence([
            DerWriter.oid("1.2.840.113549.1.9.5"), DerWriter.setOf([DerWriter.utcTime(signingTime)])])
        let messageDigest = DerWriter.sequence([
            DerWriter.oid("1.2.840.113549.1.9.4"), DerWriter.setOf([DerWriter.octetString(digest)])])

        // PAdES (ETSI EN 319 142-1, 5.2.1): the signing-time attribute shall not be present.
        var attributes = pades ? [contentType, messageDigest] : [contentType, signingTimeAttribute, messageDigest]
        if pades { attributes.append(signingCertificateV2(certificate)) }

        // The signature covers the attributes as a SET OF (tag 0x31), not the [0] tag of the SignerInfo.
        let signedAttributes = DerWriter.setOf(attributes)
        let signature = try key.signPkcs1(signedAttributes, hash: .sha256)

        let issuerAndSerial = DerWriter.sequence([certificate.issuerRaw, DerWriter.unsignedInteger(certificate.serialNumber)])
        var unsigned: [[UInt8]] = []
        if let timestamp { unsigned.append(TimestampAuthority.attribute(try timestamp.token(for: signature))) }

        var signerInfo = [
            DerWriter.integer(1), issuerAndSerial,
            DerWriter.sequence([DerWriter.oid(sha256Oid), DerWriter.null]),
            DerWriter.context(0, constructed: true, DerWriter.contentOf(signedAttributes)),
            DerWriter.sequence([DerWriter.oid(rsaOid), DerWriter.null]),
            DerWriter.octetString(signature),
        ]
        if !unsigned.isEmpty { signerInfo.append(DerWriter.context(1, constructed: true, unsigned.flatMap { $0 })) }

        let signedData = DerWriter.sequence([
            DerWriter.integer(1),
            DerWriter.setOf([DerWriter.sequence([DerWriter.oid(sha256Oid), DerWriter.null])]),
            DerWriter.sequence([DerWriter.oid(dataOid)]),
            DerWriter.context(0, constructed: true, ([certificate] + additionalCertificates).flatMap { $0.der }),
            DerWriter.setOf([DerWriter.sequence(signerInfo)]),
        ])
        return DerWriter.sequence([DerWriter.oid(signedDataOid), DerWriter.context(0, constructed: true, signedData)])
    }

    /// The "signing certificate v2" attribute (RFC 5035) with the SHA-256 hash of the certificate.
    private static func signingCertificateV2(_ certificate: X509Certificate) -> [UInt8] {
        let certId = DerWriter.sequence([
            DerWriter.sequence([DerWriter.oid(sha256Oid)]), DerWriter.octetString(SHA256.hash(certificate.der))])
        return DerWriter.sequence([
            DerWriter.oid("1.2.840.113549.1.9.16.2.47"),
            DerWriter.setOf([DerWriter.sequence([DerWriter.sequence([certId])])]),
        ])
    }
}
