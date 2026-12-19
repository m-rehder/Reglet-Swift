/// Fixed XML namespaces and media types of the ODF package (ODF 1.3).
enum OdtNamespaces {
    static let mimeType = "application/vnd.oasis.opendocument.text"

    static let manifest = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"
    static let office = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"
    static let text = "urn:oasis:names:tc:opendocument:xmlns:text:1.0"
    /// LibreOffice's extensions (loext), which LibreOffice writes and reads.
    static let libreOffice = "urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0"
    static let table = "urn:oasis:names:tc:opendocument:xmlns:table:1.0"
    static let style = "urn:oasis:names:tc:opendocument:xmlns:style:1.0"
    static let fo = "urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"
    static let draw = "urn:oasis:names:tc:opendocument:xmlns:drawing:1.0"
    static let svg = "urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0"
    static let xlink = "http://www.w3.org/1999/xlink"
    /// Reglet's own attributes, for values ODF has no place for but the reader reads back (the table's
    /// border and cell padding). Foreign attributes keep a document an extended conforming one.
    static let reglet = "urn:reglet:xmlns:odf:1.0"
    static let meta = "urn:oasis:names:tc:opendocument:xmlns:meta:1.0"
    static let dublinCore = "http://purl.org/dc/elements/1.1/"
    static let config = "urn:oasis:names:tc:opendocument:xmlns:config:1.0"
    static let number = "urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0"

    static let xmlContentType = "text/xml"
    static let pngContentType = "image/png"
    static let jpegContentType = "image/jpeg"
    static let svgContentType = "image/svg+xml"
}
