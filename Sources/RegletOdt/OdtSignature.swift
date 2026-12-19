import Foundation
import RegletCore
@_exported import struct RegletCrypto.X509Certificate
@_exported import struct RegletCrypto.RsaPrivateKey
import RegletCrypto
import RegletXml

/// The digital signature of an ODT package (OF-E02): `META-INF/documentsignatures.xml` with an XML
/// signature (XMLDSig, RSA with SHA-256) over the parts of the package.
public struct OdtSignatureOptions {
    /// The certificate of the signer.
    public var certificate: X509Certificate
    /// The RSA private key of the certificate.
    public var privateKey: RsaPrivateKey
    /// Further certificates of the chain that are embedded in the signature.
    public var additionalCertificates: [X509Certificate] = []

    /// - Throws: `RegletError.invalidArgument` if the key does not belong to the certificate.
    public init(certificate: X509Certificate, privateKey: RsaPrivateKey) throws {
        guard privateKey.matches(certificate) else {
            throw RegletError.invalidArgument("The private key does not belong to the signature certificate.")
        }
        self.certificate = certificate
        self.privateKey = privateKey
    }
}

/// The result of reading one signature of an ODT package.
public struct OdtSignatureInfo: Sendable {
    /// The certificate of the signer (nil when the signature has none).
    public var certificate: X509Certificate?
    /// The subject of the certificate, for display.
    public var subject: String? { certificate?.subject }
    /// The parts the signature covers.
    public var signedParts: [String] = []
    /// Whether the signature and every digest are valid.
    public var isValid = false
    /// What is wrong with the signature; empty when it is valid.
    public var problems: [String] = []
}

enum OdtSignatureWriter {
    static let signaturePartName = "META-INF/documentsignatures.xml"
    private static let dsig = "urn:oasis:names:tc:opendocument:xmlns:digitalsignature:1.0"

    /// Signs every part of the package (an existing signature file gets the new signature added).
    static func sign(_ package: [UInt8], _ options: OdtSignatureOptions) throws -> [UInt8] {
        let zip = try ZipReader(package)
        var entries: [(name: String, data: [UInt8])] = []
        var remaining = ReaderGuard.maxDecodedBytes
        for entry in zip.allEntries where !entry.name.hasSuffix("/") {
            let data = try zip.read(entry, limit: remaining)
            remaining -= data.count
            entries.append((entry.name, data))
        }
        let existing = entries.first { $0.name == signaturePartName }?.data

        var references: [String] = []
        for entry in entries where entry.name != signaturePartName {
            var data = entry.data
            var canonical = false
            if entry.name.lowercased().hasSuffix(".xml"),
               let root = try? XmlPullParser.parse(data) {
                data = XmlCanonicalizer.canonicalize(root)
                canonical = true
            }
            references.append(XmlDsig.reference(uri: entry.name, digest: XmlDsig.digest(data), transform: canonical))
        }

        // Build the file with the new signature first (the value is a placeholder), parse it and sign
        // the SignedInfo in the namespace context of the parsed file: a verifier that parses the
        // written file and canonicalizes the same element obtains exactly the signed bytes.
        let id = try nextId(existing)
        let marker = "@@SIGNATURE-VALUE@@"
        let signature = "<Signature xmlns=\"\(XmlDsig.namespace)\" Id=\"\(id)\">" + XmlDsig.signedInfo(references: references)
            + "<SignatureValue>\(marker)</SignatureValue>" + XmlDsig.keyInfo([options.certificate] + options.additionalCertificates)
            + "</Signature>"
        let unsigned: String
        if let existing {
            let root = try XmlPullParser.parse(existing)
            guard let combined = XmlDsig.insertIntoRoot(
                String(decoding: existing, as: UTF8.self), rootName: root.name.qualifiedName, signature) else {
                throw RegletError.validation("The ODF signature part cannot take another signature.")
            }
            unsigned = combined
        } else {
            // No dsig:version, as LibreOffice writes it: its prefix would be in scope of the signature, and LibreOffice
            // verifies the signature element rebuilt without the declarations of the root, so it found the signature invalid.
            unsigned = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><document-signatures xmlns=\"\(dsig)\">"
                + signature + "</document-signatures>"
        }
        let parsed = try XmlPullParser.parse(Array(unsigned.utf8))
        guard let target = parsed.descendantsAndSelf().first(where: {
                  $0.name.namespace == XmlDsig.namespace && $0.name.localName == "Signature" && $0.attribute("", "Id") == id }),
              let signedInfo = target.firstElement(XmlDsig.namespace, "SignedInfo") else {
            throw RegletError.validation("The ODF signature has no SignedInfo.")
        }
        let value = XmlDsig.base64(try options.privateKey.signPkcs1(XmlCanonicalizer.canonicalize(signedInfo), hash: .sha256))
        let signatureBytes = Array(unsigned.replacingOccurrences(of: marker, with: value).utf8)

        let output = ZipWriter()
        if let mime = entries.first(where: { $0.name == "mimetype" }) { try output.add("mimetype", mime.data, store: true) }
        for entry in entries where entry.name != "mimetype" && entry.name != signaturePartName { try output.add(entry.name, entry.data) }
        try output.add(signaturePartName, signatureBytes)
        return output.finalize()
    }

