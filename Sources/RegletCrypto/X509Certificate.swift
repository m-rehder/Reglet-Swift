import Foundation

/// An X.509 certificate (RFC 5280), read from its DER encoding. The class only reads what the
/// signature and chain checks need; it does not validate the whole profile.
public struct X509Certificate: Sendable, Equatable {
    /// The DER encoding.
    public let der: [UInt8]
    /// The subject for display, most specific part first (`CN=Name, O=Org`).
    public let subject: String
    /// The issuer for display.
    public let issuer: String
    public let notBefore: Date
    public let notAfter: Date
    /// The serial number without sign padding.
    public let serialNumber: [UInt8]

    package let issuerRaw: [UInt8]
    package let subjectRaw: [UInt8]
    package let tbsRaw: [UInt8]
    package let signatureAlgorithmOid: String
    package let signatureAlgorithmParameters: [UInt8]?
    package let signatureValue: [UInt8]
    package let publicKeyAlgorithmOid: String
    package let publicKeyParameters: DerNodeSnapshot?
    package let publicKeyBits: [UInt8]
    package let subjectKeyIdentifier: [UInt8]?
    package let authorityKeyIdentifier: [UInt8]?
    package let isCertificateAuthority: Bool
    package let pathLengthConstraint: Int?
    package let keyUsage: [UInt8]?

    /// Reads a certificate.
    /// - Throws: if the bytes are not a well-formed certificate.
    public init(der: [UInt8]) throws {
        let root = try DerNode.parse(der)
        guard root.tag == 0x30, root.end == der.count else { throw SignatureFormatError("not an X.509 certificate.") }
        let top = try root.children()
        guard top.count == 3, top[0].tag == 0x30, top[2].tag == 0x03 else {
            throw SignatureFormatError("not an X.509 certificate.")
        }
        var fields = try top[0].children()
        if let first = fields.first, first.tag == 0xA0 { fields.removeFirst() }
        guard fields.count >= 6, fields[0].tag == 0x02 else { throw SignatureFormatError("not an X.509 certificate.") }
        let validity = try fields[3].children()
        guard validity.count == 2, let from = validity[0].timeValue, let to = validity[1].timeValue else {
            throw SignatureFormatError("the validity of the certificate is not readable.")
        }
        let keyInfo = try fields[5].children()
        guard keyInfo.count == 2, keyInfo[1].tag == 0x03, keyInfo[1].content.count > 0 else {
            throw SignatureFormatError("the public key of the certificate is not readable.")
        }
        let algorithm = try keyInfo[0].children()
        let signatureAlgorithm = try top[1].children()

        self.der = der
        serialNumber = fields[0].unsignedInteger
        signatureAlgorithmOid = signatureAlgorithm.first?.oid ?? ""
        signatureAlgorithmParameters = signatureAlgorithm.count > 1 ? signatureAlgorithm[1].raw : nil
        issuerRaw = fields[2].raw
        subjectRaw = fields[4].raw
        tbsRaw = top[0].raw
        issuer = Self.describe(fields[2])
        subject = Self.describe(fields[4])
        notBefore = from
        notAfter = to
        signatureValue = Array(top[2].content.dropFirst())
        publicKeyAlgorithmOid = algorithm.first?.oid ?? ""
        publicKeyParameters = algorithm.count > 1 ? DerNodeSnapshot(algorithm[1]) : nil
        publicKeyBits = Array(keyInfo[1].content.dropFirst())

        var ski: [UInt8]?, aki: [UInt8]?, ca = false, pathLength: Int?, usage: [UInt8]?
        for field in fields.dropFirst(6) where field.tag == 0xA3 {
            for extensionNode in try field.children().first?.children() ?? [] {
                let parts = try extensionNode.children()
                guard let value = parts.last, value.tag == 0x04, parts.count >= 2,
                      let inner = try? DerNode.parse(value.octetValue()) else { continue }
                switch parts[0].oid {
                case "2.5.29.14": ski = try? inner.octetValue()
                case "2.5.29.35":
                    if let id = try inner.children().first(where: { $0.tag == 0x80 }) { aki = Array(id.content) }
                case "2.5.29.19":
                    for item in try inner.children() {
                        if item.tag == 0x01 { ca = item.content.first.map { $0 != 0 } ?? false }
                        if item.tag == 0x02 { pathLength = Int(item.integerValue) }
                    }
                case "2.5.29.15": usage = inner.tag == 0x03 ? Array(inner.content) : nil
                default: break
                }
            }
        }
        subjectKeyIdentifier = ski
        authorityKeyIdentifier = aki
        isCertificateAuthority = ca
        pathLengthConstraint = pathLength
        keyUsage = usage
    }

    public static func == (a: X509Certificate, b: X509Certificate) -> Bool { a.der == b.der }

    /// Whether the certificate may sign certificates (keyUsage keyCertSign when the extension is present).
    package var mayIssueCertificates: Bool {
        guard let usage = keyUsage, usage.count >= 2 else { return true }
        return usage[1] & 0x04 != 0
    }

    private static func describe(_ name: DerNode) -> String {
        let short = ["2.5.4.3": "CN", "2.5.4.10": "O", "2.5.4.11": "OU", "2.5.4.6": "C", "2.5.4.7": "L",
                     "2.5.4.8": "S", "2.5.4.5": "SERIALNUMBER", "1.2.840.113549.1.9.1": "E",
                     "0.9.2342.19200300.100.1.25": "DC", "2.5.4.9": "STREET", "2.5.4.12": "T"]
        var parts: [String] = []
        for set in (try? name.children()) ?? [] {
            for pair in (try? set.children()) ?? [] {
                guard let items = try? pair.children(), items.count == 2 else { continue }
                let text = String(decoding: items[1].content, as: UTF8.self)
                parts.append("\(short[items[0].oid] ?? items[0].oid)=\(text)")
            }
        }
        return parts.reversed().joined(separator: ", ")
    }

    /// The RSA key of the certificate, or nil for another key type.
    package var rsaKey: RsaPublicKey? {
        guard publicKeyAlgorithmOid == "1.2.840.113549.1.1.1",
              let sequence = try? DerNode.parse(publicKeyBits), let parts = try? sequence.children(), parts.count == 2
        else { return nil }
        return RsaPublicKey(modulus: BigUInt(bytes: parts[0].unsignedInteger), exponent: BigUInt(bytes: parts[1].unsignedInteger))
    }

    /// The ECDSA key of the certificate (uncompressed point on P-256, P-384 or P-521), or nil.
    package var ecKey: EcPublicKey? {
        guard publicKeyAlgorithmOid == "1.2.840.10045.2.1", let curveOid = publicKeyParameters?.oid,
              let curve = EcCurve.named(oid: curveOid),
              publicKeyBits.count == 1 + 2 * curve.byteLength, publicKeyBits[0] == 4 else { return nil }
        let x = BigUInt(bytes: Array(publicKeyBits[1...curve.byteLength]))
        let y = BigUInt(bytes: Array(publicKeyBits[(1 + curve.byteLength)...]))
        return EcPublicKey(curve: curve, x: x, y: y)
    }
}

/// A parsed DER element kept by value (the OID, when it is one, and the encoding).
package struct DerNodeSnapshot: Sendable, Equatable {
    package let oid: String
    package let raw: [UInt8]
    init(_ node: DerNode) { oid = node.oid; raw = node.raw }
}
