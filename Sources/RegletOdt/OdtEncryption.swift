import Foundation
import RegletCore
import RegletCrypto
import RegletXml

/// ODF 1.3 package encryption (OF-E05): per-file AES-256-CBC with a PBKDF2-derived key, a SHA-256
/// start key and a SHA-256/1K checksum over the compressed plaintext (ODF 1.3 part 2, 3.4 and 4).
public struct OdtEncryptionOptions: Sendable {
    /// The password that opens the document.
    public let password: String
    /// PBKDF2 iterations (default 100000).
    public var iterationCount = 100_000

    /// - Throws: `RegletError.invalidArgument` if the password is empty.
    public init(password: String) throws {
        guard !password.isEmpty else { throw RegletError.invalidArgument("The password is empty.") }
        self.password = password
    }
}

/// The encryption parameters of one ODF file entry (part of the manifest).
struct OdtEncryptionInfo {
    var checksum: String
    var checksumType: String
    var iv: String
    var salt: String
    var iterations: Int
    var keySize: Int
    var startKeySize: Int
    var algorithm: String
    var keyDerivation: String
    var startKeyGeneration: String
}

enum OdtEncryption {
    static let aes256Cbc = "http://www.w3.org/2001/04/xmlenc#aes256-cbc"
    static let aes256CbcManifest = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0#aes256-cbc"
    static let pbkdf2 = "PBKDF2"
    static let pbkdf2Uri = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0#pbkdf2"
    static let sha256 = "http://www.w3.org/2000/09/xmldsig#sha256"
    static let sha1 = "http://www.w3.org/2000/09/xmldsig#sha1"
    static let sha256Manifest = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0#sha256"
    static let sha1Manifest = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0#sha1"
    static let sha256Checksum = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0#sha256-1k"
    static let sha1Checksum = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0#sha1-1k"
    /// The highest PBKDF2 iteration count of one entry (LibreOffice writes 100,000), like .NET.
    static let maxIterations = 1_000_000
    /// The highest iteration count over all entries of a package (50 entries at the maximum).
    static let maxTotalIterations = 50_000_000
    private static let manifest = OdtNamespaces.manifest

    /// Encrypts one part; returns the ciphertext, the plain size and the manifest parameters.
    static func encrypt(_ plain: [UInt8], _ options: OdtEncryptionOptions) throws -> (cipher: [UInt8], plainSize: Int, info: OdtEncryptionInfo) {
        guard (1...maxIterations).contains(options.iterationCount) else {
            throw RegletError.invalidArgument("The iteration count must be between 1 and 1,000,000.")
        }
        let compressed = try DeflateCompressor.compress(plain)
        let checksum = Data(SHA256.hash(Array(compressed.prefix(1024)))).base64EncodedString()
        let salt = Hmac.randomBytes(16)
        let iv = Hmac.randomBytes(16)
        let startKey = SHA256.hash(Array(options.password.utf8))
        let key = Hmac.pbkdf2(.sha1, password: startKey, salt: salt, iterations: options.iterationCount, length: 32)
        let cipher = try AES.encryptCBC(key: key, iv: iv, plaintext: compressed, padding: .pkcs7)
        let info = OdtEncryptionInfo(
            checksum: checksum, checksumType: sha256Checksum, iv: Data(iv).base64EncodedString(),
            salt: Data(salt).base64EncodedString(), iterations: options.iterationCount, keySize: 32,
            startKeySize: startKey.count, algorithm: aes256Cbc, keyDerivation: pbkdf2, startKeyGeneration: sha256)
        return (cipher, plain.count, info)
    }

    /// Decrypts one part and verifies its checksum.
    /// - Throws: `RegletError.validation` if the parameters are unsupported or the password is wrong.
    static func decrypt(_ cipher: [UInt8], _ data: XmlElement, password: String) throws -> [UInt8] {
        let info = parseInfo(data)
        guard info.algorithm == aes256Cbc || info.algorithm == aes256CbcManifest else {
            throw RegletError.validation("ODT encryption algorithm '\(info.algorithm)' is not supported.")
        }
        guard info.keyDerivation == pbkdf2 || info.keyDerivation == pbkdf2Uri else {
            throw RegletError.validation("ODT key derivation '\(info.keyDerivation)' is not supported.")
        }
        guard let salt = Data(base64Encoded: info.salt), let iv = Data(base64Encoded: info.iv),
              let expected = Data(base64Encoded: info.checksum), iv.count == 16 else {
            throw RegletError.validation("The ODT encryption data is malformed.")
        }
        // A hostile iteration count would stall the key derivation.
        guard info.iterations > 0, info.iterations <= maxIterations, info.keySize == 32 else {
            throw RegletError.validation("The ODT encryption data states unsupported key parameters.")
        }
        var startKey = try self.startKey(password, info.startKeyGeneration)
        if info.startKeySize > 0, startKey.count > info.startKeySize { startKey = Array(startKey.prefix(info.startKeySize)) }
        let key = Hmac.pbkdf2(.sha1, password: startKey, salt: [UInt8](salt), iterations: info.iterations, length: info.keySize)

        let compressed: [UInt8]
        do { compressed = try AES.decryptCBC(key: key, iv: [UInt8](iv), ciphertext: cipher, padding: .pkcs7) } catch {
            throw RegletError.validation("The ODT password is wrong or the file is damaged.")
        }
        let head = Array(compressed.prefix(1024))
        let actual: [UInt8]
        switch info.checksumType {
        case sha256Checksum: actual = SHA256.hash(head)
        case sha1Checksum, "SHA1/1K": actual = HashAlgorithm.sha1.hash(head)
        default: throw RegletError.validation("ODT checksum type '\(info.checksumType)' is not supported.")
        }
        guard Hmac.equal([UInt8](expected), actual) else {
            throw RegletError.validation("The ODT password is wrong or the file is damaged.")
        }
        do { return try DeflateInflater.inflate(compressed) } catch {
            throw RegletError.validation("The ODT password is wrong or the file is damaged.")
        }
    }

