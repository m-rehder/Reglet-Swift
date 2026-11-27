import RegletCore
import RegletXml

/// ODF packages (ODF 1.3 part 2): the mimetype entry first, stored and without an extra field; the manifest
/// listing every file and only existing ones, with the package's media type; every XML part well-formed;
/// content, styles, meta and settings parts and the manifest valid against the ODF 1.3 or 1.4 RELAX NG
/// schema (foreign markup removed first).
enum OdfValidator {
    private static let manifest = "META-INF/manifest.xml"
    private static let m = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"
    private static let office = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"

    static func validate(_ data: [UInt8], _ zip: ZipReader, _ issues: IssueList, _ isCancelled: () -> Bool) throws -> String {
        var mimetype: String?
        if let entry = zip.allEntries.first(where: { $0.name == "mimetype" }), let bytes = try PackageXml.read(zip, entry, issues) {
            mimetype = String(decoding: bytes, as: UTF8.self)
        }
        let format: String
        switch mimetype {
        case "application/vnd.oasis.opendocument.text", "application/vnd.oasis.opendocument.text-template": format = "ODT"
        case "application/vnd.oasis.opendocument.spreadsheet", "application/vnd.oasis.opendocument.spreadsheet-template": format = "ODS"
        case "application/vnd.oasis.opendocument.presentation": format = "ODP"
        case "application/vnd.oasis.opendocument.graphics": format = "ODG"
        default: format = "ODF"
        }
        issues.format = format
        try checkMimetypeEntry(data, mimetype, issues)
        var files: [String: ZipEntry] = [:]
        for entry in zip.allEntries where !entry.name.hasSuffix("/") {
            if files[entry.name] == nil {
                files[entry.name] = entry
            } else {
                try issues.error("[package]", nil, "The entry '\(entry.name)' occurs twice in the package.")
            }
        }
        var encrypted: Set<String> = []
        if let manifestEntry = files[manifest] {
            if let document = try PackageXml.load(zip, manifestEntry, issues) {
                let root = document.root
                try OdfSchemaValidation.validateManifest(document, manifest, issues)
                if root.name.namespace != m || root.name.localName != "manifest" {
                    try issues.error(manifest, document.line(root), "The root element is not manifest:manifest.")
                }
                var listed: Set<String> = []
                for entry in root.elements(m, "file-entry") {
                    let line = document.line(entry)
                    guard let path = entry.attribute(m, "full-path") else {
                        try issues.error(manifest, line, "A file-entry has no manifest:full-path.")
                        continue
                    }
                    listed.insert(path)
                    if entry.firstElement(m, "encryption-data") != nil { encrypted.insert(path) }
                    if path == "/" {
                        if let mimetype, entry.attribute(m, "media-type") != mimetype {
                            try issues.error(manifest, line,
                                "The media type of '/' is '\(entry.attribute(m, "media-type") ?? "")', but the mimetype entry says '\(mimetype)'.")
                        }
                    } else if !path.hasSuffix("/") && files[path] == nil {
                        try issues.error(manifest, line, "The manifest lists '\(path)', which is not in the package.")
                    }
                }
                if !listed.contains("/") { try issues.error(manifest, nil, "The manifest has no entry for the package itself ('/').") }
                for name in files.keys.sorted() where name != "mimetype" && !name.hasPrefix("META-INF/") && !listed.contains(name) {
                    try issues.error(manifest, nil, "'\(name)' is in the package but not in the manifest; LibreOffice reports such a file as corrupt.")
                }
            }
        } else {
            try issues.error("[package]", nil, "The package has no \(manifest).")
        }
        for (name, entry) in files.sorted(by: { $0.key < $1.key })
        where name.lowercased().hasSuffix(".xml") && name != manifest && !encrypted.contains(name) {
            try DocumentValidator.checkCancelled(isCancelled)
            guard let document = try PackageXml.load(zip, entry, issues) else { continue }
            let root = document.root
            if root.name.namespace == office,
               ["document-content", "document-styles", "document-meta", "document-settings"].contains(root.name.localName) {
                try OdfSchemaValidation.validateDocument(document, name, issues)
            }
        }
        return format
    }

