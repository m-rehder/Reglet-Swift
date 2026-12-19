import Foundation
import RegletCore
@_exported import struct RegletCrypto.X509Certificate
@_exported import struct RegletCrypto.RsaPrivateKey
import RegletCrypto
import RegletXml

/// The digital signature of a DOCX package (OF-E02): an OPC signature part with an XML signature
/// (XMLDSig, RSA with SHA-256) over the parts of the package.
public struct DocxSignatureOptions {
    /// The certificate of the signer.
    public var certificate: X509Certificate
    /// The RSA private key of the certificate.
    public var privateKey: RsaPrivateKey
    /// Further certificates of the chain that are embedded in the signature.
    public var additionalCertificates: [X509Certificate] = []
    /// The parts to sign (with a leading slash, `/word/document.xml`); nil signs every part except the
    /// signature plumbing.
    public var parts: [String]?

    /// - Throws: `RegletError.invalidArgument` if the key does not belong to the certificate.
    public init(certificate: X509Certificate, privateKey: RsaPrivateKey) throws {
        guard privateKey.matches(certificate) else {
            throw RegletError.invalidArgument("The private key does not belong to the signature certificate.")
        }
        self.certificate = certificate
        self.privateKey = privateKey
    }
}

/// The result of reading one signature of a DOCX package.
public struct DocxSignatureInfo: Sendable {
    /// The certificate of the signer from the signature (nil when it has none).
    public var certificate: X509Certificate?
    /// The subject of the certificate, for display.
    public var subject: String? { certificate?.subject }
    /// The parts the signature covers, as they are named in the signature.
    public var signedParts: [String] = []
    /// Whether the signature and every digest are valid.
    public var isValid = false
    /// Whether the certificate chains to a trusted root of the read options and is valid now; nil
    /// without trusted roots.
    public var isTrusted: Bool?
    /// The problems of the chain check.
    public var chainProblems: [String] = []
    /// What is wrong with the signature; empty when it is valid.
    public var problems: [String] = []
}

/// The trust settings for reading a DOCX signature. Revocation is never checked (no network).
public struct DocxSignatureReadOptions: Sendable {
    public static let `default` = DocxSignatureReadOptions()
    /// The trusted root certificates. Without them only the signature is checked.
    public var trustedRoots: [X509Certificate] = []
    /// The password of an encrypted DOCX (as Word writes it, Agile Encryption): its signatures are read from the
    /// decrypted package. Nil for a package that is not encrypted; an encrypted one without it is refused.
    public var password: String?
    public init(trustedRoots: [X509Certificate] = [], password: String? = nil) {
        self.trustedRoots = trustedRoots
        self.password = password
    }
}

enum DocxSignatureWriter {
    static let folder = "_xmlsignatures/"
    static let originPart = folder + "origin.sigs"
    static let originRelationshipsPart = folder + "_rels/origin.sigs.rels"
    static let originContentType = "application/vnd.openxmlformats-package.digital-signature-origin"
    static let signatureContentType = "application/vnd.openxmlformats-package.digital-signature-xmlsignature+xml"
    static let originRelationship = "http://schemas.openxmlformats.org/package/2006/relationships/digital-signature/origin"
    static let signatureRelationship = "http://schemas.openxmlformats.org/package/2006/relationships/digital-signature/signature"
    private static let contentTypesNamespace = "http://schemas.openxmlformats.org/package/2006/content-types"
    private static let relationshipsNamespace = "http://schemas.openxmlformats.org/package/2006/relationships"

    static func signaturePart(_ index: Int) -> String { "\(folder)sig\(index).xml" }

