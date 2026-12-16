import RegletCore
import RegletXml

/// The date styles of a package (`number:date-style`) as Word date pictures, so a date field keeps how the document
/// shows it (`DateField.format`).
enum OdtDates {
    private static let number = OdtNamespaces.number

    /// The pictures of the date styles of the parts, by style name; content.xml wins over styles.xml.
    static func read(_ content: XmlElement?, _ styles: XmlElement?) -> [String: String] {
        var result: [String: String] = [:]
        for root in [styles, content] {
            for dateStyle in root?.descendants(number, "date-style") ?? [] {
                if let name = dateStyle.attribute(OdtNamespaces.style, "name"), let picture = pictureOf(dateStyle) {
                    result[name] = picture
                }
            }
        }
        return result
    }

    /// The Word picture of a date style, or nil when it uses a part Word has no picture for (era, quarter, week) or
    /// is too long.
    static func pictureOf(_ dateStyle: XmlElement) -> String? {
        let twelveHours = dateStyle.firstElement(number, "am-pm") != nil
        var picture = ""
        for part in dateStyle.elements where part.name.namespace == number {
            let isLong = part.attribute(number, "style") == "long"
            switch part.name.localName {
            case "day": picture += isLong ? "dd" : "d"
            case "month":
                picture += part.attribute(number, "textual") == "true"
                    ? (isLong ? "MMMM" : "MMM") : (isLong ? "MM" : "M")
            case "year": picture += isLong ? "yyyy" : "yy"
            case "day-of-week": picture += isLong ? "dddd" : "ddd"
            case "hours": picture += twelveHours ? (isLong ? "hh" : "h") : (isLong ? "HH" : "H")
            case "minutes": picture += isLong ? "mm" : "m"
            case "seconds": picture += isLong ? "ss" : "s"
            case "am-pm": picture += "AM/PM"
            case "text":
                // Literal text: letters in single quotes (a letter is a date part in a picture); none for a quote.
                let text = part.allText
                if text.contains("'") || text.contains("\"") { return nil }
                picture += text.contains(where: \.isLetter) ? "'" + text + "'" : text
            default: return nil
            }
        }
        return !picture.isEmpty && picture.utf16.count <= DatePicture.maxLength ? picture : nil
    }
}
