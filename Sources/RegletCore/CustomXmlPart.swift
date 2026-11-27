import Foundation
import RegletXml

/// An application-defined XML document that travels with the document (DOCX `customXml/itemN.xml`,
/// for example the data content controls are bound to). Only DOCX stores it; ODT and PDF ignore it.
public struct CustomXmlPart: Hashable, Sendable {
    /// The XML text of the part.
    public let xml: String
    /// The store item id (a GUID such as `{1B3C…}`); nil derives a stable one from the content.
    public let itemId: String?

    /// - Throws: `RegletError.invalidArgument` if the XML is not well-formed or the id is not a GUID.
    public init(xml: String, itemId: String? = nil) throws {
        guard !xml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The custom XML part is empty.")
        }
        do { _ = try XmlPullParser.parse(Array(xml.utf8)) } catch {
            throw RegletError.invalidArgument("The custom XML part is not well-formed: \(error)")
        }
        if let itemId, UUID(uuidString: itemId.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))) == nil {
            throw RegletError.invalidArgument("The item id must be a GUID.")
        }
        self.xml = xml
        self.itemId = itemId
    }
}
