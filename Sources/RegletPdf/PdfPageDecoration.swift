import RegletCore

/// Page-wide design elements from `PageTemplate`: the template itself, the
/// resource name of the watermark graphics state and the reporter for
/// unsupported content.
struct PdfPageDecoration {
    let template: PageTemplate?
    let watermarkExtGState: String?
    let pictureExtGState: String?
    let picture: PdfImageHandle?
    // Keep the cache key alive while other images are registered.
    let pictureImage: ImageBlock?
    let handler: UnsupportedFeatureHandler
}
