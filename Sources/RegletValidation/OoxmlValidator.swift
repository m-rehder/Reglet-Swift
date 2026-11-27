import RegletCore
import RegletXml

/// Office Open XML packages: part names, content types, relationships and their targets, well-formed XML and
/// the ECMA-376 Transitional schemas after markup compatibility.
enum OoxmlValidator {
    private static let package = "[package]"
    private static let contentTypesPart = "[Content_Types].xml"
    private static let officeDocument = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"
    private static let contentTypes = "http://schemas.openxmlformats.org/package/2006/content-types"
    private static let relationships = "http://schemas.openxmlformats.org/package/2006/relationships"

    static func validate(_ zip: ZipReader, _ issues: IssueList, _ isCancelled: () -> Bool) throws -> String {
        issues.format = "OOXML"
        let entries = zip.allEntries.filter { !$0.name.hasSuffix("/") }
        var names: Set<String> = []
        var parts: [String: ZipEntry] = [:]
        for entry in entries {
            let key = entry.name.lowercased()
            if !names.insert(key).inserted {
                try issues.error(package, nil, "The part name '\(entry.name)' occurs twice (part names ignore case).")
            }
            if parts[key] == nil { parts[key] = entry }
            do {
                _ = try PackagePath.validate(entry.name)
            } catch {
                try issues.error(package, nil, "'\(entry.name)' is not a valid part name: \(PackageXml.message(error))")
            }
        }
        let contentType = try readContentTypes(zip, parts, issues)
        let format = try readRelationships(zip, parts, contentType, issues)
        issues.format = format
        for entry in entries {
            try DocumentValidator.checkCancelled(isCancelled)
            let name = entry.name
            if name == contentTypesPart || name.lowercased().hasSuffix(".rels") { continue }
            guard let type = contentType(name) else {
                try issues.error(name, nil, "The part has no content type ([Content_Types].xml has neither a Default for its extension nor an Override for it).")
                continue
            }
            if type.hasSuffix("+xml") || type == "application/xml" || type == "text/xml" {
                try validateXml(zip, entry, issues)
            }
        }
        return format
    }

    private static func validateXml(_ zip: ZipReader, _ entry: ZipEntry, _ issues: IssueList) throws {
        guard let document = try PackageXml.load(zip, entry, issues) else { return }
        // Custom XML, core properties, Office extension parts: no ECMA-376 schema to check them against.
        guard OoxmlSchemas.isKnown(document.root.name.namespace) else { return }
        try MarkupCompatibility.apply(document, entry.name, issues)
        try validateSchema(document, entry.name, issues)
    }

    /// The schema check of a part against the ECMA-376 set (frozen after loading; each check derives its
    /// patterns in a factory of its own).
    static func validateSchema(_ document: LoadedXml, _ part: String, _ issues: IssueList) throws {
        let set = try OoxmlSchemas.set.get()
        do {
            try RngValidator(set) { node, message in try issues.error(part, document.line(node), message) }.validate(document.root)
        } catch is RngPatterns.BudgetExceeded {
            try issues.warning(part, nil, "The part is too complex to check against the schema completely; the check stopped.")
        }
    }

    /// Checks [Content_Types].xml and returns the content type of a part name (nil when it has none).
    private static func readContentTypes(_ zip: ZipReader, _ parts: [String: ZipEntry], _ issues: IssueList) throws -> (String) -> String? {
        guard let entry = parts[contentTypesPart.lowercased()] else {
            try issues.error(package, nil, "The package has no [Content_Types].xml.")
            return { _ in nil }
        }
        guard let document = try PackageXml.load(zip, entry, issues) else { return { _ in nil } }
        try validateSchema(document, contentTypesPart, issues)
        var defaults: [String: String] = [:]
        for element in document.root.elements(contentTypes, "Default") {
            guard let ext = element.attribute("", "Extension"), let type = element.attribute("", "ContentType") else { continue }
            if defaults[ext.lowercased()] == nil { defaults[ext.lowercased()] = type }
        }
        var overrides: [String: String] = [:]
        var overrideNames: [String] = []
        for element in document.root.elements(contentTypes, "Override") {
            guard let partName = element.attribute("", "PartName"), let type = element.attribute("", "ContentType") else { continue }
            let key = String(partName.drop { $0 == "/" }).lowercased()
            if overrides[key] == nil {
                overrides[key] = type
                overrideNames.append(String(partName.drop { $0 == "/" }))
            }
        }
        for name in overrideNames where parts[name.lowercased()] == nil {
            try issues.warning(contentTypesPart, nil, "An Override names the part '/\(name)', which is not in the package.")
        }
        return { name in
            if let type = overrides[name.lowercased()] { return type }
            let file = name.split(separator: "/").last.map(String.init) ?? name
            guard let dot = file.lastIndex(of: ".") else { return nil }
            return defaults[String(file[file.index(after: dot)...]).lowercased()]
        }
    }

    /// Checks every relationships part and its targets; returns the format named by the main part's content type.
    private static func readRelationships(
        _ zip: ZipReader, _ parts: [String: ZipEntry], _ contentType: (String) -> String?, _ issues: IssueList
    ) throws -> String {
        var format = "OOXML"
        if parts["_rels/.rels"] == nil {
            try issues.error(package, nil, "The package has no _rels/.rels, so no program finds its main part.")
        }
        for (_, entry) in parts.sorted(by: { $0.key < $1.key }) where entry.name.lowercased().hasSuffix(".rels") {
            let name = entry.name
            // Searched in the name itself: an index into a lowercased copy may not fit the original.
            guard let folder = name.range(of: "_rels/", options: [.backwards, .caseInsensitive]) else {
                try issues.warning(name, nil, "A relationships part outside a _rels folder is not used by any program.")
                continue
            }
            let source = String(name[..<folder.lowerBound]) + String(name[folder.upperBound...].dropLast(".rels".count))
            if !source.isEmpty && parts[source.lowercased()] == nil {
                try issues.warning(name, nil, "The relationships belong to the part '\(source)', which is not in the package.")
            }
            guard let document = try PackageXml.load(zip, entry, issues) else { continue }
            try validateSchema(document, name, issues)
            var ids: Set<String> = []
            var main = false
            for relationship in document.root.elements(relationships, "Relationship") {
                let id = relationship.attribute("", "Id") ?? ""
                let line = document.line(relationship)
                if !ids.insert(id).inserted { try issues.error(name, line, "The relationship id '\(id)' occurs twice.") }
                guard relationship.attribute("", "TargetMode") != "External", let target = relationship.attribute("", "Target") else { continue }
                let resolved = OpcPackageWriter.resolveTarget(source, String(target.prefix { $0 != "#" }))
                if !resolved.isEmpty && parts[resolved.lowercased()] == nil {
                    try issues.error(name, line, "The relationship '\(id)' points to '\(resolved)', which is not in the package.")
                }
                if source.isEmpty && relationship.attribute("", "Type") == officeDocument {
                    main = true
                    if let type = contentType(resolved) {
                        if type.contains("wordprocessingml") { format = "DOCX" }
                        else if type.contains("spreadsheetml") { format = "XLSX" }
                        else if type.contains("presentationml") { format = "PPTX" }
                    }
                }
            }
            if source.isEmpty && !main {
                try issues.error(name, nil, "The package relationships name no main part (officeDocument).")
            }
        }
        return format
    }
}
