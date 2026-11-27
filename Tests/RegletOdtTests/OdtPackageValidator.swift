import Foundation
import RegletCore
import RegletXml

/// A subset validator for the produced ODT packages: mimetype rule, required
/// parts, manifest coverage, root elements and XML well-formedness.
enum OdtPackageValidator {
    static let mimeType = "application/vnd.oasis.opendocument.text"

    private static let requiredParts = [
        "mimetype", "META-INF/manifest.xml", "content.xml", "styles.xml", "meta.xml",
    ]

    static func validate(_ package: [UInt8]) -> [String] {
        var errors: [String] = []
        validateMimeType(&errors, package)

        let reader: ZipReader
        do {
            reader = try ZipReader(package)
        } catch {
            errors.append("Not a valid ZIP package: \(error)")
            return errors
        }

        let names = Set(reader.allEntries.map { $0.name })
        for part in requiredParts where !names.contains(part) {
            errors.append("Required part missing: \(part)")
        }

        var documents: [String: XmlElement] = [:]
        for entry in reader.allEntries where entry.name.hasSuffix(".xml") {
            do {
                let bytes = try reader.read(entry)
                documents[entry.name] = try XmlPullParser.parse(bytes)
            } catch {
                errors.append("XML fehlerhaft: \(entry.name) (\(error))")
            }
        }

        validateManifest(&errors, names: names, documents: documents)

        if let content = documents["content.xml"],
           !(content.name.namespace == OdtNamespace.office && content.name.localName == "document-content") {
            errors.append("content.xml has no office:document-content as root.")
        }

        return errors
    }

    private enum OdtNamespace {
        static let manifest = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"
        static let office = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"
    }

    private static func validateMimeType(_ errors: inout [String], _ package: [UInt8]) {
        func u16(_ offset: Int) -> UInt16 {
            UInt16(package[offset]) | (UInt16(package[offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(package[offset]) | (UInt32(package[offset + 1]) << 8)
                | (UInt32(package[offset + 2]) << 16) | (UInt32(package[offset + 3]) << 24)
        }

        guard package.count >= 30, u32(0) == 0x0403_4B50 else {
            errors.append("mimetype is not the first ZIP entry.")
            return
        }

        let method = u16(8)
        let compressedSize = Int(u32(18))
        let nameLength = Int(u16(26))
        let extraLength = Int(u16(28))
        guard 30 + nameLength <= package.count else {
            errors.append("Truncated ZIP local header.")
            return
        }
        let name = String(decoding: package[30..<(30 + nameLength)], as: UTF8.self)

        if name != "mimetype" {
            errors.append("First entry is '\(name)' instead of 'mimetype'.")
        }
        if method != 0 {
            errors.append("mimetype is compressed.")
        }

        let dataStart = 30 + nameLength + extraLength
        guard dataStart + compressedSize <= package.count else {
            errors.append("Truncated mimetype data.")
            return
        }
        let data = String(decoding: package[dataStart..<(dataStart + compressedSize)], as: UTF8.self)
        if data != mimeType {
            errors.append("mimetype content is '\(data)'.")
        }
    }

    private static func validateManifest(
        _ errors: inout [String], names: Set<String>, documents: [String: XmlElement]
    ) {
        guard let manifest = documents["META-INF/manifest.xml"] else {
            errors.append("Manifest is missing or invalid.")
            return
        }

        let namespace = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"
        let listed = Set(
            manifest.elements(namespace, "file-entry")
                .compactMap { $0.attribute(namespace, "full-path") })

        for name in names where name != "mimetype" && name != "META-INF/manifest.xml" {
            if !listed.contains(name) {
                errors.append("Manifest does not list \(name).")
            }
        }

        if !listed.contains("/") {
            errors.append("Manifest root entry missing.")
        }
    }
}