    private static func nextId(_ existing: [UInt8]?) throws -> String {
        var ids = Set<String>()
        if let existing, let root = try? XmlPullParser.parse(existing) {
            for signature in root.descendants(XmlDsig.namespace, "Signature") {
                if let id = signature.attribute("", "Id") { ids.insert(id) }
            }
        }
        var index = 1
        while ids.contains(String(format: "ID%06d", index)) { index += 1 }
        return String(format: "ID%06d", index)
    }
}

/// Reads and verifies the XML signatures of an ODT package (OF-E02): the signature over SignedInfo and
/// the digest of every referenced part. The chain is not evaluated.
public enum OdtSignatureReader {
    /// A package without signatures yields an empty list.
    /// - Throws: `RegletError.validation` if the file is not a readable package.
    public static func read(_ package: [UInt8]) throws -> [OdtSignatureInfo] {
        try ReaderGuard.run("ODT signature") {
            let zip = try ZipReader(package)
            var total = 0
            for entry in zip.allEntries {
                total += entry.uncompressedSize
                guard total <= ReaderGuard.maxDecodedBytes else {
                    throw RegletError.validation("ODT signature: the package exceeds the decoded size limit.")
                }
            }
            var parts: [String: [UInt8]] = [:]
            for entry in zip.allEntries where !entry.name.hasSuffix("/") { parts[entry.name] = try zip.read(entry) }
            guard let file = parts[OdtSignatureWriter.signaturePartName] else { return [] }
            let document: XmlElement
            do { document = try XmlPullParser.parse(file) } catch {
                return [OdtSignatureInfo(problems: ["The signature part is not well-formed XML: \(error)"])]
            }
            return document.descendantsAndSelf().filter {
                $0.name.namespace == XmlDsig.namespace && $0.name.localName == "Signature"
            }.map { verify($0, parts) }
        }
    }

    private static func verify(_ signature: XmlElement, _ parts: [String: [UInt8]]) -> OdtSignatureInfo {
        let ds = XmlDsig.namespace
        var info = OdtSignatureInfo()
        let certificate = XmlDsig.certificates(of: signature).first
        info.certificate = certificate
        guard let signedInfo = signature.firstElement(ds, "SignedInfo"),
              let value = signature.firstElement(ds, "SignatureValue")?.text, !value.isEmpty else {
            info.problems.append("The signature has no SignedInfo or SignatureValue.")
            return info
        }
        if let certificate {
            switch XmlDsig.checkValue(signedInfo, value, certificate) {
            case .valid: break
            case .invalid: info.problems.append("The SignedInfo signature is not valid.")
            case .notBase64: info.problems.append("The SignatureValue is not valid base64.")
            case .noRsaKey: info.problems.append("The signature has no RSA certificate.")
            }
        } else {
            info.problems.append("The signature has no RSA certificate.")
        }

        for reference in signedInfo.elements(ds, "Reference") {
            guard let uri = reference.attribute("", "URI"), !uri.isEmpty, !uri.hasPrefix("#") else {
                info.problems.append("The reference '\(reference.attribute("", "URI") ?? "")' is not supported.")
                continue
            }
            info.signedParts.append(uri)
            guard var data = parts[uri] else {
                info.problems.append("The signed part '\(uri)' is missing.")
                continue
            }
            let canonical = reference.elements(ds, "Transforms").flatMap { $0.elements(ds, "Transform") }
                .contains { $0.attribute("", "Algorithm") == XmlDsig.canonicalization }
            if canonical {
                guard let root = try? XmlPullParser.parse(data) else {
                    info.problems.append("The signed part '\(uri)' is not well-formed XML.")
                    continue
                }
                data = XmlCanonicalizer.canonicalize(root)
            }
            if reference.firstElement(ds, "DigestValue")?.text != XmlDsig.digest(data) {
                info.problems.append("The digest of '\(uri)' is not valid.")
            }
        }
        info.isValid = info.problems.isEmpty
        return info
    }
}