    /// Signs the package. A second signature goes next to the existing ones, so an earlier signature
    /// keeps its value (its parts are not changed to add the new one).
    static func sign(_ package: [UInt8], _ options: DocxSignatureOptions, signingTime: Date = Date()) throws -> [UInt8] {
        let zip = try ZipReader(package)
        var entries: [(name: String, data: [UInt8])] = []
        var remaining = ReaderGuard.maxDecodedBytes
        for entry in zip.allEntries where !entry.name.hasSuffix("/") {
            let data = try zip.read(entry, limit: remaining)
            remaining -= data.count
            entries.append((entry.name, data))
        }
        var index = 1
        while entries.contains(where: { $0.name == signaturePart(index) }) { index += 1 }
        let signaturePartName = signaturePart(index)

        // The content types and the relationships gain the signature entries first, so the digests
        // cover what the signed package holds.
        entries = try entries.map { entry in
            switch entry.name {
            case "[Content_Types].xml": return (entry.name, try contentTypes(entry.data, signaturePartName))
            case "_rels/.rels": return (entry.name, try rootRelationships(entry.data))
            case originRelationshipsPart: return (entry.name, try originRelationships(entry.data, index))
            default: return entry
            }
        }

        // One reference per signed part (raw bytes, no transform) and the signed properties (canonical).
        var references: [String] = []
        for part in try selectParts(entries, options) {
            // A reference names the part with a leading slash (ECMA-376 Part 2, 10.2.1.1).
            references.append(XmlDsig.reference(uri: "/" + part.name, digest: XmlDsig.digest(part.data)))
        }
        let propertiesBytes = try XmlDsig.canonical(signedProperties(signingTime))
        references.append(XmlDsig.reference(
            uri: "#idSignedProperties", type: signatureRelationship, digest: XmlDsig.digest(propertiesBytes)))

        // The signed bytes are the canonical form of SignedInfo; the file stores exactly that.
        let signedBytes = try XmlDsig.canonical(XmlDsig.signedInfo(references: references))
        let signature = try options.privateKey.signPkcs1(signedBytes, hash: .sha256)

        let signatureXml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Signature xmlns=\"\(XmlDsig.namespace)\" Id=\"idPackageSignature\">"
            + String(decoding: signedBytes, as: UTF8.self)
            + "<SignatureValue>\(XmlDsig.base64(signature))</SignatureValue>"
            + XmlDsig.keyInfo([options.certificate] + options.additionalCertificates)
            + String(decoding: propertiesBytes, as: UTF8.self) + "</Signature>"

        let output = ZipWriter()
        for entry in entries where entry.name != originPart { try output.add(entry.name, entry.data) }
        try output.add(originPart, Array("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\r\n".utf8))
        try output.add(signaturePartName, Array(signatureXml.utf8))
        if !entries.contains(where: { $0.name == originRelationshipsPart }) {
            try output.add(originRelationshipsPart, try originRelationships(nil, index))
        }
        return output.finalize()
    }

    private static func selectParts(
        _ entries: [(name: String, data: [UInt8])], _ options: DocxSignatureOptions
    ) throws -> [(name: String, data: [UInt8])] {
        if let requested = options.parts, !requested.isEmpty {
            return try requested.map { name in
                let normalized = name.hasPrefix("/") ? String(name.dropFirst()) : name
                guard let entry = entries.first(where: { $0.name == normalized }) else {
                    throw RegletError.validation("The part '\(name)' to sign does not exist in the package.")
                }
                return entry
            }
        }
        // The package plumbing stays out of the signature: a further signature has to change the
        // content types and the relationships, and it must not invalidate this one.
        return entries.filter {
            !$0.name.hasPrefix(folder) && $0.name != "[Content_Types].xml" && $0.name != "_rels/.rels"
        }
    }

    private static func signedProperties(_ time: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return "<Object xmlns=\"\(XmlDsig.namespace)\" Id=\"idSignedProperties\">"
            + "<SignatureProperties xmlns=\"http://schemas.openxmlformats.org/package/2006/digital-signature/signature-properties\""
            + " xmlns:mdssi=\"http://schemas.openxmlformats.org/package/2006/digital-signature\">"
            + "<SignatureProperty Id=\"idSignatureTime\" Target=\"#idPackageSignature\"><mdssi:SignatureTime>"
            + "<mdssi:Format>YYYY-MM-DDThh:mm:ssTZD</mdssi:Format><mdssi:Value>\(formatter.string(from: time))</mdssi:Value>"
            + "</mdssi:SignatureTime></SignatureProperty></SignatureProperties></Object>"
    }

