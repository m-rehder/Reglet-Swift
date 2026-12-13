import Foundation
import RegletCore
import RegletPdf

/// Pages of a document drawn as PNG images, with what the PDF writer reported while laying them out.
public struct DocumentPageImages: Sendable {
    /// The pages drawn, in order.
    public let pages: [PdfPageImage]

    /// The PDF writer's warnings (content it could not lay out); each page lists what its image left out.
    public let warnings: [WriteWarning]
}

/// Draws the pages of a document (read from DOCX, ODT, HTML, RTF, Markdown or built in code) as PNG images, laid out as
/// `PdfDocumentWriter` lays them out and drawn by `PdfRasterizer` (ADR-0053 phase 7c).
public enum DocumentRasterizer {
    /// Draws every page. `options` gives resolution and fonts (the password is not used); `writeOptions` the layout
    /// (fonts, limits), without its encryption and signature.
    /// - Throws: `RegletError.invalidArgument` when the resolution is out of range, the writer's errors, and those of
    ///   `PdfRasterizer.renderPages`.
    public static func renderPages(
        _ document: PortableDocument, options: PdfRasterOptions = .default, writeOptions: PdfWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> DocumentPageImages {
        let (pdf, warnings) = try writePdf(document, options, writeOptions, isCancelled)
        return DocumentPageImages(pages: try PdfRasterizer.renderPages(pdf, options: rasterOptions(options), isCancelled: isCancelled), warnings: warnings)
    }

    /// Draws one page, counted from 1; the whole document is laid out to find it.
    /// - Throws: `RegletError.invalidArgument` when the page or the resolution is out of range, the writer's errors, and
    ///   those of `PdfRasterizer.renderPage`.
    public static func renderPage(
        _ document: PortableDocument, pageNumber: Int, options: PdfRasterOptions = .default,
        writeOptions: PdfWriteOptions = .default, isCancelled: @escaping () -> Bool = { false }
    ) throws -> DocumentPageImages {
        guard pageNumber >= 1 else { throw RegletError.invalidArgument("The page number \(pageNumber) is less than 1.") }
        let (pdf, warnings) = try writePdf(document, options, writeOptions, isCancelled)
        return DocumentPageImages(
            pages: [try PdfRasterizer.renderPage(pdf, pageNumber: pageNumber, options: rasterOptions(options), isCancelled: isCancelled)],
            warnings: warnings)
    }

    private static func writePdf(
        _ document: PortableDocument, _ options: PdfRasterOptions, _ writeOptions: PdfWriteOptions, _ isCancelled: @escaping () -> Bool
    ) throws -> ([UInt8], [WriteWarning]) {
        // Checked before the layout, which can take long.
        try PdfRasterizer.checkResolution(options)
        // The images are drawn from the written PDF, which needs no password or signature for that.
        var layout = writeOptions
        layout.encryption = nil
        layout.signature = nil
        let written = try PdfDocumentWriter.run(document, options: layout, isCancelled: isCancelled)
        return (written.data, written.result.warnings)
    }

    private static func rasterOptions(_ options: PdfRasterOptions) -> PdfRasterOptions {
        var options = options
        options.password = nil
        return options
    }
}
