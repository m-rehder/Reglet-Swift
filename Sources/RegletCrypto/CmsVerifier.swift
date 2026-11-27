import Foundation

/// Verifies a CMS SignedData of a PDF signature (RFC 5652): the message digest of the signed
/// attributes, the signature of the signer over them, and an embedded RFC 3161 time-stamp token.
/// RSA (PKCS#1 v1.5 and PSS with the digest length as salt) and ECDSA with SHA-256/384/512 are
/// supported. The trust of the certificate is not judged here.
package enum CmsVerifier {
    private static let signedDataOid = "1.2.840.113549.1.7.2"
    private static let contentTypeOid = "1.2.840.113549.1.9.3"
    private static let messageDigestOid = "1.2.840.113549.1.9.4"
    private static let signingTimeOid = "1.2.840.113549.1.9.5"
    private static let timestampTokenOid = "1.2.840.113549.1.9.16.2.14"
    private static let tstInfoOid = "1.2.840.113549.1.9.16.1.4"

    /// What the check of one SignedData found.
    package struct Result {
        package var problems: [String] = []
        package var certificates: [X509Certificate] = []
        package var signer: X509Certificate?
        package var contentType = ""
        package var content: [UInt8]?
        package var signatureValue: [UInt8] = []
        package var signingTime: Date?
        package var timestampToken: [UInt8]?
    }

    /// Only the digests the signature may use (SHA-256, SHA-384, SHA-512).
    private static func digestOf(_ oid: String) -> HashAlgorithm? {
        guard let hash = HashAlgorithm(oid: oid), hash != .sha1 else { return nil }
        return hash
    }

    /// Checks the SignedData. For a detached signature `detachedDigest` hashes the signed bytes with the
    /// algorithm of the signer; a signature with encapsulated content (a time-stamp token) signs that content.
    package static func verify(_ cms: [UInt8], detachedDigest: ((HashAlgorithm) -> [UInt8])?) -> Result {
        var result = Result()
        do {
            try verifyCore(cms, detachedDigest, &result, depth: 0)
        } catch let error as SignatureFormatError {
            result.problems.append("PDF signature: \(error.message)")
        } catch {
            result.problems.append("PDF signature: the cryptographic check failed (\(error)).")
        }
        return result
    }

    private static func verifyCore(
        _ cms: [UInt8], _ detachedDigest: ((HashAlgorithm) -> [UInt8])?, _ result: inout Result, depth: Int
    ) throws {
        let root = try DerNode.parse(cms)
        let rootChildren = root.tag == 0x30 ? try root.children() : []
        guard rootChildren.count >= 2, rootChildren[0].oid == signedDataOid, rootChildren[1].tag == 0xA0 else {
            throw SignatureFormatError("the contents are not a CMS SignedData.")
        }
        guard let signedData = try rootChildren[1].children().first, signedData.tag == 0x30 else {
            throw SignatureFormatError("the SignedData is empty.")
        }
        let parts = try signedData.children()
        guard parts.count >= 4 else { throw SignatureFormatError("the SignedData is incomplete.") }

        // version, digestAlgorithms, encapContentInfo, [0] certificates, [1] crls, signerInfos.
        let encapsulated = try parts[2].children()
        result.contentType = encapsulated.first?.oid ?? ""
        var content: [UInt8]?
        if encapsulated.count > 1, encapsulated[1].tag == 0xA0, let wrapped = try encapsulated[1].children().first {
            content = try wrapped.octetValue()
        }
        result.content = content

        var signerInfos: DerNode?
        for part in parts.dropFirst(3) {
            if part.tag == 0xA0 {
                for certificate in try part.children() where certificate.tag == 0x30 {
                    if let parsed = try? X509Certificate(der: certificate.raw) {
                        result.certificates.append(parsed)
                    } else {
                        result.problems.append("PDF signature: a certificate of the signature is not valid X.509.")
                    }
                }
            } else if part.tag == 0x31 {
                signerInfos = part
            }
        }

        let signers = try signerInfos?.children() ?? []
        guard let first = signers.first else { throw SignatureFormatError("the signature has no signer.") }
        if signers.count > 1 { result.problems.append("PDF signature: only the first of several signers is checked.") }
        try verifySigner(first, content, detachedDigest, &result, depth)
    }

    private static func verifySigner(
        _ signer: DerNode, _ content: [UInt8]?, _ detachedDigest: ((HashAlgorithm) -> [UInt8])?,
        _ result: inout Result, _ depth: Int
    ) throws {
        let fields = try signer.children()
        var index = 0
        guard fields.count >= 5, fields[index].tag == 0x02 else {
            throw SignatureFormatError("the signer information is incomplete.")
        }
        index += 1
        let identifier = fields[index]; index += 1
        let digestAlgorithm = fields[index]; index += 1
        var signedAttributes: DerNode?
        if fields[index].tag == 0xA0 { signedAttributes = fields[index]; index += 1 }
        guard index + 1 < fields.count else { throw SignatureFormatError("the signer information is incomplete.") }
        let signatureAlgorithm = fields[index]; index += 1
        let signature = try fields[index].octetValue(); index += 1
        let unsignedAttributes = index < fields.count && fields[index].tag == 0xA1 ? fields[index] : nil
        result.signatureValue = signature

        let digestParts = try digestAlgorithm.children()
        guard let hash = digestOf(digestParts.first?.oid ?? "") else {
            result.problems.append("PDF signature: the digest algorithm is not supported (SHA-256, SHA-384 and SHA-512 are).")
            return
        }
        let contentDigest = content.map { hash.hash($0) } ?? detachedDigest?(hash)
        guard let contentDigest else {
            result.problems.append("PDF signature: the signature has no content to check.")
            return
        }

        let signerCertificate = findCertificate(identifier, result.certificates)
        result.signer = signerCertificate
        if signerCertificate == nil {
            result.problems.append("PDF signature: the certificate of the signer is not part of the signature.")
        }

        var signedBytes: [UInt8]
        if let attributes = signedAttributes {
            var messageDigest: [UInt8]?
            for attribute in try attributes.children() {
                let pair = try attribute.children()
                guard pair.count == 2, let value = try pair[1].children().first else { continue }
                switch pair[0].oid {
                case messageDigestOid: messageDigest = try value.octetValue()
                case signingTimeOid: result.signingTime = value.timeValue
                case contentTypeOid
                    where !value.oid.isEmpty && !result.contentType.isEmpty && value.oid != result.contentType:
                    result.problems.append("PDF signature: the signed content type differs from the content type of the signature.")
                default: break
                }
            }
            if let messageDigest {
                if !fixedTimeEquals(messageDigest, contentDigest) {
                    result.problems.append("PDF signature: the document was changed after signing (the digest does not match the signed bytes).")
                }
            } else {
                result.problems.append("PDF signature: the signed attributes carry no message digest.")
            }
            // The signature covers the attributes as an explicit SET (0x31), not the [0] tag of the SignerInfo.
            signedBytes = attributes.raw
            signedBytes[0] = 0x31
        } else if let content {
            signedBytes = content
        } else {
            result.problems.append("PDF signature: the signature has neither signed attributes nor content.")
            return
        }

        if let signerCertificate {
            let parameters = try signatureAlgorithm.children()
            do {
                let valid = try SignatureAlgorithms.verify(
                    algorithmOid: parameters.first?.oid ?? "", parameters: parameters.count > 1 ? parameters[1].raw : nil,
                    fallbackHash: hash, data: signedBytes, signature: signature, certificate: signerCertificate)
                if !valid { result.problems.append("PDF signature: the signature value does not match the signed data.") }
            } catch let error as SignatureFormatError {
                result.problems.append("PDF signature: \(error.message)")
            }
        }

        if let unsignedAttributes, depth == 0 {
            for attribute in try unsignedAttributes.children() {
                let pair = try attribute.children()
                if pair.count == 2, pair[0].oid == timestampTokenOid, let token = try pair[1].children().first {
                    result.timestampToken = token.raw
                }
            }
        }
    }

    /// Checks a time-stamp token (RFC 3161): its own signature and that its imprint is the hash of
    /// `stamped`. Returns the time of the token, or nil with problems added.
    package static func verifyTimestamp(
        _ token: [UInt8], stamped: [UInt8], problems: inout [String]
    ) -> (time: Date?, authority: X509Certificate?, certificates: [X509Certificate]) {
        var inner = Result()
        do {
            try verifyCore(token, nil, &inner, depth: 1)
        } catch let error as SignatureFormatError {
            inner.problems.append("PDF signature: \(error.message)")
        } catch {
            inner.problems.append("the cryptographic check failed (\(error)).")
        }
        problems += inner.problems.map { "Time-stamp: " + $0 }
        let found = (authority: inner.signer, certificates: inner.certificates)
        guard inner.contentType == tstInfoOid, let content = inner.content else {
            problems.append("Time-stamp: the token holds no TSTInfo.")
            return (nil, found.authority, found.certificates)
        }
        do {
            // TSTInfo: version, policy, messageImprint, serialNumber, genTime, ...
            let info = try DerNode.parse(content).children()
            let imprint = try info[2].children()
            guard let hash = HashAlgorithm(oid: try imprint[0].children()[0].oid) else {
                problems.append("Time-stamp: the imprint digest is not supported.")
                return (nil, found.authority, found.certificates)
            }
            guard fixedTimeEquals(try imprint[1].octetValue(), hash.hash(stamped)) else {
                problems.append("Time-stamp: the imprint does not match the stamped data.")
                return (nil, found.authority, found.certificates)
            }
            guard let time = info[4].timeValue else {
                problems.append("Time-stamp: the TSTInfo is malformed.")
                return (nil, found.authority, found.certificates)
            }
            return (time, found.authority, found.certificates)
        } catch {
            problems.append("Time-stamp: the TSTInfo is malformed.")
            return (nil, found.authority, found.certificates)
        }
    }

    /// Finds the signer certificate by issuer and serial number or by key identifier.
    private static func findCertificate(_ identifier: DerNode, _ certificates: [X509Certificate]) -> X509Certificate? {
        if identifier.tag == 0x80 {
            let keyIdentifier = Array(identifier.content)
            return certificates.first { $0.subjectKeyIdentifier == keyIdentifier }
        }
        guard let pair = try? identifier.children(), pair.count == 2 else { return nil }
        let issuer = pair[0].raw, serial = pair[1].unsignedInteger
        return certificates.first { $0.issuerRaw == issuer && $0.serialNumber == serial }
    }
}