    private static func text(_ data: [UInt8]) -> String { String(decoding: data, as: UTF8.self) }

    private static func contentTypes(_ data: [UInt8], _ signaturePartName: String) throws -> [UInt8] {
        let root = try parse(data, "The package has no content types part.")
        let existing = Set(root.elements(contentTypesNamespace, "Override").compactMap { $0.attribute("", "PartName") })
        var added = ""
        for (name, type) in [(originPart, originContentType), (signaturePartName, signatureContentType)]
        where !existing.contains("/" + name) {
            added += "<Override PartName=\"/\(name)\" ContentType=\"\(type)\"/>"
        }
        return try insert(data, root, added)
    }

    private static func rootRelationships(_ data: [UInt8]) throws -> [UInt8] {
        let root = try parse(data, "The package has no relationships part.")
        if root.elements(relationshipsNamespace, "Relationship").contains(where: { $0.attribute("", "Type") == originRelationship }) {
            return data
        }
        return try insert(data, root,
            "<Relationship Id=\"rIdSignatureOrigin\" Type=\"\(originRelationship)\" Target=\"\(originPart)\"/>")
    }

    private static func originRelationships(_ data: [UInt8]?, _ index: Int) throws -> [UInt8] {
        let target = String(signaturePart(index).dropFirst(folder.count))
        guard let data else {
            return Array(("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
                + "<Relationships xmlns=\"\(relationshipsNamespace)\"><Relationship Id=\"rId1\" "
                + "Type=\"\(signatureRelationship)\" Target=\"\(target)\"/></Relationships>").utf8)
        }
        let root = try parse(data, "The signature origin has no relationships part.")
        let ids = Set(root.elements(relationshipsNamespace, "Relationship").compactMap { $0.attribute("", "Id") })
        var number = 1
        while ids.contains("rId\(number)") { number += 1 }
        return try insert(data, root,
            "<Relationship Id=\"rId\(number)\" Type=\"\(signatureRelationship)\" Target=\"\(target)\"/>")
    }

    private static func parse(_ data: [UInt8], _ message: String) throws -> XmlElement {
        do { return try XmlPullParser.parse(data) } catch { throw RegletError.validation(message) }
    }

    private static func insert(_ data: [UInt8], _ root: XmlElement, _ fragment: String) throws -> [UInt8] {
        guard !fragment.isEmpty else { return data }
        guard let result = XmlDsig.insertIntoRoot(text(data), rootName: root.name.qualifiedName, fragment) else {
            throw RegletError.validation("The package part cannot take a signature entry.")
        }
        return Array(result.utf8)
    }
}

/// Reads and verifies the XML signatures of a DOCX package (OF-E02): the signature over SignedInfo,
/// the digest of every referenced part and of the signed properties and, with trusted roots, the
/// certificate chain. What is checked is what the file proves; trust and revocation stay with the caller.
public enum DocxSignatureReader {
    /// - Throws: `RegletError.validation` if the file is not a readable package.
    public static func read(
        _ package: [UInt8], options: DocxSignatureReadOptions = .default
    ) throws -> [DocxSignatureInfo] {
        try ReaderGuard.run("DOCX signature") {
            var package = package
            // An encrypted DOCX is a compound file; its signatures are in the package inside it.
            if DocxAgileEncryption.isEncrypted(package) {
                guard let password = options.password, !password.isEmpty else {
                    throw RegletError.validation("The DOCX is encrypted; a password is required.")
                }
                package = try DocxAgileEncryption.decrypt(package, password: password)
            }
            let zip = try ZipReader(package)
            var total = 0
            for entry in zip.allEntries {
                total += entry.uncompressedSize
                guard total <= ReaderGuard.maxDecodedBytes else {
                    throw RegletError.validation("DOCX signature: the package exceeds the decoded size limit.")
                }
            }
            var parts: [String: [UInt8]] = [:]
            for entry in zip.allEntries where !entry.name.hasSuffix("/") { parts[entry.name] = try zip.read(entry) }

            return parts.keys.sorted()
                .filter { $0.hasPrefix(DocxSignatureWriter.folder) && $0.hasSuffix(".xml") }
                .map { verify($0, parts[$0]!, parts, options) }
        }
    }