    /// The first local file header: the name, the compression method and the extra field length.
    private static func checkMimetypeEntry(_ data: [UInt8], _ mimetype: String?, _ issues: IssueList) throws {
        func u16(_ offset: Int) -> Int { Int(data[offset]) | Int(data[offset + 1]) << 8 }
        guard data.count >= 30, data.starts(with: [0x50, 0x4B, 0x03, 0x04]) else {
            try issues.error("mimetype", nil, "The package does not start with a ZIP entry.")
            return
        }
        let nameLength = u16(26)
        let name = data.count >= 30 + nameLength ? String(decoding: data[30..<(30 + nameLength)], as: UTF8.self) : ""
        guard name == "mimetype" else {
            try issues.error("mimetype", nil, mimetype == nil
                ? "The package has no mimetype entry."
                : "The mimetype entry must be the first in the package, but '\(name)' is.")
            return
        }
        if u16(8) != 0 { try issues.error("mimetype", nil, "The mimetype entry must be stored uncompressed.") }
        if u16(28) != 0 {
            try issues.warning("mimetype", nil, "The mimetype entry has an extra field, which ODF does not allow (most programs still read it).")
        }
        if let mimetype, mimetype.isEmpty || !mimetype.hasPrefix("application/vnd.oasis.opendocument.") {
            try issues.error("mimetype", nil, "'\(mimetype)' is not an ODF media type.")
        }
    }
}

/// The ODF 1.3 and 1.4 RELAX NG schemas (OASIS, embedded unmodified): the document schema for content,
/// styles, meta and settings parts, and the manifest schema. A part declaring version 1.4 is checked against
/// 1.4, any other against 1.3 (the earlier versions' documents are, with few exceptions, valid 1.3). Loaded
/// once each and frozen; each validation derives its patterns in a factory of its own.
enum OdfSchemaValidation {
    private final class Loaded {
        let schema: Result<RngSchema, Error>
        init(_ file: String) {
            schema = Result {
                guard let url = Bundle.module.url(forResource: file, withExtension: "rng", subdirectory: "Schemas") else {
                    throw ValidatorSchemaError("The schema \(file) is not embedded.")
                }
                return try RngSchema(try XmlPullParser.parse(Array(try Data(contentsOf: url))))
            }
        }
    }

    /// The patterns of the ODF 1.3 document schema (a test sees that validations do not grow it).
    static var document13PatternCount: Int { (try? document13.schema.get())?.patterns.count ?? 0 }

    private static let document13 = Loaded("OpenDocument-v1.3-schema")
    private static let document14 = Loaded("OpenDocument-v1.4-schema")
    private static let manifest13 = Loaded("OpenDocument-v1.3-manifest-schema")
    private static let manifest14 = Loaded("OpenDocument-v1.4-manifest-schema")
    private static let manifestNamespace = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"
    private static let office = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"

    static func validateManifest(_ document: LoadedXml, _ part: String, _ issues: IssueList) throws {
        try validate(document.root.attribute(manifestNamespace, "version") == "1.4" ? manifest14 : manifest13, document, part, issues)
    }

    static func validateDocument(_ document: LoadedXml, _ part: String, _ issues: IssueList) throws {
        try validate(document.root.attribute(office, "version") == "1.4" ? document14 : document13, document, part, issues)
    }

    /// Validates a part. Markup in namespaces the schema does not know is removed first: ODF calls a
    /// document with such foreign markup (LibreOffice's loext, for example) an extended conforming
    /// document when it is valid without it.
    private static func validate(_ loaded: Loaded, _ document: LoadedXml, _ part: String, _ issues: IssueList) throws {
        let schema = try loaded.schema.get()
        removeForeign(document.root, schema.namespaces)
        do {
            try RngValidator(schema) { node, message in try issues.error(part, document.line(node), message) }.validate(document.root)
        } catch is RngPatterns.BudgetExceeded {
            try issues.warning(part, nil, "The part is too complex to check against the schema completely; the check stopped.")
        }
    }

    private static func removeForeign(_ element: XmlElement, _ namespaces: Set<String>) {
        element.children = element.children.filter { node in
            guard case let .element(child) = node else { return true }
            return namespaces.contains(child.name.namespace)
        }
        element.attributes = element.attributes.filter { namespaces.contains($0.name.namespace) }
        element.elements.forEach { removeForeign($0, namespaces) }
    }
}

import Foundation
