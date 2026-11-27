import Foundation
import RegletCore

/// Visible horizontal extents in up to 64 bands from top to bottom.
struct ImageContour {
    private let bands: [(left: Double, right: Double)]

    static func read(_ image: ImageBlock) -> ImageContour? {
        guard image.mediaType == .png, let decoded = try? PdfPngDecoder.decode(image.data),
              let alpha = decoded.alpha else { return nil }
        let width = decoded.width, height = decoded.height
        guard width > 0, height > 0, alpha.count / width >= height else { return nil }
        let count = min(64, height)
        var bands: [(left: Double, right: Double)] = []
        var visible = false
        for band in 0..<count {
            let first = band * height / count
            let last = max(first + 1, (band + 1) * height / count)
            var left = width, right = -1
            for row in first..<min(last, height) {
                for column in 0..<width where alpha[row * width + column] >= 32 {
                    left = min(left, column)
                    right = max(right, column)
                }
            }
            if right < 0 {
                bands.append((1, 0))
            } else {
                visible = true
                bands.append((Double(left) / Double(width), Double(right + 1) / Double(width)))
            }
        }
        return visible ? ImageContour(bands: bands) : nil
    }

    func extents(top: Double, bottom: Double) -> (left: Double, right: Double) {
        let first = Int(max(0, min(Double(bands.count - 1), floor(top * Double(bands.count)))))
        let last = Int(max(Double(first), min(Double(bands.count - 1), ceil(bottom * Double(bands.count)) - 1)))
        var left = 1.0, right = 0.0
        for band in bands[first...last] where band.right > band.left {
            left = min(left, band.left)
            right = max(right, band.right)
        }
        return (left, right)
    }
}