    /// The decrypted package, or nil when the package is not encrypted. The manifest is rewritten
    /// without encryption data, so the reader and the preserved source see a plain ODF package.
    /// - Throws: `RegletError.validation` if a password is required or wrong.
    static func tryDecryptPackage(_ source: [UInt8], password: String?) throws -> [UInt8]? {
        let zip = try ZipReader(source)
        guard let manifestBytes = try zip.read("META-INF/manifest.xml") else { return nil }
        let root = try XmlPullParser.parse(manifestBytes)

        var encrypted: [String: XmlElement] = [:]
        for entry in root.descendants(manifest, "file-entry") {
            if let name = entry.attribute(manifest, "full-path"), let data = entry.firstElement(manifest, "encryption-data") {
                encrypted[name] = data
            }
        }
        if encrypted.isEmpty { return nil }
        // The manifest sets the PBKDF2 cost of every entry: bound the total before deriving any key.
        guard encrypted.values.reduce(0, { $0 + min(max(0, parseInfo($1).iterations), maxTotalIterations + 1) }) <= maxTotalIterations else {
            throw RegletError.validation("The ODT key derivation exceeds \(maxTotalIterations) iterations in total.")
        }
        guard let password, !password.isEmpty else {
            throw RegletError.validation("The ODT file is encrypted; a password is required.")
        }

        // The plain manifest: the file entries without size and encryption data.
        let plainManifest = XmlWriter()
        plainManifest.startElement("manifest", "manifest", manifest)
        plainManifest.attribute("manifest", "version", manifest, root.attribute(manifest, "version") ?? "1.3")
        for entry in root.descendants(manifest, "file-entry") {
            plainManifest.startElement("manifest", "file-entry", manifest)
            for attribute in entry.attributes where attribute.name.namespace == manifest && attribute.name.localName != "size" {
                plainManifest.attribute("manifest", attribute.name.localName, manifest, attribute.value)
            }
            plainManifest.endElement()
        }
        plainManifest.endElement()

        let output = ZipWriter()
        if let mime = try zip.read("mimetype") { try output.add("mimetype", mime, store: true) }
        try output.add("META-INF/manifest.xml", try plainManifest.bytes())
        var remaining = ReaderGuard.maxDecodedBytes
        for entry in zip.allEntries where !entry.name.hasSuffix("/") && entry.name != "mimetype" && entry.name != "META-INF/manifest.xml" {
            var data = try zip.read(entry, limit: remaining)
            if let info = encrypted[entry.name] { data = try decrypt(data, info, password: password) }
            remaining -= data.count
            guard remaining >= 0 else {
                throw RegletError.validation("ODT: the decrypted package exceeds the decoded size limit.")
            }
            try output.add(entry.name, data)
        }
        return output.finalize()
    }

    private static func parseInfo(_ data: XmlElement) -> OdtEncryptionInfo {
        let algorithm = data.firstElement(manifest, "algorithm")
        let derivation = data.firstElement(manifest, "key-derivation")
        let startKey = data.firstElement(manifest, "start-key-generation")
        return OdtEncryptionInfo(
            checksum: data.attribute(manifest, "checksum") ?? "",
            checksumType: data.attribute(manifest, "checksum-type") ?? sha256Checksum,
            iv: algorithm?.attribute(manifest, "initialisation-vector") ?? "",
            salt: derivation?.attribute(manifest, "salt") ?? "",
            iterations: derivation?.attribute(manifest, "iteration-count").flatMap { Int($0) } ?? 1024,
            keySize: derivation?.attribute(manifest, "key-size").flatMap { Int($0) } ?? 32,
            startKeySize: startKey?.attribute(manifest, "key-size").flatMap { Int($0) } ?? 0,
            algorithm: algorithm?.attribute(manifest, "algorithm-name") ?? aes256Cbc,
            keyDerivation: derivation?.attribute(manifest, "key-derivation-name") ?? pbkdf2,
            startKeyGeneration: startKey?.attribute(manifest, "start-key-generation-name") ?? sha256)
    }

    private static func startKey(_ password: String, _ algorithm: String) throws -> [UInt8] {
        switch algorithm {
        case sha256, sha256Manifest: return SHA256.hash(Array(password.utf8))
        case sha1, sha1Manifest: return HashAlgorithm.sha1.hash(Array(password.utf8))
        default: throw RegletError.validation("ODT start-key algorithm '\(algorithm)' is not supported.")
        }
    }
}
