import Foundation
import RegletXml

/// The ECMA-376 5th edition Transitional schemas (part 4) and the OPC content-types and relationships
/// schemas (part 2), embedded unmodified (see THIRD-PARTY-NOTICES.md).
enum OoxmlSchemas {
    /// The target namespaces of the embedded schemas.
    static let namespaces: Set<String> = {
        Set(schemaFiles.compactMap { file in
            (try? XmlPullParser.parse(file.bytes))?.attribute("", "targetNamespace")
        })
    }()

    /// The embedded `.xsd` files by name, in name order.
    static let schemaFiles: [(name: String, bytes: [UInt8])] = {
        // Paths, not URLs: on Linux, Foundation's `urls(forResourcesWithExtension:)` gives `NSURL`s.
        let paths = Bundle.module.paths(forResourcesOfType: "xsd", inDirectory: "Schemas")
        return paths.map { URL(fileURLWithPath: $0) }.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { url in
            (try? Data(contentsOf: url)).map { (url.lastPathComponent, Array($0)) }
        }
    }()

    /// The schemas translated for the validator, built once on first use.
    static let set = Result { try XsdSchemaSet(try schemaFiles.map { try XmlPullParser.parse($0.bytes) }) }

    /// Whether a namespace has a schema here.
    static func isKnown(_ uri: String) -> Bool { namespaces.contains(uri) }

    /// Microsoft's Office 2010+ extension namespaces, which Office 2019 understands; their content is not schema-checked.
    static func isOfficeExtension(_ uri: String) -> Bool { uri.hasPrefix("http://schemas.microsoft.com/office/") }
}
