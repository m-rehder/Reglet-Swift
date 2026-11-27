import Foundation
import RegletCore
import RegletXml

/// A subset validator for the produced DOCX packages: required parts, content
/// types, relationships, unique IDs and XML well-formedness.
enum DocxPackageValidator {
    private static let contentTypesNamespace =
        "http://schemas.openxmlformats.org/package/2006/content-types"
    private static let relationshipsNamespace =
        "http://schemas.openxmlformats.org/package/2006/relationships"

    private static let requiredParts = [
        "[Content_Types].xml", "_rels/.rels", "word/document.xml",
        "word/_rels/document.xml.rels",
    ]

    static func validate(_ package: [UInt8]) -> [String] {
        var errors: [String] = []
        let reader: ZipReader
        do {
            reader = try ZipReader(package)
        } catch {
            errors.append("Not a valid ZIP package: \(error)")
            return errors
        }

        let entries = Dictionary(reader.allEntries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for part in requiredParts where entries[part] == nil {
            errors.append("Required part missing: \(part)")
        }

        var documents: [String: XmlElement] = [:]
        for entry in reader.allEntries
        where entry.name.hasSuffix(".xml") || entry.name.hasSuffix(".rels") {
            do {
                documents[entry.name] = try XmlPullParser.parse(try reader.read(entry))
            } catch {
                errors.append("XML fehlerhaft: \(entry.name) (\(error))")
            }
        }

        validateContentTypes(&errors, entries: entries, documents: documents)
        validateRelationships(&errors, entries: entries, documents: documents)
        return errors
    }

    private static func validateContentTypes(
        _ errors: inout [String],
        entries: [String: ZipEntry],
        documents: [String: XmlElement]
    ) {
        guard let contentTypes = documents["[Content_Types].xml"] else {
            errors.append("Content types are missing or invalid.")
            return
        }

        let defaults = Set(
            contentTypes.elements(contentTypesNamespace, "Default")
                .compactMap { $0.attribute("", "Extension")?.lowercased() })
        let overrides = Set(
            contentTypes.elements(contentTypesNamespace, "Override")
                .compactMap { $0.attribute("", "PartName") })

        for name in entries.keys where name != "[Content_Types].xml" {
            if overrides.contains("/" + name) { continue }
            // Mimic .NET's Path.GetExtension: the text after the last '.' that
            // follows the last path separator (so ".rels" is an extension).
            let fileExtension = pathExtension(name)
            if !defaults.contains(fileExtension.lowercased()) {
                errors.append("No content type for \(name)")
            }
        }
    }

    private static func validateRelationships(
        _ errors: inout [String],
        entries: [String: ZipEntry],
        documents: [String: XmlElement]
    ) {
        for (name, document) in documents where name.hasSuffix(".rels") {
            var ids = Set<String>()
            let baseDirectory = relsBaseDirectory(name)

            for relationship in document.elements(relationshipsNamespace, "Relationship") {
                let id = relationship.attribute("", "Id") ?? ""
                if !ids.insert(id).inserted {
                    errors.append("Duplicate relationship ID in \(name): \(id)")
                }

                if (relationship.attribute("", "TargetMode") ?? "").lowercased() == "external" {
                    continue
                }

                let target = relationship.attribute("", "Target") ?? ""
                let resolved = resolveTarget(baseDirectory, target)
                if entries[resolved] == nil {
                    errors.append("Relationship target missing (\(name)): \(target)")
                }
            }
        }
    }

    /// The extension as .NET's `Path.GetExtension` computes it (including the
    /// leading dot; empty when there is none after the last separator).
    private static func pathExtension(_ name: String) -> String {
        let lastDot = name.lastIndex(of: ".")
        let lastSlash = name.lastIndex(of: "/")
        if let lastDot, lastSlash == nil || lastSlash! < lastDot {
            return String(name[name.index(after: lastDot)...])
        }
        return ""
    }

    private static func relsBaseDirectory(_ relsName: String) -> String {
        if relsName == "_rels/.rels" { return "" }
        // "<dir>/_rels/<file>.rels" → source part "<dir>/<file>"; base is its directory.
        let marker = "/_rels/"
        guard let range = relsName.range(of: marker, options: .backwards) else { return "" }
        let sourcePart = String(relsName[..<range.lowerBound]) + "/"
            + String(relsName[range.upperBound...].dropLast(".rels".count))
        guard let slash = sourcePart.lastIndex(of: "/") else { return "" }
        return String(sourcePart[...slash])
    }

    private static func resolveTarget(_ baseDirectory: String, _ target: String) -> String {
        var segments: [String] = []
        for segment in (baseDirectory + target).split(separator: "/", omittingEmptySubsequences: false) {
            switch segment {
            case "", ".":
                continue
            case "..":
                if !segments.isEmpty { segments.removeLast() }
            default:
                segments.append(String(segment))
            }
        }
        return segments.joined(separator: "/")
    }
}
