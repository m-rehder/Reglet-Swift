import RegletCore

/// Writes `word/numbering.xml`: one abstractNum for bullets, one per numbered
/// list, and the matching num definitions.
enum DocxNumberingWriter {
    typealias Used = [(definition: NumberingDefinition, numId: Int)]

    /// One abstractNum and one num per used definition. ECMA-376 requires all abstractNum
    /// before the num elements.
    static func writeNumbering(_ writer: XmlWriter, _ definitions: Used, abstractNumBase: Int) {
        writer.startElement("w", "numbering", DocxConstants.wordprocessingML)
        for (index, entry) in definitions.enumerated() {
            writeAbstractNum(writer, abstractNumBase + index, entry.definition)
        }
        for (index, entry) in definitions.enumerated() {
            writeNum(writer, entry.numId, abstractNumBase + index)
        }
        writer.endElement()
    }

    static func writeAbstractNum(_ writer: XmlWriter, _ abstractNumId: Int, _ definition: NumberingDefinition) {
        writer.startElement("w", "abstractNum", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "abstractNumId", String(abstractNumId))

        for (level, spec) in definition.levels.enumerated() {
            let isBullet = spec.kind == .bullet
            writer.startElement("w", "lvl", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "ilvl", String(level))
            DocxXml.val(writer, "start", isBullet ? "1" : String(spec.start))
            DocxXml.val(writer, "numFmt", isBullet ? "bullet" : numberFormatName(spec.format))
            if spec.legalNumbering && !isBullet {
                // CT_Lvl: w:isLgl comes before w:suff and w:lvlText.
                DocxXml.empty(writer, "isLgl")
            }
            if spec.suffix != .tab {
                // CT_Lvl: w:suff comes before w:lvlText.
                DocxXml.val(writer, "suff", spec.suffix == .space ? "space" : "nothing")
            }
            DocxXml.val(writer, "lvlText", spec.label ?? (isBullet ? bulletText(level) : ListNumbers.defaultPattern(level)))
            DocxXml.val(writer, "lvlJc", "left")

            writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
            writer.startElement("w", "ind", DocxConstants.wordprocessingML)
            // (rounded half to even, as .NET's Math.Round; held to 32 bits, where .NET's cast saturates instead of trapping)
            DocxXml.wAttribute(writer, "left", Self.twips(ListIndents.left(spec, level)))
            let firstLine = Self.twips(ListIndents.firstLine(spec))
            DocxXml.wAttribute(writer, firstLine < 0 ? "hanging" : "firstLine", abs(firstLine))
            writer.endElement()
            writer.endElement()

            // AJ04: the color and the weight of the number (the run properties of the level).
            if spec.numberColor != nil || spec.numberBold {
                writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
                if spec.numberBold { DocxXml.empty(writer, "b") }
                if let color = spec.numberColor { DocxXml.val(writer, "color", DocxXml.hexColor(color)) }
                writer.endElement()
            }
            writer.endElement()
        }

        writer.endElement()
    }

    static func writeNum(_ writer: XmlWriter, _ numId: Int, _ abstractNumId: Int) {
        writer.startElement("w", "num", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "numId", String(numId))
        writer.startElement("w", "abstractNumId", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "val", String(abstractNumId))
        writer.endElement()
        writer.endElement()
    }

    static func numberFormatName(_ format: ListNumberFormat) -> String {
        switch format {
        case .lowerRoman: return "lowerRoman"
        case .upperRoman: return "upperRoman"
        case .lowerLetter: return "lowerLetter"
        case .upperLetter: return "upperLetter"
        case .decimalZero: return "decimalZero"
        default: return "decimal"
        }
    }

    static func bulletText(_ level: Int) -> String {
        switch level % 3 {
        case 0: return "\u{2022}"
        case 1: return "\u{25E6}"
        default: return "\u{25AA}"
        }
    }

    /// Points as twips, rounded half to even and held to 32 bits (a hostile indent would trap the conversion).
    private static func twips(_ points: Double) -> Int64 {
        let twips = (points * 20).rounded(.toNearestOrEven)
        return twips.isNaN ? 0 : Int64(max(-Double(Int32.max), min(Double(Int32.max), twips)))
    }
}
