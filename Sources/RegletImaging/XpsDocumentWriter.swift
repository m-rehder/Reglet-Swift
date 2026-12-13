import Foundation
import RegletCore
import RegletCrypto
import RegletFonts
import RegletPdf

/// Writes a document as XPS (ECMA-388), laid out as `PdfDocumentWriter` lays it out (ADR-0053 phase 8): the document is
/// written as PDF into memory and each page translated into an XPS fixed page. Paths, strokes, clips, images, text in
/// TrueType fonts (embedded, or the installed font standing in for a standard one), links and the metadata are carried
/// over as XPS; text in other fonts as its outlines; shadings, patterns, blend modes and soft masks as images.
public enum XpsDocumentWriter {
    /// The painter's device units a point: images that stand in for what XPS cannot draw have 192 pixels an inch, fewer on a
    /// page too large for that within `ResourceLimits.maxImagePixels`.
    private static let deviceScale = 192 / 72.0

    private static let fixedRepresentation = "http://schemas.microsoft.com/xps/2005/06/fixedrepresentation"
    private static let requiredResource = "http://schemas.microsoft.com/xps/2005/06/required-resource"
    private static let xpsNamespace = "http://schemas.microsoft.com/xps/2005/06"
    private static let systemFonts = FontCollection.fromSystem()

