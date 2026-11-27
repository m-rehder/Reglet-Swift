import Foundation

/// Internal OPC package writer. Manages ZIP entries, content types,
/// relationships and stable part names.
package final class OpcPackageWriter {
    private struct RelationshipList {
        let sourcePart: String
        var relationships: [OpcRelationship]
    }

    private let archive = ZipWriter()
    private var defaults: [(ext: String, contentType: String)] = []
    private var overrides: [(partName: String, contentType: String)] = []
    private var relationships: [RelationshipList] = []
    private var writtenParts: Set<String> = []
    private var finalized = false

    /// The behavior for characters XML 1.0 forbids in the XML parts (nil: they are rejected).
    private let invalidCharacters: InvalidXmlCharacterBehavior?

    package init(invalidCharacters: InvalidXmlCharacterBehavior? = nil) {
        self.invalidCharacters = invalidCharacters
        addDefault("rels", OpcNamespaces.relationshipsContentType)
        addDefault("xml", "application/xml")
    }

    /// Registers a content type for a file extension.
    package func addDefault(_ ext: String, _ contentType: String) {
        guard !defaults.contains(where: { $0.ext.lowercased() == ext.lowercased() }) else { return }
        defaults.append((ext, contentType))
    }

    /// Registers a content type for a specific part.
    package func addOverride(_ partName: String, _ contentType: String) {
        let normalized = partName.hasPrefix("/") ? partName : "/" + partName
        guard !overrides.contains(where: { $0.partName == normalized }) else { return }
        overrides.append((normalized, contentType))
    }

    @discardableResult
    private func relationshipList(for sourcePart: String) -> Int {
        if let index = relationships.firstIndex(where: { $0.sourcePart == sourcePart }) {
            return index
        }
        relationships.append(RelationshipList(sourcePart: sourcePart, relationships: []))
        return relationships.count - 1
    }

    /// Registers a relationship for a source part (empty = package root).
    /// - Throws: `RegletError.write` if the relationship ID is already
    ///   assigned for the source part.
    package func addRelationship(_ sourcePart: String, _ relationship: OpcRelationship) throws {
        let index = relationshipList(for: sourcePart)
        if relationships[index].relationships.contains(where: { $0.id == relationship.id }) {
            throw RegletError.write(
                "Duplicate relationship id '\(relationship.id)' for part '\(sourcePart)'.")
        }
        relationships[index].relationships.append(relationship)
    }

    /// Ensures that a (possibly empty) .rels part is created for the source part.
    package func ensureRelationshipsPart(_ sourcePart: String) {
        _ = relationshipList(for: sourcePart)
    }

    /// The package parts the registered internal relationships point to.
    package func internalTargets() -> [String] {
        relationships.flatMap { list in
            list.relationships.filter { $0.targetMode != "External" }.map { Self.resolveTarget(list.sourcePart, $0.target) }
        }
    }

    /// The part name a relationship target of `sourcePart` names ("media/a.png" → "word/media/a.png").
    package static func resolveTarget(_ sourcePart: String, _ target: String) -> String {
        let unescaped = target.removingPercentEncoding ?? target
        let start = unescaped.hasPrefix("/") ? "" : sourcePart.lastIndex(of: "/").map { String(sourcePart[...$0]) } ?? ""
        var segments: [Substring] = []
        for segment in (start + unescaped).split(separator: "/", omittingEmptySubsequences: false) {
            if segment == ".." {
                if !segments.isEmpty { segments.removeLast() }
            } else if segment != ".", !segment.isEmpty {
                segments.append(segment)
            }
        }
        return segments.joined(separator: "/")
    }

    /// Whether a part has already been written by the builder.
    package func hasWritten(_ partName: String) -> Bool {
        writtenParts.contains(partName)
    }

    /// Whether the writer reserves a part name itself (the content-types part
    /// and every relationships part of a registered source).
    package func isReserved(_ partName: String) -> Bool {
        partName == "[Content_Types].xml"
            || relationships.contains { Self.relsPartName($0.sourcePart) == partName }
    }

    /// Writes a binary part (e.g. an image) into the package.
    package func addBinaryPart(_ partName: String, _ content: [UInt8]) throws {
        try PackagePath.validate(partName)
        writtenParts.insert(partName)
        try archive.add(partName, content)
    }

    /// Writes a part whose content is produced via an `XmlWriter`.
    package func writeXmlPart(_ partName: String, _ write: (XmlWriter) throws -> Void) throws {
        try PackagePath.validate(partName)
        writtenParts.insert(partName)
        let writer = XmlWriter(invalidCharacters: invalidCharacters)
        try write(writer)
        try archive.add(partName, try writer.bytes())
    }

    /// Writes relationships and content types and finalizes the package,
    /// returning the bytes.
    package func finalize() throws -> [UInt8] {
        precondition(!finalized, "OpcPackageWriter.finalize() called twice.")
        finalized = true
        try writeRelationshipParts()
        try writeContentTypesPart()
        return archive.finalize()
    }

    package static func relsPartName(_ sourcePart: String) -> String {
        if sourcePart.isEmpty {
            return "_rels/.rels"
        }
        if let slash = sourcePart.lastIndex(of: "/") {
            let directory = sourcePart[sourcePart.startIndex...slash]
            let file = sourcePart[sourcePart.index(after: slash)...]
            return "\(directory)_rels/\(file).rels"
        }
        return "_rels/\(sourcePart).rels"
    }

    private func writeRelationshipParts() throws {
        for list in relationships {
            let relsName = Self.relsPartName(list.sourcePart)
            try writeXmlPart(relsName) { writer in
                writer.startElement("", "Relationships", OpcNamespaces.relationships)
                for relationship in list.relationships {
                    writer.startElement("", "Relationship", "")
                    writer.attribute("", "Id", "", relationship.id)
                    writer.attribute("", "Type", "", relationship.type)
                    // A hyperlink target is user text: invalid XML characters
                    // must not break the package.
                    writer.attribute(
                        "", "Target", "",
                        try XmlText.clean(relationship.target, .replace))
                    if let targetMode = relationship.targetMode {
                        writer.attribute("", "TargetMode", "", targetMode)
                    }
                    writer.endElement()
                }
                writer.endElement()
            }
        }
    }

    private func writeContentTypesPart() throws {
        try writeXmlPart("[Content_Types].xml") { writer in
            writer.startElement("", "Types", OpcNamespaces.contentTypes)
            for entry in defaults {
                writer.startElement("", "Default", "")
                writer.attribute("", "Extension", "", entry.ext)
                writer.attribute("", "ContentType", "", entry.contentType)
                writer.endElement()
            }
            for entry in overrides {
                writer.startElement("", "Override", "")
                writer.attribute("", "PartName", "", entry.partName)
                writer.attribute("", "ContentType", "", entry.contentType)
                writer.endElement()
            }
            writer.endElement()
        }
    }
}
