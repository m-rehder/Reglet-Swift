import Foundation
import Reglet
import RegletCore

// Minimal example: writes a small document to DOCX, ODT and PDF.
let document = try PortableDocumentBuilder()
    .metadata(title: "Minimal", author: "Reglet")
    .heading("Hello", level: 1)
    .paragraph("A minimal example.")
    .build()

let directory = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : FileManager.default.currentDirectoryPath
try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)

for extensionName in ["docx", "odt", "pdf"] {
    let path = (directory as NSString).appendingPathComponent("minimal.\(extensionName)")
    _ = try DocumentWriter.write(document, toFile: path)
    print("written: \(path)")
}