    /// Produces the XPS bytes with the PDF writer's warnings (content it could not lay out) and what the XPS leaves out.
    /// `options` are the layout options, as for PDF; encryption, a signature and PDF/A do not apply. The standard fonts the
    /// layout does not embed are drawn with `options.fontCollection` when it has them, else with the installed fonts.
    /// - Throws: the PDF writer's errors; `RegletError.validation` when the laid-out PDF cannot be read back.
    public static func run(
        _ document: PortableDocument, options: PdfWriteOptions = .default, isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteOutput {
        // The pages are translated from the written PDF, which needs no password, signature or PDF/A for that.
        var layout = options
        layout.encryption = nil
        layout.signature = nil
        layout.pdfA = .none
        let written = try PdfDocumentWriter.run(document, options: layout, isCancelled: isCancelled)
        var warnings = written.result.warnings
        let file = try ReaderGuard.run("PDF") { try PdfFile.load(written.data) }
        let data = try translate(file, document.metadata, fonts: layout.fontCollection ?? systemFonts, isCancelled: isCancelled) { message in
            if !warnings.contains(where: { $0.message == message }) { warnings.append(WriteWarning(message)) }
        }
        return WriteOutput(data: data, result: WriteResult(warnings: warnings))
    }

    /// Writes the document as XPS into `output` and returns the warnings.
    @discardableResult
    public static func write(
        _ document: PortableDocument, to output: inout [UInt8], options: PdfWriteOptions = .default, isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        output.append(contentsOf: produced.data)
        return produced.result
    }

    /// Writes the document as XPS to a file.
    @discardableResult
    public static func write(
        _ document: PortableDocument, toFile path: String, options: PdfWriteOptions = .default, isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        do {
            try Data(produced.data).write(to: URL(fileURLWithPath: path))
        } catch {
            throw RegletError.write("Could not write '\(path)': \(error)")
        }
        return produced.result
    }

    /// Translates every page of a PDF into an XPS package; damage that can only come from the file is reported as such.
    static func translate(
        _ file: PdfFile, _ metadata: DocumentMetadata, fonts: FontCollection, isCancelled: @escaping () -> Bool = { false },
        warn: @escaping (String) -> Void
    ) throws -> [UInt8] {
        try ReaderGuard.run("PDF") { try translatePages(file, metadata, fonts, isCancelled, warn) }
    }

    private static func translatePages(
        _ file: PdfFile, _ metadata: DocumentMetadata, _ fonts: FontCollection, _ isCancelled: @escaping () -> Bool, _ warn: @escaping (String) -> Void
    ) throws -> [UInt8] {
        let pages = try PdfPageOperations.collectPages(file)
        if pages.isEmpty { throw RegletError.validation("PDF: the file has no pages.") }
        var pageNumbers: [Int: Int] = [:]
        for (index, entry) in pages.enumerated() where pageNumbers[entry.page] == nil { pageNumbers[entry.page] = index + 1 }

        // Bookmarks (named destinations) and the outline's entries become named elements of their page, which links and the
        // document structure's outline point to.
        var points: [(page: Int, y: Double, name: String)] = []
        func point(_ page: Int, _ y: Double) -> String {
            let name = "Target\(points.count + 1)"
            points.append((page, y, name))
            return name
        }

        var targets: [String: (page: Int, y: Double, name: String)] = [:]
        for (name, pageObject, y) in try PdfPageOperations.collectNamedDestinations(file) {
            if let number = pageNumbers[pageObject], targets[name] == nil { targets[name] = (number, y, point(number, y)) }
        }

        var outline: [(level: Int, title: String, name: String)] = []
        func walk(_ nodes: [PdfPageOperations.OutlineNode], _ level: Int) {
            for node in nodes {
                // An entry without a page of this document is left out; its children move up to its place.
                let number = pageNumbers[node.pageObject]
                if let number { outline.append((level, node.title, point(number, node.y))) }
                walk(node.children, number == nil ? level : level + 1)
            }
        }
        walk(try PdfPageOperations.readOutlineTree(file), 1)

        let package = OpcPackageWriter(invalidCharacters: .replace)
        package.addDefault("fdseq", "application/vnd.ms-package.xps-fixeddocumentsequence+xml")
        package.addDefault("fdoc", "application/vnd.ms-package.xps-fixeddocument+xml")
        package.addDefault("fpage", "application/vnd.ms-package.xps-fixedpage+xml")
        package.addDefault("png", "image/png")
        package.addDefault("ttf", "application/vnd.ms-opentype")
        try package.addRelationship("", OpcRelationship("R1", fixedRepresentation, "/FixedDocumentSequence.fdseq"))
        try writeCoreProperties(package, metadata)
        try package.writeXmlPart("FixedDocumentSequence.fdseq") { writer in
            writer.startElement("", "FixedDocumentSequence", xpsNamespace)
            writer.startElement("", "DocumentReference", xpsNamespace)
            writer.attribute("", "Source", "", "/Documents/1/FixedDocument.fdoc")
            writer.endElement()
            writer.endElement()
        }

        let resources = XpsResources(package)

        // The document's language where it is a language tag, else "und" (undetermined), which XPS asks for when unknown.
        let language = metadata.language.flatMap { tag in
            tag.range(of: "^[A-Za-z]{1,8}(-[A-Za-z0-9]{1,8})*$", options: .regularExpression) != nil && !tag.contains("\n") ? tag : nil
        } ?? "und"
        var sizes: [(width: Double, height: Double)] = []
        for (index, entry) in pages.enumerated() {
            if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
            let number = index + 1
            guard let page = try file.dictionary(.reference(entry.page)) else { throw RegletError.validation("PDF: a page object is missing.") }
            let pageWarn: (String) -> Void = { warn($0.replacingOccurrences(of: "PDF raster:", with: "XPS:")) }
            let size = try PdfRasterizer.frame(file, page, entry.inherited, scale: 1) { _ in }
            let scale = min(deviceScale, (Double(ResourceLimits.default.maxImagePixels) / 2 / max(size.points * size.pointsHigh, 1)).squareRoot())
            let frame = try PdfRasterizer.frame(file, page, entry.inherited, scale: scale, warn: pageWarn)
            let xps = XpsPage(resources, deviceScale: scale)
            let painter = PdfPagePainter(
                file: file, width: frame.width, height: frame.height, fonts: { fonts }, warn: pageWarn, isCancelled: isCancelled, vector: xps)
            try painter.run(try PdfDocumentReader.readContents(file, page), try file.dictionary(page["Resources"] ?? entry.inherited["Resources"]), frame.device)
            try painter.drawAnnotations(page, frame.device)
            try painter.finish()
            resources.endPage()
            try links(file, page, frame.device, xps, targets, warn)
            for target in points where target.page == number {
                // A named point where the bookmark's line starts, at the page's left edge.
                xps.target(target.name, y: frame.device.apply(0, target.y).y)
            }

            let (width, height) = (size.points * 96 / 72, size.pointsHigh * 96 / 72)
            sizes.append((width, height))
            let partName = "Documents/1/Pages/\(number).fpage"
            try package.addBinaryPart(partName, Array(xps.markup(width: width, height: height, language: language).utf8))
            package.ensureRelationshipsPart(partName)
            for (id, part) in xps.parts.sorted().enumerated() {
                try package.addRelationship(partName, OpcRelationship("R\(id + 1)", requiredResource, part))
            }
        }

        try resources.complete()
        if !outline.isEmpty {
            package.addDefault("struct", "application/vnd.ms-package.xps-documentstructure+xml")
            try package.addRelationship(
                "Documents/1/FixedDocument.fdoc",
                OpcRelationship("R1", "http://schemas.microsoft.com/xps/2005/06/documentstructure", "/Documents/1/Structure/DocStructure.struct"))
            try package.writeXmlPart("Documents/1/Structure/DocStructure.struct") { writer in
                let structure = "http://schemas.microsoft.com/xps/2005/06/documentstructure"
                writer.startElement("", "DocumentStructure", structure)
                writer.startElement("", "DocumentStructure.Outline", structure)
                writer.startElement("", "DocumentOutline", structure)
                writer.attribute("xml", "lang", "", "und")
                for (level, title, name) in outline {
                    writer.startElement("", "OutlineEntry", structure)
                    writer.attribute("", "OutlineLevel", "", String(level))
                    writer.attribute("", "OutlineTarget", "", "/Documents/1/FixedDocument.fdoc#" + name)
                    writer.attribute("", "Description", "", title)
                    writer.endElement()
                }
                writer.endElement()
                writer.endElement()
                writer.endElement()
            }
        }

        try package.writeXmlPart("Documents/1/FixedDocument.fdoc") { writer in
            writer.startElement("", "FixedDocument", xpsNamespace)
            for (index, size) in sizes.enumerated() {
                writer.startElement("", "PageContent", xpsNamespace)
                writer.attribute("", "Source", "", "/Documents/1/Pages/\(index + 1).fpage")
                writer.attribute("", "Width", "", XpsPage.number(size.width))
                writer.attribute("", "Height", "", XpsPage.number(size.height))
                let names = points.filter { $0.page == index + 1 }
                if !names.isEmpty {
                    writer.startElement("", "PageContent.LinkTargets", xpsNamespace)
                    for target in names {
                        writer.startElement("", "LinkTarget", xpsNamespace)
                        writer.attribute("", "Name", "", target.name)
                        writer.endElement()
                    }
                    writer.endElement()
                }
                writer.endElement()
            }
            writer.endElement()
        }

        return try package.finalize()
    }

    /// Link annotations as transparent areas with the link's address: a web address, or the bookmark's named element.
    private static func links(
        _ file: PdfFile, _ page: PdfDictionary, _ device: Affine, _ xps: XpsPage, _ targets: [String: (page: Int, y: Double, name: String)],
        _ warn: (String) -> Void
    ) throws {
        guard let annotations = try file.array(page["Annots"]) else { return }
        for item in annotations {
            guard let annotation = try file.dictionary(item), try file.name(annotation["Subtype"]) == "Link",
                  let rect = try file.array(annotation["Rect"]), rect.count == 4 else { continue }
            let numbers = try rect.map { try file.number($0) }
            guard let x1 = numbers[0], let y1 = numbers[1], let x2 = numbers[2], let y2 = numbers[3] else { continue }

            var address: String?
            if let action = try file.dictionary(annotation["A"]), try file.name(action["S"]) == "URI", case let .string(bytes) = try file.resolve(action["URI"]) {
                address = String(bytes.map { Character(Unicode.Scalar($0)) })
            } else if case let .string(bytes) = try file.resolve(annotation["Dest"]), let target = targets[PdfTextString.decode(bytes)] {
                address = "/Documents/1/FixedDocument.fdoc#" + target.name
            }

            guard let address, URL(string: address) != nil || address.hasPrefix("/") else {
                warn("XPS: a link whose target cannot be written is left out.")
                continue
            }

            let (left, top) = device.apply(min(x1, x2), max(y1, y2))
            let (right, bottom) = device.apply(max(x1, x2), min(y1, y2))
            xps.link(left: min(left, right), top: min(top, bottom), width: abs(right - left), height: abs(bottom - top), address: address)
        }
    }

    private static func writeCoreProperties(_ package: OpcPackageWriter, _ metadata: DocumentMetadata) throws {
        let core = "http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
        let dc = "http://purl.org/dc/elements/1.1/"
        let keywords = metadata.keywords.flatMap { $0.isEmpty ? nil : $0.joined(separator: ", ") }
        if metadata.title == nil && metadata.author == nil && metadata.subject == nil && keywords == nil { return }
        package.addOverride("/docProps/core.xml", "application/vnd.openxmlformats-package.core-properties+xml")
        try package.addRelationship("", OpcRelationship("R2", "http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties", "/docProps/core.xml"))
        try package.writeXmlPart("docProps/core.xml") { writer in
            writer.startElement("cp", "coreProperties", core)
            writer.element("dc", "title", dc, metadata.title)
            writer.element("dc", "creator", dc, metadata.author)
            writer.element("dc", "subject", dc, metadata.subject)
            writer.element("cp", "keywords", core, keywords)
            writer.endElement()
        }
    }
}

/// The images and fonts of an XPS package, each written once as a part: every page reads its fonts and images anew, so they
/// are told apart by their content.
final class XpsResources {
    private let package: OpcPackageWriter
    private var images: [String: String] = [:]
    private var fonts: [String: (part: String, font: XpsFont, glyphs: Set<UInt16>)] = [:]
    private var order: [String] = []

