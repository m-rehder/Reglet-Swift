import Foundation
import RegletCore

/// A form field (ADR-0024) in the text flow: a widget in a box of its own size.
extension PdfBlockRenderer {
    func renderFormField(_ field: FormField) throws {
        let spacing = 4.0
        let width = min(field.width.points, max(1, page.width))
        let height = min(field.height.points, max(1, page.height - spacing))
        try page.ensureSpace(height + spacing)
        page.addFormWidget(field, page.left, page.cursor - height, width, height)
        page.advance(height + spacing)
    }
}

/// A chart (ADR-0025) in the text flow, scaled down to fit the page like an inline shape.
extension PdfBlockRenderer {
    func renderChart(_ chart: Chart) throws {
        let spacing = min(6, page.height / 10)
        let scale = min(1, min(max(1, page.width) / chart.width.points, max(1, page.height - spacing) / chart.height.points))
        let width = chart.width.points * scale
        let height = chart.height.points * scale
        try page.ensureSpace(height + spacing)
        let y = page.cursor - height
        page.beginStructure("Figure", chart.altText ?? chart.title)
        try drawChart(chart, width, height, page.left, y)
        page.endStructure()
        page.advance(height + spacing)
    }

    func drawChart(_ chart: Chart, _ width: Double, _ height: Double, _ x: Double, _ y: Double) throws {
        for message in page.drawChart(chart, width, height, x, y) { try handler.report(message) }
    }
}
