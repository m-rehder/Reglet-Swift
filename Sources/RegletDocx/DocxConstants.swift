import RegletCore
/// Fixed names, namespaces, content types and relationship types of the DOCX
/// format.
enum DocxConstants {
    static let wordprocessingML =
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    static let relationships =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    static let corePropertiesNamespace =
        "http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
    static let dublinCoreNamespace = "http://purl.org/dc/elements/1.1/"
    static let dublinCoreTermsNamespace = "http://purl.org/dc/terms/"
    static let xmlSchemaInstanceNamespace = "http://www.w3.org/2001/XMLSchema-instance"
    static let extendedPropertiesNamespace =
        "http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"

    /// The Office 2016 SVG blip extension (`asvg:svgBlip`).
    static let svgDrawingNamespace = "http://schemas.microsoft.com/office/drawing/2016/SVG/main"
    /// The `a:ext` uri of the SVG blip extension.
    static let svgDrawingExtensionUri = "{96DAC541-7B7A-43D3-8B79-37D633B846F1}"
    static let drawingWordprocessingNamespace =
        "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
    static let wordprocessingShapeNamespace = "http://schemas.microsoft.com/office/word/2010/wordprocessingShape"
    static let markupCompatibilityNamespace = "http://schemas.openxmlformats.org/markup-compatibility/2006"
    static let word2010Namespace = "http://schemas.microsoft.com/office/word/2010/wordml"
    static let wordprocessingGroupNamespace = "http://schemas.microsoft.com/office/word/2010/wordprocessingGroup"
    static let wordprocessingCanvasNamespace = "http://schemas.microsoft.com/office/word/2010/wordprocessingCanvas"

    /// Declares the Word 2010 extension namespaces a story part may use (w14 attributes and check boxes,
    /// wps shapes, wpg groups) at its root and marks them ignorable (ECMA-376 part 3), so readers that do
    /// not know them, such as Word 2007, skip that markup instead of refusing the part.
    static func writeCompatibilityNamespaces(_ writer: XmlWriter) {
        writer.attribute("xmlns", "mc", "", markupCompatibilityNamespace)
        writer.attribute("xmlns", "w14", "", word2010Namespace)
        writer.attribute("xmlns", "wps", "", wordprocessingShapeNamespace)
        writer.attribute("xmlns", "wpg", "", wordprocessingGroupNamespace)
        writer.attribute("mc", "Ignorable", markupCompatibilityNamespace, "w14 wps wpg")
    }
    static let drawingMainNamespace =
        "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let drawingPictureNamespace =
        "http://schemas.openxmlformats.org/drawingml/2006/picture"

    static let vbaProjectPart = "word/vbaProject.bin"
    static let vbaProjectRelationship = "http://schemas.microsoft.com/office/2006/relationships/vbaProject"
    static let vbaProjectContentType = "application/vnd.ms-office.vbaProject"
    static let macroEnabledDocumentContentType = "application/vnd.ms-word.document.macroEnabled.main+xml"

    static let customXmlRelationship = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/customXml"
    static let customXmlPropertiesRelationship = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/customXmlProps"
    static let customXmlPropertiesContentType = "application/vnd.openxmlformats-officedocument.customXmlProperties+xml"
    static let customXmlPropertiesNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/customXml"
    static let documentPart = "word/document.xml"
    static let corePropertiesPart = "docProps/core.xml"
    static let appPropertiesPart = "docProps/app.xml"
    static let customPropertiesPart = "docProps/custom.xml"
    static let stylesPart = "word/styles.xml"
    static let numberingPart = "word/numbering.xml"
    static let settingsPart = "word/settings.xml"
    static let footnotesPart = "word/footnotes.xml"
    static let commentsPart = "word/comments.xml"
    static let commentsExtendedPart = "word/commentsExtended.xml"
    static let endnotesPart = "word/endnotes.xml"

    /// Namespace for `w:compatSetting` names.
    static let wordCompatibilityUri = "http://schemas.microsoft.com/office/word"

    /// Compatibility level 15 (Word 2013 and newer). Without it, Word opens the
    /// document in compatibility mode and computes layout by old rules.
    static let compatibilityMode = "15"

    static let documentContentType =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
    static let stylesContentType =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"
    static let numberingContentType =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"
    static let settingsContentType =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml"
    static let corePropertiesContentType =
        "application/vnd.openxmlformats-package.core-properties+xml"
    static let headerContentType =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"
    static let footerContentType =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"
    static let appPropertiesContentType =
        "application/vnd.openxmlformats-officedocument.extended-properties+xml"
    static let customPropertiesContentType =
        "application/vnd.openxmlformats-officedocument.custom-properties+xml"
    static let commentsContentType =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml"
    static let commentsExtendedContentType =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.commentsExtended+xml"
    static let footnotesContentType =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml"
    static let endnotesContentType =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.endnotes+xml"

    static let customPropertiesNamespace =
        "http://schemas.openxmlformats.org/officeDocument/2006/custom-properties"
    static let variantTypesNamespace =
        "http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"

    static let officeDocumentRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"
    static let corePropertiesRelationship =
        "http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties"
    static let appPropertiesRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties"
    static let customPropertiesRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/custom-properties"
    static let stylesRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles"
    static let numberingRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering"
    static let settingsRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings"
    static let imageRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
    static let hyperlinkRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink"
    static let headerRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/header"
    static let footerRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer"
    static let commentsRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments"
    static let commentsExtendedRelationship =
        "http://schemas.microsoft.com/office/2011/relationships/commentsExtended"
    static let footnotesRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes"
    static let endnotesRelationship =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/endnotes"

    static let pngContentType = "image/png"
    static let jpegContentType = "image/jpeg"
    static let svgContentType = "image/svg+xml"
}