    /// The digests of the samples and programs a page shows, by their arrays (it shows the same ones many times); cleared
    /// after each page, so that the decoded arrays are not kept.
    private var digests: [UnsafeRawPointer: (bytes: [UInt8], digest: String)] = [:]
    private var count = 0

    init(_ package: OpcPackageWriter) {
        self.package = package
    }

    func endPage() { digests.removeAll() }

    private func digest(_ bytes: [UInt8]) -> String {
        // Swift arrays have no identity: the storage's address stands for it while the array (kept here) lives.
        let key = bytes.withUnsafeBytes { UnsafeRawPointer($0.baseAddress) } ?? UnsafeRawPointer(bitPattern: 1)!
        if let known = digests[key], known.bytes.count == bytes.count { return known.digest }
        let digest = SHA256.hash(bytes).map { String(format: "%02X", $0) }.joined()
        digests[key] = (bytes, digest)
        return digest
    }

    /// An image of RGB samples and an alpha plane (a stencil when the samples are missing, in `color`).
    func image(width: Int, height: Int, rgb: [UInt8]?, alpha: [UInt8]?, color: PdfPagePainter.Color?) throws -> String {
        let colorKey = color.map { "\($0.r) \($0.g) \($0.b)" } ?? "-"
        let key = "\(width) \(height) \(rgb.map(digest) ?? "-") \(alpha.map(digest) ?? "-") \(colorKey)"
        if let part = images[key] { return part }
        let png: [UInt8]
        if let rgb {
            png = try PngEncoder.encode(width: width, height: height, components: 3, samples: rgb, alpha: alpha)
        } else {
            let (red, green, blue) = color ?? (0, 0, 0)
            var samples = [UInt8](repeating: 0, count: width * height * 3)
            for pixel in 0..<(width * height) {
                (samples[pixel * 3], samples[pixel * 3 + 1], samples[pixel * 3 + 2]) = (Self.byte(red), Self.byte(green), Self.byte(blue))
            }
            png = try PngEncoder.encode(width: width, height: height, components: 3, samples: samples, alpha: alpha ?? [UInt8](repeating: 0, count: width * height))
        }
        let part = try add("Images", "png", png)
        images[key] = part
        return part
    }

