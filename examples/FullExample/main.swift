import Foundation
import Reglet
import RegletCore

// Complete example: uses much of the MVP feature set.
let created = ISO8601DateFormatter().date(from: "2026-09-24T00:00:00Z")

let document = try PortableDocumentBuilder()
    .metadata(
        title: "Monatsbericht",
        author: "Example Ltd",
        subject: "Statusbericht",
        keywords: ["bericht", "status"],
        language: "de-DE",
        created: created)
    .page(size: .a4, margins: .normal,
          lineNumbering: try LineNumbering(countBy: 5, distance: Length(points: 14)))
    .heading("September 2026", level: 1)
    .paragraph { p in
        _ = p.text("Status: ").bold("bereit").text(" – seit ").italic("gestern")
    }
    .bulletList("Windows", "macOS", "Linux")
    .numberedList("Planung", "Umsetzung", "Abnahme")
    .table { t in
        _ = t
            .columnWidths([try Length(centimeters: 6), try Length(centimeters: 4)])
            .header("Kennzahl", "Wert")
            .row("Documents", "42")
            .row("Pages", "7")
    }
    .pageBreak()
    .heading("Anhang", level: 2)
    .paragraph("Ende des Berichts.")
    .build()

let directory = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : FileManager.default.currentDirectoryPath
try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)

for extensionName in ["docx", "odt", "pdf"] {
    let path = (directory as NSString).appendingPathComponent("bericht.\(extensionName)")
    let result = try DocumentWriter.write(document, toFile: path)
    print("written: \(path) (warnings: \(result.warnings.count))")
    for warning in result.warnings {
        print("  - \(warning.message)")
    }
}
