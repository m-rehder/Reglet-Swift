import Foundation
import RegletCore
import RegletCrypto

/// PDF/A-specific components (phase R): OutputIntent with ICC profile,
/// attachments (`/EmbeddedFile`, R03) and a stable document ID for the trailer.
enum PdfAWriter {
    /// Writes the ICC profile and the OutputIntent and returns its object number.
    static func writeOutputIntent(
        _ file: PdfFileWriter, _ options: PdfWriteOptions
    ) throws -> Int {
        let icc = options.iccProfile ?? PdfIccProfile.srgb()
        let iccObject = file.reserveObject()
        file.writeStreamObject(
            iccObject, try PdfStreamCompressor.compress(icc), "/N 3 /Filter /FlateDecode")

        let outputIntent = file.reserveObject()
        file.writeObject(outputIntent) { tokens in
            tokens.writeDictionary { intent in
                intent.writeName("Type"); intent.writeName("OutputIntent")
                intent.writeName("S"); intent.writeName("GTS_PDFA1")
                intent.writeName("OutputConditionIdentifier")
                intent.writeLiteralString("sRGB IEC61966-2.1")
                intent.writeName("Info")
                intent.writeLiteralString("sRGB IEC61966-2.1")
                intent.writeName("DestOutputProfile")
                intent.writeReference(iccObject)
            }
        }

        return outputIntent
    }

    /// Writes the attachments as `/EmbeddedFile` and `/Filespec` and returns the
    /// Filespec object numbers as well as the name tree.
    static func writeAttachments(
        _ file: PdfFileWriter, _ attachments: [PdfAttachment]
    ) -> (files: [Int], namesTree: Int) {
        let sorted = attachments.sorted { ordinalLess($0.name, $1.name) }
        var files: [Int] = []
        for attachment in sorted {
            let embedded = file.reserveObject()
            let data = attachment.data
            file.writeStreamObject(
                embedded, data,
                "/Type /EmbeddedFile /Subtype /" + escapeName(attachment.mimeType)
                    + " /Params << /Size " + String(data.count) + " >>")

            let filespec = file.reserveObject()
            file.writeObject(filespec) { tokens in
                tokens.writeDictionary { spec in
                    spec.writeName("Type"); spec.writeName("Filespec")
                    spec.writeName("F"); spec.writeLiteralString(attachment.name)
                    spec.writeName("UF"); spec.writeLiteralString(attachment.name)
                    if let description = attachment.description, !description.isEmpty {
                        spec.writeName("Desc"); spec.writeLiteralString(description)
                    }
                    spec.writeName("AFRelationship")
                    spec.writeName(attachment.relationship.isEmpty ? "Data" : attachment.relationship)
                    spec.writeName("EF")
                    spec.writeDictionary { ef in
                        ef.writeName("F"); ef.writeReference(embedded)
                        ef.writeName("UF"); ef.writeReference(embedded)
                    }
                }
            }

            files.append(filespec)
        }

        let namesTree = file.reserveObject()
        file.writeObject(namesTree) { tokens in
            tokens.writeDictionary { tree in
                tree.writeName("Names")
                tree.writeArray { names in
                    for (index, item) in sorted.enumerated() {
                        names.writeLiteralString(item.name)
                        names.writeReference(files[index])
                    }
                }
            }
        }

        return (files, namesTree)
    }

    /// Stable document ID from the metadata (two 16-byte values for the trailer).
    static func documentId(_ metadata: DocumentMetadata) -> (original: [UInt8], changing: [UInt8]) {
        let seed = [
            metadata.title ?? "",
            metadata.author ?? "",
            metadata.subject ?? "",
            metadata.language ?? "",
            metadata.created.map(isoTimestamp) ?? "",
        ].joined(separator: "\u{1F}")

        let original = Array(SHA256.hash(Array(seed.utf8)).prefix(16))
        let changing = Array(SHA256.hash(original).prefix(16))
        return (original, changing)
    }

    /// Round-trip format of a `DateTimeOffset` (".NET `"O"`"): seven fractional
    /// digits and a numeric offset. `Date` carries no offset, so UTC is used.
    static func isoTimestamp(_ value: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let seconds = value.timeIntervalSince1970
        let whole = seconds.rounded(.down)
        // .NET ticks are 100 ns; the "O" format prints the first seven digits.
        var ticks = Int(((seconds - whole) * 10_000_000).rounded())
        if ticks < 0 { ticks = 0 }
        if ticks >= 10_000_000 { ticks = 9_999_999 }
        return formatter.string(from: value) + "." + String(format: "%07d", ticks) + "+00:00"
    }

    private static func escapeName(_ mimeType: String) -> String {
        var builder: [UInt8] = []
        for value in Array(mimeType.utf8) {
            if isRegularNameCharacter(value) {
                builder.append(value)
            } else {
                builder.append(contentsOf: Array(String(format: "#%02X", value).utf8))
            }
        }
        return String(decoding: builder, as: UTF8.self)
    }

    /// Ordinal (code-unit) string comparison, matching .NET `StringComparer.Ordinal`.
    private static func ordinalLess(_ left: String, _ right: String) -> Bool {
        let a = Array(left.utf16)
        let b = Array(right.utf16)
        for index in 0..<min(a.count, b.count) where a[index] != b[index] {
            return a[index] < b[index]
        }
        return a.count < b.count
    }

    private static func isRegularNameCharacter(_ value: UInt8) -> Bool {
        guard value > 32, value < 127 else { return false }
        switch value {
        case UInt8(ascii: "#"), UInt8(ascii: "%"), UInt8(ascii: "("), UInt8(ascii: ")"),
             UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "["), UInt8(ascii: "]"),
             UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "/"), UInt8(ascii: "*"):
            return false
        default:
            return true
        }
    }
}