    private static func verify(
        _ partName: String, _ data: [UInt8], _ parts: [String: [UInt8]], _ options: DocxSignatureReadOptions
    ) -> DocxSignatureInfo {
        var info = DocxSignatureInfo()
        let ds = XmlDsig.namespace
        let signature: XmlElement
        do { signature = try XmlPullParser.parse(data) } catch {
            info.problems = ["\(partName): not well-formed XML (\(error))."]
            return info
        }
        guard signature.name.namespace == ds, signature.name.localName == "Signature" else {
            info.problems = ["\(partName): the part holds no ds:Signature."]
            return info
        }
        guard let signedInfo = signature.firstElement(ds, "SignedInfo"),
              let value = signature.firstElement(ds, "SignatureValue")?.text, !value.isEmpty else {
            info.problems = ["\(partName): SignedInfo or SignatureValue is missing."]
            return info
        }

        let embedded = XmlDsig.certificates(of: signature)
        let certificate = embedded.first
        if certificate == nil { info.problems.append("The signature carries no certificate.") }
        info.certificate = certificate

        if let certificate {
            switch XmlDsig.checkValue(signedInfo, value, certificate) {
            case .valid: break
            case .invalid: info.problems.append("\(partName): the signature value does not match SignedInfo.")
            case .notBase64: info.problems.append("\(partName): the signature value is not Base64.")
            case .noRsaKey: info.problems.append("\(partName): the certificate does not have an RSA public key.")
            }
        }

        for reference in signedInfo.elements(ds, "Reference") {
            guard let uri = reference.attribute("", "URI"),
                  let digest = reference.firstElement(ds, "DigestValue")?.text, !digest.isEmpty else {
                info.problems.append("\(partName): a reference has no URI or no digest.")
                continue
            }
            if uri.hasPrefix("#") {
                let id = String(uri.dropFirst())
                guard let target = signature.descendantsAndSelf().first(where: { $0.attribute("", "Id") == id }) else {
                    info.problems.append("\(partName): the signed properties '\(uri)' are missing.")
                    continue
                }
                if XmlDsig.digest(XmlCanonicalizer.canonicalize(target)) != digest.trimmingCharacters(in: .whitespacesAndNewlines) {
                    info.problems.append("\(partName): the digest of the signed properties does not match.")
                }
                // An OPC signature as Word writes it lists the parts in a manifest inside the signed object; only the
                // manifest itself is checked here, so such a signature must not count as valid (like .NET 36b6782).
                if target.descendants(ds, "Manifest").contains(where: { !$0.elements(ds, "Reference").isEmpty }) {
                    info.problems.append("\(partName): the parts listed in the manifest of '\(uri)' cannot be verified (OPC signature with a manifest, as Word writes it).")
                }
                continue
            }
            let name = uri.hasPrefix("/") ? String(uri.dropFirst()) : uri
            guard let content = parts[name] else {
                info.problems.append("\(partName): the signed part '\(uri)' does not exist.")
                continue
            }
            info.signedParts.append(name)
            if XmlDsig.digest(content) != digest.trimmingCharacters(in: .whitespacesAndNewlines) {
                info.problems.append("\(partName): the digest of '\(uri)' does not match the content.")
            }
        }

        // A signature that covers no part of the package proves nothing about the document.
        if info.signedParts.isEmpty {
            info.problems.append("\(partName): the signature covers no part of the package.")
        }

        if let certificate, !options.trustedRoots.isEmpty {
            let issues = CertificateChain.problems(
                for: certificate, embedded: Array(embedded.dropFirst()), roots: options.trustedRoots, at: Date())
            info.isTrusted = issues.isEmpty
            info.chainProblems = issues
        }
        info.isValid = info.problems.isEmpty
        return info
    }
}