    /// Pixels the painter drew, as RGBA; the same pixels on several pages (a shading in a header) are one part.
    func image(width: Int, height: Int, rgba: [UInt8]) throws -> String {
        let key = "rgba \(width) \(height) " + SHA256.hash(rgba).map { String(format: "%02X", $0) }.joined()
        if let part = images[key] { return part }
        let part = try add("Images", "png", try PngEncoder.encode(width: width, height: height, rgba: rgba, alpha: true))
        images[key] = part
        return part
    }

    /// The part of a font whose `glyphs` a page shows; the fonts are written by `complete`.
    func font(_ font: XpsFont, _ glyphs: [Int]) -> String {
        // An installed font is the same object on every page; the PDF's programs are read anew for each page.
        let key = font.standIn.map { "standIn \(ObjectIdentifier($0))" } ?? digest(font.data)
        var entry: (part: String, font: XpsFont, glyphs: Set<UInt16>)
        if let known = fonts[key] {
            entry = known
        } else {
            count += 1
            order.append(key)
            entry = ("/Resources/Fonts/\(count).ttf", font, [])
        }
        for glyph in glyphs { entry.glyphs.insert(UInt16(truncatingIfNeeded: glyph)) }
        fonts[key] = entry
        return entry.part
    }

    /// Writes the fonts: the PDF's own programs as they are (the PDF writer subset them already), installed fonts subset to
    /// the glyphs the pages show, with their numbers kept.
    func complete() throws {
        for key in order {
            guard let entry = fonts[key] else { continue }
            let (part, font, glyphs) = (entry.part, entry.font, entry.glyphs)
            // shortcut: a stand-in from a TrueType collection that the subsetter refuses is written whole and shows its first
            // face; fall back to outlines for it if such a font turns up.
            let data = font.standIn.flatMap { TrueTypeSubsetter.trySubset($0, glyphs) } ?? font.data
            try package.addBinaryPart(String(part.dropFirst()), data)
        }
    }

    private func add(_ folder: String, _ extension: String, _ content: [UInt8]) throws -> String {
        count += 1
        let name = "Resources/\(folder)/\(count).\(`extension`)"
        try package.addBinaryPart(name, content)
        return "/" + name
    }

    private static func byte(_ value: Double) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
}
