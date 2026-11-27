import Foundation
import RegletXml

/// The parts of XML Digital Signature (XMLDSig) the DOCX and ODT signatures share: RSA with SHA-256
/// over the canonical SignedInfo, SHA-256 digests, X.509 key info.
package enum XmlDsig {
    package static let namespace = "http://www.w3.org/2000/09/xmldsig#"
    package static let canonicalization = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315"
    package static let signatureMethod = "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"
    package static let digestMethod = "http://www.w3.org/2001/04/xmlenc#sha256"

    package static func base64(_ data: [UInt8]) -> String { Data(data).base64EncodedString() }

    /// Base64 as the signatures write it; whitespace in the text is tolerated.
    package static func fromBase64(_ text: String) -> [UInt8]? {
        Data(base64Encoded: text, options: .ignoreUnknownCharacters).map { [UInt8]($0) }
    }

    package static func digest(_ data: [UInt8]) -> String { base64(SHA256.hash(data)) }

    package static func escapeAttribute(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Parses `xml` and returns the canonical form of its root element.
    package static func canonical(_ xml: String) throws -> [UInt8] {
        XmlCanonicalizer.canonicalize(try XmlPullParser.parse(Array(xml.utf8)))
    }

    /// `<Reference>` with its digest; `transform` adds the canonicalization transform (ODT parts).
    package static func reference(
        uri: String, type: String? = nil, digest: String, transform: Bool = false
    ) -> String {
        "<Reference" + (type.map { " Type=\"\(escapeAttribute($0))\"" } ?? "") + " URI=\"\(escapeAttribute(uri))\">"
            + (transform ? "<Transforms><Transform Algorithm=\"\(canonicalization)\"/></Transforms>" : "")
            + "<DigestMethod Algorithm=\"\(digestMethod)\"/><DigestValue>\(digest)</DigestValue></Reference>"
    }

    /// `<SignedInfo>` (not yet canonical) around the references.
    package static func signedInfo(references: [String]) -> String {
        "<SignedInfo xmlns=\"\(namespace)\"><CanonicalizationMethod Algorithm=\"\(canonicalization)\"/>"
            + "<SignatureMethod Algorithm=\"\(signatureMethod)\"/>" + references.joined() + "</SignedInfo>"
    }

    package static func keyInfo(_ certificates: [X509Certificate]) -> String {
        "<KeyInfo><X509Data>"
            + certificates.map { "<X509Certificate>\(base64($0.der))</X509Certificate>" }.joined()
            + "</X509Data></KeyInfo>"
    }

    /// The outcome of checking the signature value of a signature.
    package enum ValueCheck { case valid, invalid, notBase64, noRsaKey }

    /// Checks the RSA/SHA-256 signature over the canonical form of `signedInfo`.
    package static func checkValue(_ signedInfo: XmlElement, _ value: String, _ certificate: X509Certificate) -> ValueCheck {
        guard let key = certificate.rsaKey else { return .noRsaKey }
        guard let signature = fromBase64(value) else { return .notBase64 }
        return key.verifyPkcs1(XmlCanonicalizer.canonicalize(signedInfo), signature: signature, hash: .sha256) ? .valid : .invalid
    }

    /// The certificates of `KeyInfo/X509Data`, in order; unreadable ones are skipped.
    package static func certificates(of signature: XmlElement) -> [X509Certificate] {
        signature.descendants(namespace, "X509Certificate").compactMap { element in
            fromBase64(element.text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { try? X509Certificate(der: $0) }
        }
    }

    /// Inserts `fragment` before the closing tag of the root element (or into a self-closing root).
    package static func insertIntoRoot(_ xml: String, rootName: String, _ fragment: String) -> String? {
        if let close = xml.range(of: "</\(rootName)>", options: .backwards) {
            return xml.replacingCharacters(in: close.lowerBound..<close.lowerBound, with: fragment)
        }
        if let end = xml.range(of: "/>", options: .backwards), xml[end.upperBound...].allSatisfy(\.isWhitespace) {
            return xml.replacingCharacters(in: end, with: ">" + fragment + "</\(rootName)>")
        }
        return nil
    }
}
