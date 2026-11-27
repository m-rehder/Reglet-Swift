import Foundation
import RegletCore
import RegletCrypto

extension DocxPackageBuilder {
    /// Writes each custom XML part with its properties part (`itemProps`) and the relationships.
    static func writeCustomXmlParts(
        _ package: OpcPackageWriter, _ parts: [CustomXmlPart], _ nextRelationshipIndex: inout Int
    ) throws {
        for (index, part) in parts.enumerated() {
            let number = index + 1
            let item = "customXml/item\(number).xml"
            let props = "customXml/itemProps\(number).xml"
            let itemId = part.itemId.map { normalizedGuid($0) } ?? derivedGuid(part.xml)

            try package.addBinaryPart(item, Array(part.xml.utf8))
            package.addOverride(props, DocxConstants.customXmlPropertiesContentType)
            try package.writeXmlPart(props) { writer in
                writer.startElement("ds", "datastoreItem", DocxConstants.customXmlPropertiesNamespace)
                writer.attribute("ds", "itemID", DocxConstants.customXmlPropertiesNamespace, itemId)
                writer.endElement()
            }
            try package.addRelationship(
                item, OpcRelationship("rId1", DocxConstants.customXmlPropertiesRelationship, "itemProps\(number).xml"))
            try package.addRelationship(
                DocxConstants.documentPart,
                OpcRelationship("rId\(nextRelationshipIndex)", DocxConstants.customXmlRelationship, "../" + item))
            nextRelationshipIndex += 1
        }
    }

    private static func normalizedGuid(_ text: String) -> String {
        "{" + (UUID(uuidString: text.trimmingCharacters(in: CharacterSet(charactersIn: "{}")))?.uuidString ?? text) + "}"
    }

    /// The same id as .NET's `new Guid(MD5(xml))`: the first three groups are little-endian there.
    private static func derivedGuid(_ xml: String) -> String {
        let b = MD5.hash(Array(xml.utf8))
        let order = [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15]
        let hex = order.map { String(format: "%02X", b[$0]) }
        return "{" + hex[0..<4].joined() + "-" + hex[4..<6].joined() + "-" + hex[6..<8].joined()
            + "-" + hex[8..<10].joined() + "-" + hex[10..<16].joined() + "}"
    }
}
