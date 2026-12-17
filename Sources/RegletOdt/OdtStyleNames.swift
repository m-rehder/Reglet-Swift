import Foundation
import RegletCore

/// The ODF name of a model style: a style name must be an NCName, so a character it may not hold (a space, a leading
/// digit as in Word's id "1Char") is written as its hexadecimal code between underscores, as LibreOffice does
/// ("Text_20_body"), with the name itself as `style:display-name`. Mirrors the .NET `OdtStyleNames`.
enum OdtStyleNames {
    static func of(_ name: String) -> String {
        if NumberingDefinition.isNcName(name) { return name }
        var encoded = ""
        for scalar in name.unicodeScalars {
            // "_" before it: the scalar as a later character of a name.
            let allowed = NumberingDefinition.isNcName((encoded.isEmpty ? "" : "_") + String(scalar))
            if allowed {
                encoded.unicodeScalars.append(scalar)
            } else {
                for unit in String(scalar).utf16 { encoded += "_" + String(format: "%02x", Int(unit)) + "_" }
            }
        }
        return encoded
    }

    /// Writes `style:name` and, when the name had to be encoded, `style:display-name`.
    static func write(_ writer: XmlWriter, _ name: String) {
        let encoded = of(name)
        writer.attribute("style", "name", OdtNamespaces.style, encoded)
        if encoded != name { writer.attribute("style", "display-name", OdtNamespaces.style, name) }
    }
}
