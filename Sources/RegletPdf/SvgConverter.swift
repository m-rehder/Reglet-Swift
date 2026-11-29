import Foundation
import RegletCore
import RegletXml

/// A converted SVG: the PDF operators in the user units of the SVG (y grows downwards); the caller
/// places them with a transformation matrix.
struct SvgDrawing {
    var width: Double
    var height: Double
    var userWidth: Double
    var userHeight: Double
    var content: String
    /// True when the content uses tiling patterns; their matrix is relative to the enclosing content
    /// stream, so the page renderer draws such a drawing as a form XObject.
    var usesPatterns = false
}

/// A tiling pattern the page renderer writes as a PDF pattern (cell in the drawing's user space).
struct SvgPattern {
    var x, y, width, height: Double
    var matrix: [Double]
    var content: String
}

/// A gradient the page renderer writes as a PDF shading (coordinates in the gradient's own space).
struct SvgGradient {
    var radial: Bool
    var coordinates: [Double]
    var stops: [(offset: Double, color: Color)]
    /// Whether the colors extend beyond both ends (false for one tile of a repeating gradient).
    var extend = true
    /// A sampled color function (a repeating radial gradient) instead of the stops.
    var samples: [Color]?
}

/// Converts a documented subset of SVG into PDF content operators (phase AA, AA03). Port of the .NET
/// `SvgConverter`.
///
/// Supported: `svg` (also nested), `g`, `a`, `switch`, `symbol`/`use`, `path`, `rect`, `circle`,
/// `ellipse`, `line`, `polyline`, `polygon` with the presentation attributes `fill`, `stroke`,
/// `stroke-*`, `fill-rule`, `fill-opacity`, `opacity`, `display`, `visibility` and `transform` (also
/// as an inline `style` and from the rules of a `style` element whose selector names an element, a
/// class or an id); the path commands M, L, H, V, C, S, Q, T, A and Z.
///
/// Not drawn, and reported as a warning (never silently dropped): text, embedded images, gradients,
/// patterns, clip paths, masks, markers and filters (these are the next stage of the port).
final class SvgConverter {
    private static let pixelsPerInch = 96.0
    private static let xlink = "http://www.w3.org/1999/xlink"
    private static let ellipseKappa = 0.5522847498307936
    /// The most elements one conversion draws, repeated `<use>` references included: the depth limit alone does not
    /// bound the work, a group using a group ten times grows tenfold per level (like .NET `SvgBudget`).
    static let maxElements = 250_000
    private var drawn = 0
    private var budgetReported = false

    private var alphaState: (String) -> String
    private let registerGradient: ((SvgGradient) -> String)?
    private var registerForm: ((String, Double, Double, Double, Double) -> String)?
    private var registerImage: (([UInt8], ImageMediaType) -> (resourceName: String, width: Double, height: Double)?)?
    private let registerAlphaMask: ((String, Double, Double, Double, Double) -> String)?
    private var registerMask: ((String, Double, Double, Double, Double) -> String)?
    private var renderText: ((String, String?, Bool, Bool, Double, Color) -> (content: String, width: Double)?)?
    /// The viewport in user units: the bounding box of a transparency group.
    private var box = (minX: 0.0, minY: 0.0, maxX: 0.0, maxY: 0.0)
    private var gradients: [String: XmlElement] = [:]
    private var clips: [String: XmlElement] = [:]
    private var patterns: [String: XmlElement] = [:]
    private var usedPatterns = false
    /// The matrix of all `cm` operators in effect (viewBox, groups, viewports): a pattern's matrix is
    /// relative to the enclosing content stream and does not see them, so it must include this.
    private var ctm = Matrix.identity
    private let registerPattern: ((SvgPattern) -> String)?
    private(set) var reports: [String] = []
    private var ids: [String: XmlElement] = [:]
    private var rules: [StyleRule] = []

    private init(
        alphaState: @escaping (String) -> String, registerGradient: ((SvgGradient) -> String)?,
        registerForm: ((String, Double, Double, Double, Double) -> String)?,
        registerMask: ((String, Double, Double, Double, Double) -> String)?,
        renderText: ((String, String?, Bool, Bool, Double, Color) -> (content: String, width: Double)?)?,
        registerImage: (([UInt8], ImageMediaType) -> (resourceName: String, width: Double, height: Double)?)?,
        registerPattern: ((SvgPattern) -> String)?,
        registerAlphaMask: ((String, Double, Double, Double, Double) -> String)?
    ) {
        self.registerAlphaMask = registerAlphaMask
        self.registerPattern = registerPattern
        self.registerImage = registerImage
        self.renderText = renderText
        self.registerMask = registerMask
        self.alphaState = alphaState
        self.registerGradient = registerGradient
        self.registerForm = registerForm
    }

    /// Converts an SVG file. Returns nil when it cannot be converted; the warnings then say why.
    /// - Parameter alphaState: maps a key of an opacity value (`fill:0.5`) to the name of an ExtGState
    ///   resource; the caller creates the resource.
    static func tryConvert(
        _ data: [UInt8], alphaState: @escaping (String) -> String,
        registerGradient: ((SvgGradient) -> String)? = nil,
        registerForm: ((String, Double, Double, Double, Double) -> String)? = nil,
        registerMask: ((String, Double, Double, Double, Double) -> String)? = nil,
        renderText: ((String, String?, Bool, Bool, Double, Color) -> (content: String, width: Double)?)? = nil,
        registerImage: (([UInt8], ImageMediaType) -> (resourceName: String, width: Double, height: Double)?)? = nil,
        registerPattern: ((SvgPattern) -> String)? = nil,
        registerAlphaMask: ((String, Double, Double, Double, Double) -> String)? = nil
    ) -> (drawing: SvgDrawing?, warnings: [String]) {
        let converter = SvgConverter(
            alphaState: alphaState, registerGradient: registerGradient, registerForm: registerForm,
            registerMask: registerMask, renderText: renderText, registerImage: registerImage,
            registerPattern: registerPattern, registerAlphaMask: registerAlphaMask)
        let drawing = converter.convert(data)
        return (drawing, converter.reports)
    }

    private func convert(_ data: [UInt8]) -> SvgDrawing? {
        let root: XmlElement
        do { root = try XmlPullParser.parse(data) } catch {
            reports.append("SVG: the file is not valid XML (\(error)).")
            return nil
        }
        guard root.name.localName == "svg" else {
            reports.append("SVG: the root element is not <svg>.")
            return nil
        }
        guard let viewport = readViewport(root) else { return nil }
        box = (viewport.minX, viewport.minY, viewport.minX + viewport.userWidth, viewport.minY + viewport.userHeight)

        var content = ""
        let (scaleX, scaleY, translateX, translateY, clip) = viewBoxTransform(root, viewport)
        ctm = Matrix(scaleX, 0, 0, scaleY, translateX, translateY)
        let transformed = scaleX != 1 || scaleY != 1 || translateX != 0 || translateY != 0 || clip
        if transformed {
            content += "q\n"
            if clip { content += "0 0 \(Self.number(viewport.userWidth)) \(Self.number(viewport.userHeight)) re W n\n" }
            content += "\(Self.number(scaleX)) 0 0 \(Self.number(scaleY)) \(Self.number(translateX)) \(Self.number(translateY)) cm\n"
        }

        // Every referenced element counts: <use> points at any id; the first one wins.
        for element in root.descendantsAndSelf() {
            if let id = element.attribute("", "id"), ids[id] == nil {
                ids[id] = element
                if element.name.localName == "linearGradient" || element.name.localName == "radialGradient" { gradients[id] = element }
                if element.name.localName == "clipPath" { clips[id] = element }
                if element.name.localName == "pattern" { patterns[id] = element }
            }
        }
        rules = readStyleSheets(root)
        renderElement(root, Style(), &content, depth: 0)
        if transformed { content += "Q\n" }
        return SvgDrawing(
            width: viewport.displayWidth, height: viewport.displayHeight,
            userWidth: viewport.userWidth, userHeight: viewport.userHeight, content: content,
            usesPatterns: usedPatterns)
    }

    // MARK: - Viewport

    private struct Viewport {
        var minX, minY, userWidth, userHeight, displayWidth, displayHeight: Double
        var hasViewBox: Bool
    }

    private func readViewport(_ root: XmlElement) -> Viewport? {
        let viewBox = Self.parseNumbers(root.attribute("", "viewBox"))
        let widthAttribute = root.attribute("", "width")
        let heightAttribute = root.attribute("", "height")

        var userWidth = 0.0, userHeight = 0.0
        let hasViewBox = (viewBox?.count ?? 0) >= 4 && viewBox![2] > 0 && viewBox![3] > 0
        if hasViewBox { userWidth = viewBox![2]; userHeight = viewBox![3] }

        var displayWidth = widthAttribute.map { parseLength($0, "width") } ?? 0
        var displayHeight = heightAttribute.map { parseLength($0, "height") } ?? 0

        if userWidth <= 0 || userHeight <= 0 {
            // Without a view box the user units are the CSS pixels of the size attributes.
            userWidth = widthAttribute.map { parseLength($0, "width", pixels: true) } ?? 0
            userHeight = heightAttribute.map { parseLength($0, "height", pixels: true) } ?? 0
            if userWidth <= 0 || userHeight <= 0 {
                reports.append("SVG: the image has neither a view box nor a size.")
                return nil
            }
        }
        if displayWidth <= 0, displayHeight <= 0 {
            displayWidth = userWidth * 72.0 / Self.pixelsPerInch
            displayHeight = userHeight * 72.0 / Self.pixelsPerInch
        } else if displayWidth <= 0 {
            displayWidth = displayHeight * userWidth / userHeight
        } else if displayHeight <= 0 {
            displayHeight = displayWidth * userHeight / userWidth
        }
        return Viewport(
            minX: hasViewBox ? viewBox![0] : 0, minY: hasViewBox ? viewBox![1] : 0,
            userWidth: userWidth, userHeight: userHeight, displayWidth: displayWidth, displayHeight: displayHeight,
            hasViewBox: hasViewBox)
    }

    private func parsePreserveAspectRatio(_ element: XmlElement) -> (align: String, mode: String) {
        let parts = (element.attribute("", "preserveAspectRatio") ?? "xMidYMid meet")
            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var align = parts.first ?? "xMidYMid"
        var mode = parts.count > 1 ? parts[1] : "meet"
        let valid = ["Min", "Mid", "Max"]
        let chars = Array(align)
        let alignOk = align == "none" || (chars.count == 8 && chars[0] == "x" && chars[4] == "Y"
            && valid.contains(String(chars[1..<4])) && valid.contains(String(chars[5..<8])))
        if parts.count > 2 || (mode != "meet" && mode != "slice") || !alignOk {
            reports.append("SVG: the preserveAspectRatio value is invalid; xMidYMid meet is used.")
            align = "xMidYMid"
            mode = "meet"
        }
        return (align, mode)
    }

    private static func alignment(_ value: Substring) -> Double { value == "Min" ? 0 : value == "Mid" ? 0.5 : 1 }

    private func viewBoxTransform(_ root: XmlElement, _ viewport: Viewport) -> (Double, Double, Double, Double, Bool) {
        guard viewport.hasViewBox else { return (1, 1, 0, 0, false) }
        let (align, mode) = parsePreserveAspectRatio(root)
        if align == "none" { return (1, 1, -viewport.minX, -viewport.minY, false) }
        let xScale = viewport.displayWidth / viewport.userWidth
        let yScale = viewport.displayHeight / viewport.userHeight
        let uniform = mode == "slice" ? max(xScale, yScale) : min(xScale, yScale)
        let scaleX = uniform / xScale, scaleY = uniform / yScale
        let chars = Array(align)
        let x = (1 - scaleX) * viewport.userWidth * Self.alignment(Substring(chars[1..<4])) - viewport.minX * scaleX
        let y = (1 - scaleY) * viewport.userHeight * Self.alignment(Substring(chars[5..<8])) - viewport.minY * scaleY
        return (scaleX, scaleY, x, y, mode == "slice")
    }

    // MARK: - Style

    /// The inherited presentation attributes of an element.
    private struct Style {
        var fill: Color? = .black
        var stroke: Color?
        var paintServer: String?
        var strokePaint: String?
        var strokeWidth = 1.0
        var dashArray: [Double]?
        var dashOffset = 0.0
        var lineCap = 0
        var lineJoin = 0
        var miterLimit = 4.0
        var evenOdd = false
        var fillOpacity = 1.0
        var strokeOpacity = 1.0
        var fillAlpha = 1.0
        var strokeAlpha = 1.0
        /// The `opacity` of the element and its ancestors, multiplied down: the converter has no
        /// transparency group yet.
        var groupOpacity = 1.0
        /// The `opacity` the element itself sets; a group with it is composited as a unit. Not inherited.
        var ownOpacity: Double?
        var visible = true
        var displayNone = false
        /// The `clip-path` reference; it is not inherited.
        var clipPath: String?
        var fontFamily: String?
        var fontSize = 16.0
        var fontBold = false
        var fontItalic = false
        var textAnchor = "start"
        /// The `mask` reference; it is not inherited.
        var mask: String?
    }

    private struct StyleRule {
        var specificity: Int
        var order: Int
        var tag: String?
        var id: String?
        var className: String?
        var name: String
        var value: String
    }

    private func readStyle(_ element: XmlElement, _ inherited: Style) -> Style {
        var style = inherited
        style.clipPath = nil
        style.ownOpacity = nil
        style.mask = nil
        func apply(_ name: String, _ raw: String) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "font-family":
                style.fontFamily = value.split(separator: ",", omittingEmptySubsequences: false).first
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t'\"")) }
            case "font-size":
                var resolved: Double?
                if let (number, unit) = Self.readNumberPrefix(value) {
                    let factor: Double
                    switch unit.trimmingCharacters(in: .whitespaces) {
                    case "", "px": factor = 1
                    case "pt": factor = 96.0 / 72
                    case "pc": factor = 16
                    case "in": factor = 96
                    case "cm": factor = 96 / 2.54
                    case "mm": factor = 96 / 25.4
                    case "em": factor = style.fontSize
                    case "%": factor = style.fontSize / 100
                    default: factor = 0
                    }
                    resolved = number * factor
                }
                if let resolved, resolved > 0, resolved.isFinite { style.fontSize = resolved } else {
                    reports.append("SVG: font size '\(value)' is not supported.")
                }
            case "font-weight":
                if value == "bold" { style.fontBold = true } else if let weight = Int(value) { style.fontBold = weight >= 600 }
                else if value == "normal" { style.fontBold = false } else { reports.append("SVG: font weight '\(value)' is not supported.") }
            case "font-style":
                if ["normal", "italic", "oblique"].contains(value) { style.fontItalic = value != "normal" }
                else { reports.append("SVG: font style '\(value)' is not supported.") }
            case "text-anchor":
                if ["start", "middle", "end"].contains(value) { style.textAnchor = value }
                else { reports.append("SVG: text anchor '\(value)' is not supported.") }
            case "letter-spacing", "word-spacing":
                if !["normal", "0", "0px"].contains(value) { reports.append("SVG: \(name) is not supported.") }
            case "clip-path": style.clipPath = value == "none" ? nil : value
            case "filter":
                if value != "none" { reports.append("SVG: the filter '\(value)' is not applied.") }
            case "mask":
                if value == "none" { style.mask = nil } else if let start = value.range(of: "#"), let end = value.range(of: ")", range: start.upperBound..<value.endIndex) {
                    style.mask = String(value[start.upperBound..<end.lowerBound])
                } else { style.mask = nil }
            case "fill":
                if value.hasPrefix("url(#"), value.hasSuffix(")") {
                    style.paintServer = String(value.dropFirst(5).dropLast())
                    style.fill = nil
                    style.fillAlpha = 1
                } else {
                    style.paintServer = nil
                    let parsed = parseColor(value)
                    style.fill = parsed.color
                    style.fillAlpha = parsed.alpha
                }
            case "stroke":
                if value.hasPrefix("url(#"), value.hasSuffix(")") {
                    style.strokePaint = String(value.dropFirst(5).dropLast())
                    style.stroke = nil
                    style.strokeAlpha = 1
                } else {
                    style.strokePaint = nil
                    let parsed = parseColor(value)
                    style.stroke = parsed.color
                    style.strokeAlpha = parsed.alpha
                }
            case "display": style.displayNone = value.lowercased() == "none"
            case "visibility": style.visible = !(value.lowercased() == "hidden" || value.lowercased() == "collapse")
            case "stroke-width": if let width = Self.parseNumber(value), width >= 0 { style.strokeWidth = width }
            case "stroke-dasharray": style.dashArray = parseDashArray(value)
            case "stroke-dashoffset":
                if let offset = Self.parseNumber(value), offset >= 0, offset.isFinite { style.dashOffset = offset } else {
                    reports.append("SVG: the stroke dash offset '\(value)' is not supported.")
                }
            case "stroke-linecap":
                switch value.lowercased() {
                case "butt": style.lineCap = 0
                case "round": style.lineCap = 1
                case "square": style.lineCap = 2
                default: reports.append("SVG: the stroke line cap '\(value)' is not supported.")
                }
            case "stroke-linejoin":
                switch value.lowercased() {
                case "miter": style.lineJoin = 0
                case "round": style.lineJoin = 1
                case "bevel": style.lineJoin = 2
                default: reports.append("SVG: the stroke line join '\(value)' is not supported.")
                }
            case "stroke-miterlimit":
                if let miter = Self.parseNumber(value), miter >= 1, miter.isFinite { style.miterLimit = miter } else {
                    reports.append("SVG: the stroke miter limit '\(value)' is not supported.")
                }
            case "fill-rule": style.evenOdd = value.lowercased() == "evenodd"
            case "fill-opacity": if let opacity = Self.parseOpacity(value) { style.fillOpacity = opacity }
            case "stroke-opacity": if let opacity = Self.parseOpacity(value) { style.strokeOpacity = opacity }
            case "opacity":
                if let opacity = Self.parseOpacity(value) {
                    style.groupOpacity *= opacity
                    style.ownOpacity = (style.ownOpacity ?? 1) * opacity
                } else {
                    reports.append("SVG: the opacity '\(value)' is not supported.")
                }
            default: break
            }
        }

        // The cascade runs from the sheet over the presentation attributes to the inline style.
        if !rules.isEmpty {
            let id = element.attribute("", "id")
            let classes = (element.attribute("", "class") ?? "").split(whereSeparator: { " \t\n\r".contains($0) }).map(String.init)
            for rule in rules
            where (rule.tag == nil || rule.tag == element.name.localName)
                && (rule.id == nil || rule.id == id)
                && (rule.className == nil || classes.contains(rule.className!)) {
                apply(rule.name, rule.value)
            }
        }
        for attribute in element.attributes where attribute.name.namespace.isEmpty && attribute.name.prefix.isEmpty {
            apply(attribute.name.localName, attribute.value)
        }
        if let inline = element.attribute("", "style"), !inline.trimmingCharacters(in: .whitespaces).isEmpty {
            for declaration in inline.split(separator: ";", omittingEmptySubsequences: true) {
                guard let separator = declaration.firstIndex(of: ":"), separator != declaration.startIndex else { continue }
                apply(String(declaration[..<separator]).trimmingCharacters(in: .whitespaces),
                      String(declaration[declaration.index(after: separator)...]).trimmingCharacters(in: .whitespaces))
            }
        }
        return style
    }

    // MARK: - Style sheets

    private func readStyleSheets(_ root: XmlElement) -> [StyleRule] {
        var result: [StyleRule] = []
        for sheet in root.descendantsAndSelf() where sheet.name.localName == "style" {
            let type = sheet.attribute("", "type")
            if let type, !type.isEmpty, type != "text/css" {
                reports.append("SVG: the style sheet type '\(type)' is not applied.")
                continue
            }
            for (selectors, body) in readStyleRules(Self.removeStyleComments(sheet.allText)) {
                let declarations = Self.readStyleDeclarations(body)
                if declarations.isEmpty { continue }
                for selector in selectors.split(separator: ",", omittingEmptySubsequences: false) {
                    let text = selector.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let parsed = Self.readSelector(text) else {
                        reports.append("SVG: the style selector '\(text)' is not applied.")
                        continue
                    }
                    for (name, value) in declarations {
                        result.append(StyleRule(
                            specificity: parsed.specificity, order: result.count, tag: parsed.tag, id: parsed.id,
                            className: parsed.className, name: name, value: value))
                    }
                }
            }
        }
        return result.sorted { $0.specificity != $1.specificity ? $0.specificity < $1.specificity : $0.order < $1.order }
    }

    private func readStyleRules(_ text: String) -> [(String, String)] {
        var groups: [(String, String)] = []
        let chars = Array(text)
        var position = 0
        while position < chars.count {
            guard let open = chars[position...].firstIndex(of: "{") else { break }
            let selectors = String(chars[position..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
            var depth = 1
            var end = open + 1
            while end < chars.count, depth > 0 {
                if chars[end] == "{" { depth += 1 } else if chars[end] == "}" { depth -= 1 }
                end += 1
            }
            let bodyEnd = depth == 0 ? end - 1 : chars.count
            if selectors.hasPrefix("@") {
                reports.append("SVG: the style sheet group '\(selectors)' is not applied.")
            } else {
                groups.append((selectors, String(chars[(open + 1)..<bodyEnd])))
            }
            position = end
        }
        return groups
    }

    private static func readStyleDeclarations(_ body: String) -> [(String, String)] {
        var declarations: [(String, String)] = []
        for part in body.split(separator: ";", omittingEmptySubsequences: true) {
            guard let separator = part.firstIndex(of: ":"), separator != part.startIndex else { continue }
            let name = part[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
            var value = part[part.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if let important = value.firstIndex(of: "!") { value = value[..<important].trimmingCharacters(in: .whitespacesAndNewlines) }
            if !name.isEmpty, !value.isEmpty { declarations.append((name, value)) }
        }
        return declarations
    }

    private static func readSelector(_ selector: String) -> (tag: String?, id: String?, className: String?, specificity: Int)? {
        let chars = Array(selector)
        var tag: String?, id: String?, className: String?
        var specificity = 0
        var position = 0
        while position < chars.count, chars[position].isLetter { position += 1 }
        if position > 0 { tag = String(chars[0..<position]); specificity = 1 }
        while position < chars.count {
            var end = position + 1
            while end < chars.count, chars[end].isLetter || chars[end].isNumber || chars[end] == "-" || chars[end] == "_" { end += 1 }
            let marker = chars[position]
            let name = String(chars[(position + 1)..<end])
            if name.isEmpty || (marker == "#" && id != nil) || (marker == "." && className != nil) { return nil }
            switch marker {
            case "#": id = name; specificity += 100
            case ".": className = name; specificity += 10
            default: return nil
            }
            position = end
        }
        return tag != nil || id != nil || className != nil ? (tag, id, className, specificity) : nil
    }

    private static func removeStyleComments(_ text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while let start = rest.range(of: "/*") {
            result += rest[..<start.lowerBound]
            guard let end = rest.range(of: "*/", range: start.upperBound..<rest.endIndex) else { return result }
            rest = rest[end.upperBound...]
        }
        return result + rest
    }

    // MARK: - Elements

    private func renderElement(_ element: XmlElement, _ inherited: Style, _ content: inout String, depth: Int, forced: Style? = nil) {
        guard depth <= 32 else {
            reports.append("SVG: the nesting is too deep; the rest is not drawn.")
            return
        }
        drawn += 1
        guard drawn <= Self.maxElements else {
            if !budgetReported {
                budgetReported = true
                reports.append("SVG: the drawing has more than \(Self.maxElements) elements (repeated references included); the rest is not drawn.")
            }
            return
        }
        var style = forced ?? readStyle(element, inherited)
        if style.displayNone { return }

        var transform = readTransform(element.attribute("", "transform"))
        let name = element.name.localName
        let savedCtm = ctm
        ctm = Matrix.multiply(ctm, transform)
        defer { ctm = savedCtm }

        // A clip path applies the element's transform itself, inside its own graphics state.
        var clipped = false
        if let clipPath = style.clipPath, let operators = applyClip(clipPath, element, transform) {
            content += operators
            transform = .identity
            clipped = true
        }

        // A mask is painted as a luminance soft mask over the element's content.
        var masked = false
        if let maskId = style.mask {
            if let maskElement = ids[maskId], maskElement.name.localName == "mask", let registerMask {
                var maskContent = "q\n"
                appendMatrix(&maskContent, transform)
                let savedAlpha = alphaState, savedForm = registerForm
                alphaState = { _ in "UNSUPPORTED-MASK" }
                let savedMaskCtm = ctm
                ctm = .identity // shape-relative position of the mask's form space is not tracked
                defer { ctm = savedMaskCtm }
                registerForm = nil
                for child in maskElement.elements { renderElement(child, Style(), &maskContent, depth: depth + 1) }
                alphaState = savedAlpha
                registerForm = savedForm
                maskContent += "Q\n"
                if maskContent.contains("UNSUPPORTED-MASK") {
                    reports.append("SVG: a mask that needs unsupported content is not applied.")
                } else {
                    content += "q\n/\(registerMask(maskContent, box.minX, box.minY, box.maxX, box.maxY)) gs\n"
                    masked = true
                }
            } else {
                reports.append("SVG: the mask 'url(#\(maskId))' is not found and is not applied.")
            }
        }

        if let strokePaint = style.strokePaint, !["svg", "g", "a", "switch", "defs", "text"].contains(name) {
            if let registerAlphaMask {
                renderStrokePaint(element, style, &content, depth, strokePaint, registerAlphaMask)
            } else {
                reports.append("SVG: the stroke paint 'url(#\(strokePaint))' is not applied.")
            }
        }
        if let paint = style.paintServer, !["svg", "g", "a", "switch", "defs"].contains(name) {
            if let gradient = gradients[paint] {
                _ = renderGradient(element, style, transform, &content, gradient)
            } else if let pattern = patterns[paint] {
                _ = renderPattern(element, style, transform, &content, pattern, depth)
            } else {
                reports.append("SVG: the paint server 'url(#\(paint))' is not applied; the shape is not filled.")
            }
            style.paintServer = nil // drawn, or reported: the shape itself only strokes
        }

        switch name {
        case "svg" where depth > 0:
            renderViewport(element, style, transform, &content, depth: depth, widthOverride: nil, heightOverride: nil)
        case "svg", "g", "a", "switch":
            renderGroup(element, style, transform, &content, depth: depth)
        case "symbol", "defs", "title", "desc", "metadata", "style", "pattern", "linearGradient", "radialGradient", "clipPath", "mask", "marker":
            break // only drawn through <use>, or no drawing content
        case "path": renderPath(element, style, transform, &content, depth)
        case "rect": renderRect(element, style, transform, &content)
        case "circle": renderEllipse(element, style, transform, &content, circle: true)
        case "ellipse": renderEllipse(element, style, transform, &content, circle: false)
        case "line": renderLine(element, style, transform, &content, depth)
        case "polyline", "polygon": renderPolyline(element, style, transform, &content, close: name == "polygon", depth)
        case "text": renderText(element, style, transform, &content)
        case "image": renderImage(element, &content)
        case "use": renderUse(element, style, transform, &content, depth: depth)
        default: reports.append("SVG: the element <\(name)> is not drawn.")
        }

        if masked { content += "Q\n" }
        if clipped { content += "Q\n" }
    }

    private func parseOptionalLength(_ element: XmlElement, _ name: String) -> Double? {
        element.attribute("", name).map { parseLength($0, name, pixels: true) }
    }

    /// Draws a container as a viewport of its own: a nested `svg` or a `symbol` that a `use` places.
    private func renderViewport(
        _ element: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String,
        depth: Int, widthOverride: Double?, heightOverride: Double?
    ) {
        let x = parseOptionalLength(element, "x") ?? 0
        let y = parseOptionalLength(element, "y") ?? 0
        let width = widthOverride ?? parseOptionalLength(element, "width")
        let height = heightOverride ?? parseOptionalLength(element, "height")

        content += "q\n"
        appendMatrix(&content, transform)
        let savedCtm = ctm
        defer { ctm = savedCtm }
        if x != 0 || y != 0 {
            appendMatrix(&content, Matrix(1, 0, 0, 1, x, y))
            ctm = Matrix.multiply(ctm, Matrix(1, 0, 0, 1, x, y))
        }

        let viewBox = Self.parseNumbers(element.attribute("", "viewBox"))
        let hasViewBox = (viewBox?.count ?? 0) >= 4 && viewBox![2] > 0 && viewBox![3] > 0
        if let viewportWidth = width, let viewportHeight = height, viewportWidth > 0, viewportHeight > 0 {
            let minX = hasViewBox ? viewBox![0] : 0, minY = hasViewBox ? viewBox![1] : 0
            let userWidth = hasViewBox ? viewBox![2] : viewportWidth
            let userHeight = hasViewBox ? viewBox![3] : viewportHeight
            let (align, mode) = parsePreserveAspectRatio(element)
            var scaleX: Double, scaleY: Double
            if align == "none" {
                scaleX = viewportWidth / userWidth
                scaleY = viewportHeight / userHeight
            } else {
                let ratioX = viewportWidth / userWidth, ratioY = viewportHeight / userHeight
                scaleX = mode == "slice" ? max(ratioX, ratioY) : min(ratioX, ratioY)
                scaleY = scaleX
            }
            let chars = Array(align == "none" ? "xMinYMin" : align)
            let translateX = (viewportWidth - userWidth * scaleX) * Self.alignment(Substring(chars[1..<4])) - minX * scaleX
            let translateY = (viewportHeight - userHeight * scaleY) * Self.alignment(Substring(chars[5..<8])) - minY * scaleY
            content += "0 0 \(Self.number(viewportWidth)) \(Self.number(viewportHeight)) re W n\n"
            if scaleX != 1 || scaleY != 1 || translateX != 0 || translateY != 0 {
                content += "\(Self.number(scaleX)) 0 0 \(Self.number(scaleY)) \(Self.number(translateX)) \(Self.number(translateY)) cm\n"
                ctm = Matrix.multiply(ctm, Matrix(scaleX, 0, 0, scaleY, translateX, translateY))
            }
        } else if hasViewBox {
            reports.append("SVG: a view box without a size is not mapped.")
        }
        for child in element.elements { renderElement(child, style, &content, depth: depth + 1) }
        content += "Q\n"
    }

    private func renderGroup(_ element: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String, depth: Int) {
        // A group with its own opacity is composited as a unit, so overlapping children do not show
        // through each other. Without a form XObject the opacity only multiplies down.
        if let alpha = style.ownOpacity, alpha < 1, let registerForm {
            var inner = style
            inner.groupOpacity = alpha > 0 ? style.groupOpacity / alpha : 1
            inner.ownOpacity = nil
            var group = ""
            // Inside the form XObject, pattern matrices are relative to the form's own space.
            let savedCtm = ctm
            ctm = .identity
            for child in element.elements { renderElement(child, inner, &group, depth: depth + 1) }
            ctm = savedCtm
            if !group.isEmpty {
                let name = registerForm(group, box.minX, box.minY, box.maxX, box.maxY)
                content += "q\n"
                appendMatrix(&content, transform)
                content += "/\(alphaState("both:\(Self.number(alpha))")) gs\n/\(name) Do\nQ\n"
                return
            }
        }
        content += "q\n"
        appendMatrix(&content, transform)
        for child in element.elements { renderElement(child, style, &content, depth: depth + 1) }
        content += "Q\n"
    }

    private func renderUse(_ element: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String, depth: Int) {
        let reference = element.attribute("", "href") ?? element.attribute(Self.xlink, "href")
        guard let reference, !reference.isEmpty else {
            reports.append("SVG: a <use> element without a reference is not drawn.")
            return
        }
        let id = reference.hasPrefix("#") ? String(reference.dropFirst()) : reference
        guard let target = ids[id], target !== element else {
            reports.append("SVG: the <use> reference '\(reference)' is not found.")
            return
        }
        let offsetX = parseLength(element.attribute("", "x") ?? "0", "x", pixels: true)
        let offsetY = parseLength(element.attribute("", "y") ?? "0", "y", pixels: true)
        content += "q\n"
        appendMatrix(&content, transform)
        appendMatrix(&content, Matrix(1, 0, 0, 1, offsetX, offsetY))
        let savedCtm = ctm
        ctm = Matrix.multiply(ctm, Matrix(1, 0, 0, 1, offsetX, offsetY))
        defer { ctm = savedCtm }
        if target.name.localName == "symbol" {
            // A symbol is a viewport that the use element places and sizes.
            renderViewport(
                target, style, .identity, &content, depth: depth + 1,
                widthOverride: parseOptionalLength(element, "width") ?? parseOptionalLength(target, "width"),
                heightOverride: parseOptionalLength(element, "height") ?? parseOptionalLength(target, "height"))
        } else {
            renderElement(target, style, &content, depth: depth + 1)
        }
        content += "Q\n"
    }

    // MARK: - Gradients

    /// The attributes and stops of a gradient with its `href` chain merged (the first definition wins).
    private func resolveGradient(_ start: XmlElement) -> (attribute: (String) -> String?, stops: [XmlElement], radial: Bool)? {
        guard let resolved = resolveChain(start, gradients, "gradient") else { return nil }
        let stops = resolved.children.filter { $0.name.localName == "stop" }
        return (resolved.attribute, stops, start.name.localName == "radialGradient")
    }

    /// Follows the `href` chain of a paint server: the first definition of an attribute wins, and the
    /// children come from the first element of the chain that has any.
    private func resolveChain(_ start: XmlElement, _ pool: [String: XmlElement], _ kind: String)
        -> (attribute: (String) -> String?, children: [XmlElement])? {
        var chain: [XmlElement] = []
        var current = start
        while true {
            if chain.contains(where: { $0 === current }) {
                reports.append("SVG: the \(kind) reference chain is cyclic and is not supported.")
                return nil
            }
            chain.append(current)
            guard let href = current.attribute("", "href") ?? current.attribute(Self.xlink, "href") else { break }
            let id = href.hasPrefix("#") ? String(href.dropFirst()) : href
            guard let next = pool[id] else {
                reports.append("SVG: the referenced \(kind) '\(href)' is not found.")
                return nil
            }
            current = next
        }
        let children = chain.map(\.elements).first { !$0.isEmpty } ?? []
        return ({ name in chain.lazy.compactMap { $0.attribute("", name) }.first }, children)
    }

    /// A property of an element from its attribute or its inline style (the style wins).
    private static func property(_ element: XmlElement, _ name: String) -> String? {
        var value = element.attribute("", name)
        for declaration in (element.attribute("", "style") ?? "").split(separator: ";") {
            if let separator = declaration.firstIndex(of: ":"),
               declaration[..<separator].trimmingCharacters(in: .whitespaces) == name {
                value = declaration[declaration.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return value
    }

    /// The bounding box of a shape as a matrix (width, height, left, top); nil when unknown.
    private func targetBounds(_ target: XmlElement) -> Matrix? {
        func value(_ name: String, _ fallback: Double = 0) -> Double? {
            guard let text = target.attribute("", name) else { return fallback }
            guard let (number, rest) = Self.readNumberPrefix(text.trimmingCharacters(in: .whitespaces)) else { return nil }
            return ["", "px"].contains(rest.trimmingCharacters(in: .whitespaces)) ? number : nil
        }
        var x, y, width, height: Double?
        switch target.name.localName {
        case "rect": x = value("x"); y = value("y"); width = value("width"); height = value("height")
        case "circle", "ellipse":
            let circle = target.name.localName == "circle"
            let rx = value(circle ? "r" : "rx"), ry = circle ? rx : value("ry")
            if let cx = value("cx"), let cy = value("cy"), let rx, let ry { x = cx - rx; y = cy - ry; width = 2 * rx; height = 2 * ry }
        case "path", "polyline", "polygon":
            var points: [(Double, Double)] = []
            if target.name.localName == "path" {
                collected = []
                var ignored = ""
                buildPath(target.attribute("", "d") ?? "", &ignored)
                points = collected ?? []
                collected = nil
            } else if let numbers = Self.parseNumbers(target.attribute("", "points")), numbers.count >= 4 {
                points = stride(from: 0, to: numbers.count - 1, by: 2).map { (numbers[$0], numbers[$0 + 1]) }
            }
            guard let first = points.first else { return nil }
            let xs = points.map(\.0), ys = points.map(\.1)
            x = xs.min() ?? first.0; y = ys.min() ?? first.1
            width = (xs.max() ?? first.0) - x!; height = (ys.max() ?? first.1) - y!
        default: return nil
        }
        guard let x, let y, let width, let height, width > 0, height > 0, [x, y, width, height].allSatisfy(\.isFinite) else { return nil }
        return Matrix(width, 0, 0, height, x, y)
    }

    /// The outline of a shape as path operators, for clipping the gradient to it.
    private func shapePath(_ target: XmlElement, _ description: String) -> String? {
        var path = ""
        switch target.name.localName {
        case "rect" where target.attribute("", "rx") == nil && target.attribute("", "ry") == nil:
            guard let rect = targetBounds(target) else { return nil }
            path = "\(Self.number(rect.e)) \(Self.number(rect.f)) \(Self.number(rect.a)) \(Self.number(rect.d)) re\n"
        case "circle", "ellipse":
            guard let box = targetBounds(target) else { return nil }
            appendEllipse(&path, box.e + box.a / 2, box.f + box.d / 2, box.a / 2, box.d / 2)
        case "path":
            guard let data = target.attribute("", "d"), !data.isEmpty else { return nil }
            buildPath(data, &path)
        default:
            reports.append("SVG: \(description) on <\(target.name.localName)> are not supported.")
            return nil
        }
        return path
    }

    /// Fills a shape with a linear or radial gradient (pad spread). Returns false after reporting a
    /// gradient it cannot draw; the shape is then not filled.
    private func renderGradient(_ target: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String, _ reference: XmlElement) -> Bool {
        guard style.visible else { return true }
        guard let registerGradient else {
            reports.append("SVG: gradients are not supported here.")
            return false
        }
        guard let source = resolveGradient(reference) else { return false }
        let spread = source.attribute("spreadMethod") ?? "pad"
        guard ["pad", "reflect", "repeat"].contains(spread) else {
            reports.append("SVG: the gradient spread method '\(spread)' is not supported.")
            return false
        }
        var stops: [(offset: Double, color: Color)] = []
        var gradientAlpha: Double?
        for stop in source.stops {
            let raw = Self.property(stop, "stop-color") ?? "black"
            let color = parseColor(raw)
            let opacity = Self.property(stop, "stop-opacity").map(Self.parseOpacity) ?? 1
            let offsetText = (stop.attribute("", "offset") ?? "0").trimmingCharacters(in: .whitespaces)
            var offset: Double?
            if let (number, rest) = Self.readNumberPrefix(offsetText) {
                switch rest.trimmingCharacters(in: .whitespaces) { case "": offset = number; case "%": offset = number / 100; default: break }
            }
            guard let rgb = raw.lowercased() == "transparent" ? Color.black : color.color, let opacity, let offset, offset.isFinite else {
                reports.append("SVG: invalid gradient stops are not supported.")
                return false
            }
            let alpha = raw.lowercased() == "transparent" ? 0 : color.alpha * opacity
            if let gradientAlpha, abs(gradientAlpha - alpha) > 1e-9 {
                reports.append("SVG: varying gradient stop opacity is not supported.")
                return false
            }
            gradientAlpha = alpha
            let position = min(1, max(0, offset))
            if let last = stops.last, position <= last.offset {
                reports.append("SVG: repeated or unordered gradient stops are not supported.")
                return false
            }
            stops.append((position, rgb))
        }
        guard !stops.isEmpty else { return true } // no stops: nothing is painted
        if stops[0].offset > 0 { stops.insert((0, stops[0].color), at: 0) }
        if stops[stops.count - 1].offset < 1 { stops.append((1, stops[stops.count - 1].color)) }
        if stops.count < 2 { stops.append((1, stops[0].color)) }

        let units = source.attribute("gradientUnits") ?? "objectBoundingBox"
        guard units == "objectBoundingBox" || units == "userSpaceOnUse" else {
            reports.append("SVG: gradient units are not supported.")
            return false
        }
        var bounds = Matrix.identity
        if units == "objectBoundingBox" {
            guard let box = targetBounds(target) else {
                reports.append("SVG: gradient object bounding-box geometry is not supported.")
                return false
            }
            bounds = box
        }
        func coordinate(_ name: String, _ fallback: Double) -> Double? {
            guard let value = source.attribute(name) else { return fallback }
            guard let (number, rest) = Self.readNumberPrefix(value.trimmingCharacters(in: .whitespaces)) else { return nil }
            switch rest.trimmingCharacters(in: .whitespaces) {
            case "": return number
            case "%" where units == "objectBoundingBox": return number / 100
            default: return nil
            }
        }
        let radial = source.radial
        let required = radial ? ["cx", "cy", "r"] : ["x1", "y1", "x2", "y2"]
        if units == "userSpaceOnUse", required.contains(where: { source.attribute($0) == nil }) {
            reports.append("SVG: percentage defaults in user-space gradient coordinates are not supported.")
            return false
        }
        var values: [Double?]
        if radial {
            let cx = coordinate("cx", 0.5), cy = coordinate("cy", 0.5), radius = coordinate("r", 0.5)
            values = [coordinate("fx", cx ?? 0.5), coordinate("fy", cy ?? 0.5), 0, cx, cy, radius]
            if source.attribute("fr") != nil || !((radius ?? 0) > 0) { values = [] }
        } else {
            values = [coordinate("x1", 0), coordinate("y1", 0), coordinate("x2", 1), coordinate("y2", 0)]
        }
        guard !values.isEmpty, !values.contains(where: { $0 == nil || !$0!.isFinite }) else {
            reports.append("SVG: gradient coordinates are not supported.")
            return false
        }
        let numbers = values.map { $0! }
        if !radial, numbers[0] == numbers[2], numbers[1] == numbers[3] {
            reports.append("SVG: a gradient with coincident endpoints is not supported.")
            return false
        }
        if radial, pow((numbers[0] - numbers[3]) / numbers[5], 2) + pow((numbers[1] - numbers[4]) / numbers[5], 2) > 1 {
            reports.append("SVG: a radial gradient focal point outside its circle is not supported.")
            return false
        }
        guard let path = shapePath(target, "gradients") else { return false }

        if spread != "pad" {
            return renderRepeatingGradient(
                target, style, transform, content: &content, source: source, spread: spread, radial: radial, numbers: numbers,
                stops: stops, gradientAlpha: gradientAlpha ?? 1, units: units, bounds: bounds, path: path)
        }
        let name = registerGradient(SvgGradient(radial: radial, coordinates: numbers, stops: stops))
        content += "q\n"
        appendMatrix(&content, transform)
        content += path + (style.evenOdd ? "W* n\n" : "W n\n")
        let alpha = style.fillOpacity * (gradientAlpha ?? 1) * style.groupOpacity
        if alpha < 1 { content += "/\(alphaState("pair:\(Self.number(alpha)):1")) gs\n" }
        appendMatrix(&content, bounds)
        appendMatrix(&content, readTransform(source.attribute("gradientTransform")))
        content += "/\(name) sh\nQ\n"
        return true
    }

    private static func color(at offset: Double, _ stops: [(offset: Double, color: Color)]) -> Color {
        if offset <= stops[0].offset { return stops[0].color }
        for index in 1..<stops.count where offset <= stops[index].offset {
            let previous = stops[index - 1], next = stops[index]
            let span = next.offset - previous.offset
            let t = span <= 0 ? 0 : (offset - previous.offset) / span
            func mix(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8(max(0, min(255, (Double(a) + (Double(b) - Double(a)) * t).rounded()))) }
            return Color(r: mix(previous.color.red, next.color.red), g: mix(previous.color.green, next.color.green),
                         b: mix(previous.color.blue, next.color.blue))
        }
        return stops[stops.count - 1].color
    }

    /// `spreadMethod` reflect/repeat. A radial gradient is one shading whose color function samples
    /// the stops periodically along the radius; a linear one is a tiling pattern whose cell holds
    /// the shading (mirrored in every second cell for reflect).
    private func renderRepeatingGradient(
        _ target: XmlElement, _ style: Style, _ transform: Matrix, content: inout String, source: (attribute: (String) -> String?, stops: [XmlElement], radial: Bool),
        spread: String, radial: Bool, numbers: [Double], stops: [(offset: Double, color: Color)], gradientAlpha: Double,
        units: String, bounds: Matrix, path: String
    ) -> Bool {
        guard let registerGradient else { return false }
        if source.attribute("gradientTransform") != nil {
            reports.append("SVG: a repeating gradient with a transform is not supported.")
            return false
        }
        let alpha = style.fillOpacity * gradientAlpha * style.groupOpacity
        let fillRule = style.evenOdd ? "W* n\n" : "W n\n"
        let alphaOperator = alpha < 1 ? "/\(alphaState("pair:\(Self.number(alpha)):1")) gs\n" : ""
        let shapeCtm = ctm

        if radial {
            let centerX = numbers[3], centerY = numbers[4], radius = numbers[5]
            if abs(numbers[0] - centerX) > 1e-9 || abs(numbers[1] - centerY) > 1e-9 {
                reports.append("SVG: a repeating radial gradient with an offset focal point is not supported.")
                return false
            }
            func farthest(_ left: Double, _ top: Double, _ width: Double, _ height: Double) -> Double {
                [(left, top), (left + width, top), (left, top + height), (left + width, top + height)]
                    .map { ((($0.0 - centerX) * ($0.0 - centerX)) + (($0.1 - centerY) * ($0.1 - centerY))).squareRoot() }.max()!
            }
            let extent: Double?
            if units == "objectBoundingBox" { extent = farthest(0, 0, 1, 1) }
            else if let box = targetBounds(target) { extent = farthest(box.e, box.f, box.a, box.d) }
            else { extent = nil }
            guard let extent, extent > 0, extent.isFinite else {
                reports.append("SVG: a repeating radial gradient without an extent is not supported.")
                return false
            }
            let periods = extent / radius
            guard periods <= 16 else {
                reports.append("SVG: a repeating radial gradient with too many periods is not supported.")
                return false
            }
            let sampleCount = 512
            let samples = (0..<sampleCount).map { index -> Color in
                var phase = Double(index) / Double(sampleCount - 1) * periods
                if spread == "reflect" {
                    phase = phase.truncatingRemainder(dividingBy: 2)
                    if phase > 1 { phase = 2 - phase }
                } else {
                    phase -= phase.rounded(.down)
                }
                return Self.color(at: phase, stops)
            }
            let name = registerGradient(SvgGradient(
                radial: true, coordinates: [centerX, centerY, 0, centerX, centerY, extent], stops: stops, extend: true, samples: samples))
            content += "q\n"
            appendMatrix(&content, transform)
            content += path + fillRule + alphaOperator
            appendMatrix(&content, bounds)
            content += "/\(name) sh\nQ\n"
            return true
        }

        guard let registerPattern else {
            reports.append("SVG: a repeating gradient without patterns is not supported.")
            return false
        }
        let (startX, startY, endX, endY) = (numbers[0], numbers[1], numbers[2], numbers[3])
        let length = ((endX - startX) * (endX - startX) + (endY - startY) * (endY - startY)).squareRoot()
        guard length > 0 else {
            reports.append("SVG: a repeating gradient without a length is not supported.")
            return false
        }
        let mirror = spread == "reflect"
        let forward = registerGradient(SvgGradient(radial: false, coordinates: [0, 0, length, 0], stops: stops, extend: false))
        var cell = "q\n/\(forward) sh\nQ\n"
        if mirror {
            let backward = registerGradient(SvgGradient(radial: false, coordinates: [2 * length, 0, length, 0], stops: stops, extend: false))
            cell += "q\n/\(backward) sh\nQ\n"
        }
        let angle = atan2(endY - startY, endX - startX)
        // Pattern space -> form space: the gradient axis, in bounding-box units if needed, under every cm.
        let axis = Matrix(cos(angle), sin(angle), -sin(angle), cos(angle), startX, startY)
        let matrix = Matrix.multiply(Matrix.multiply(shapeCtm, bounds), axis)
        let name = registerPattern(SvgPattern(
            x: 0, y: 0, width: mirror ? 2 * length : length, height: max(1, length),
            matrix: [matrix.a, matrix.b, matrix.c, matrix.d, matrix.e, matrix.f], content: cell))
        usedPatterns = true
        content += "q\n"
        appendMatrix(&content, transform)
        content += alphaOperator + "/Pattern cs\n/\(name) scn\n" + path + (style.evenOdd ? "f*\nQ\n" : "f\nQ\n")
        return true
    }

    // MARK: - Clip paths

    /// The operators that start a clip for `target` (the caller closes them with one `Q`), or nil
    /// after reporting a clip path it cannot apply.
    private func applyClip(_ reference: String, _ target: XmlElement, _ transform: Matrix) -> String? {
        var output = ""
        return applyClipCore(reference, target, transform, &output, transformApplied: false, depth: 0) ? output : nil
    }

    private func clipElement(_ reference: String) -> XmlElement? {
        guard reference.hasPrefix("url(#"), reference.hasSuffix(")"), let clip = clips[String(reference.dropFirst(5).dropLast())] else {
            reports.append("SVG: clipping path '\(reference)' is not found or supported.")
            return nil
        }
        return clip
    }

    private func applyClipCore(
        _ reference: String, _ target: XmlElement, _ transform: Matrix, _ content: inout String,
        transformApplied: Bool, depth: Int
    ) -> Bool {
        guard depth <= 16 else {
            reports.append("SVG: clipping paths are nested too deeply.")
            return false
        }
        guard let clip = clipElement(reference) else { return false }
        let children = clip.elements
        let units = clip.attribute("", "clipPathUnits") ?? "userSpaceOnUse"
        guard units == "userSpaceOnUse" || units == "objectBoundingBox" else {
            reports.append("SVG: this clipping path needs unsupported units.")
            return false
        }
        guard !children.isEmpty else {
            reports.append("SVG: an empty clipping path is not supported.")
            return false
        }
        let nested = children.compactMap { shape -> String? in
            guard let value = Self.property(shape, "clip-path"), value != "none" else { return nil }
            return value
        }
        var bounds = Matrix.identity
        if units == "objectBoundingBox" {
            guard let box = targetBounds(target) else {
                reports.append("SVG: this clipping path needs unsupported object bounding-box geometry.")
                return false
            }
            bounds = box
        }
        var path = ""
        for shape in children where !appendClipShape(shape, &path) { return false }

        var rule = Self.property(children[0], "clip-rule") ?? Self.property(clip, "clip-rule")
        if children.contains(where: { Self.property($0, "clip-rule") == "evenodd" }) { rule = "evenodd" }
        let clipOperator = rule == "evenodd" ? "W* n\n" : "W n\n"
        let clipTransform = { self.readTransform(clip.attribute("", "transform")) }

        var out = ""
        if !nested.isEmpty, children.count > 1 {
            // The union of (shape ∩ nested) is the intersection, over every choice of shape or nested
            // path per clipped child, of the union of the chosen terms: 2^k intersecting clips.
            let terms = children.map { shape -> String? in
                guard let own = Self.property(shape, "clip-path"), own != "none" else { return nil }
                return own
            }
            let clippedCount = terms.compactMap { $0 }.count
            guard clippedCount <= 4 else {
                reports.append("SVG: too many nested clipping paths in a multi-shape clipping path are not supported.")
                return false
            }
            if !transformApplied { out += "q\n"; appendMatrix(&out, transform) }
            let ownTransform = clipTransform()
            for mask in 0..<(1 << clippedCount) {
                var clause = ""
                var clippedIndex = 0
                for (index, shape) in children.enumerated() {
                    if let nestedReference = terms[index], mask & (1 << clippedIndex) != 0 {
                        guard appendNestedClipGeometry(nestedReference, &clause, depth: depth + 1) else { return false }
                    } else if !appendClipShape(shape, &clause) {
                        return false
                    }
                    if terms[index] != nil { clippedIndex += 1 }
                }
                out += "q\n"
                appendMatrix(&out, bounds)
                appendMatrix(&out, ownTransform)
                out += clause + "Q\n" + clipOperator
            }
            content += out
            return true
        }

        if nested.count == 1 {
            // The only shape is clipped by another path: apply that first, then add this shape's path.
            guard applyClipCore(nested[0], target, transform, &out, transformApplied: transformApplied, depth: depth + 1) else { return false }
            out += "q\n"
            appendMatrix(&out, bounds)
            appendMatrix(&out, clipTransform())
            out += path + "Q\n" + clipOperator
            content += out
            return true
        }

        if !transformApplied { out += "q\n"; appendMatrix(&out, transform) }
        out += "q\n"
        appendMatrix(&out, bounds)
        appendMatrix(&out, clipTransform())
        out += path + "Q\n" + clipOperator
        content += out
        return true
    }

    private func appendNestedClipGeometry(_ reference: String, _ path: inout String, depth: Int) -> Bool {
        guard depth <= 16 else {
            reports.append("SVG: clipping paths are nested too deeply.")
            return false
        }
        guard let clip = clipElement(reference) else { return false }
        let children = clip.elements
        guard !children.isEmpty else {
            reports.append("SVG: an empty clipping path is not supported.")
            return false
        }
        if children.contains(where: { Self.property($0, "clip-path").map { $0 != "none" } ?? false }) {
            reports.append("SVG: nested clipping paths inside a multi-shape clipping path are not supported.")
            return false
        }
        if (clip.attribute("", "clipPathUnits") ?? "userSpaceOnUse") != "userSpaceOnUse" {
            reports.append("SVG: object bounding-box units in a nested multi-shape clipping path are not supported.")
            return false
        }
        var geometry = ""
        for shape in children where !appendClipShape(shape, &geometry) { return false }
        path += "q\n"
        appendMatrix(&path, readTransform(clip.attribute("", "transform")))
        path += geometry + "Q\n"
        return true
    }

    private func appendClipShape(_ shape: XmlElement, _ path: inout String) -> Bool {
        let lengths: Set<String> = ["x", "y", "width", "height", "cx", "cy", "r", "rx", "ry"]
        for attribute in shape.attributes where lengths.contains(attribute.name.localName) {
            guard let (_, rest) = Self.readNumberPrefix(attribute.value.trimmingCharacters(in: .whitespaces)),
                  ["", "px"].contains(rest.trimmingCharacters(in: .whitespaces)) else {
                reports.append("SVG: clipping length '\(attribute.value)' is not supported.")
                return false
            }
        }
        if Self.property(shape, "display") == "none" { return true }
        if let visibility = Self.property(shape, "visibility"), visibility == "hidden" || visibility == "collapse" { return true }
        let transform = shape.attribute("", "transform")
        if let transform {
            path += "q\n"
            appendMatrix(&path, readTransform(transform))
        }
        let appended = appendClipShapeBody(shape, &path)
        if transform != nil { path += "Q\n" }
        return appended
    }

    private func appendClipShapeBody(_ shape: XmlElement, _ path: inout String) -> Bool {
        func number(_ name: String) -> Double? { Self.parseNumber(shape.attribute("", name)) }
        switch shape.name.localName {
        case "path":
            if let data = shape.attribute("", "d"), !data.isEmpty { buildPath(data, &path); return true }
        case "rect":
            let x = number("x") ?? 0, y = number("y") ?? 0, width = number("width") ?? 0, height = number("height") ?? 0
            guard width > 0, height > 0 else { return true }
            let radiusX = max(0, number("rx") ?? number("ry") ?? 0)
            let radiusY = max(0, number("ry") ?? number("rx") ?? 0)
            if radiusX > 0, radiusY > 0 {
                appendRoundedRectangle(&path, x, y, width, height, min(radiusX, width / 2), min(radiusY, height / 2))
            } else {
                path += "\(Self.number(x)) \(Self.number(y)) \(Self.number(width)) \(Self.number(height)) re\n"
            }
            return true
        case "circle", "ellipse":
            let circle = shape.name.localName == "circle"
            let radiusX = number(circle ? "r" : "rx") ?? 0
            let radiusY = circle ? radiusX : (number("ry") ?? 0)
            if radiusX > 0, radiusY > 0 { appendEllipse(&path, number("cx") ?? 0, number("cy") ?? 0, radiusX, radiusY) }
            return true
        default: break
        }
        reports.append("SVG: clipping shape <\(shape.name.localName)> is not supported.")
        return false
    }

    // MARK: - Markers

    private struct SvgVertex {
        var x, y, inX, inY, outX, outY: Double
        var start: Bool
        var end: Bool
    }

    private static func subpathVertices(_ points: [(Double, Double)]) -> [SvgVertex] {
        guard points.count >= 2 else { return [] }
        return points.indices.map { index in
            let previous = index == 0 ? points[0] : points[index - 1]
            let next = index == points.count - 1 ? points[index] : points[index + 1]
            let inX = index == 0 ? points[1].0 - points[0].0 : points[index].0 - previous.0
            let inY = index == 0 ? points[1].1 - points[0].1 : points[index].1 - previous.1
            let outX = index == points.count - 1 ? inX : next.0 - points[index].0
            let outY = index == points.count - 1 ? inY : next.1 - points[index].1
            return SvgVertex(x: points[index].0, y: points[index].1, inX: inX, inY: inY, outX: outX, outY: outY,
                             start: index == 0, end: index == points.count - 1)
        }
    }

    private static func markerReference(_ element: XmlElement, _ name: String) -> String? {
        let value = element.attribute("", name) ?? element.attribute("", "marker")
        guard let value, !value.isEmpty, value != "none" else { return nil }
        return value
    }

    /// Draws `marker-start`/`-mid`/`-end` at the vertices of a shape (in the shape's user space).
    private func renderMarkers(
        _ element: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String,
        _ vertices: [SvgVertex], _ depth: Int
    ) {
        let start = Self.markerReference(element, "marker-start")
        let mid = Self.markerReference(element, "marker-mid")
        let end = Self.markerReference(element, "marker-end")
        guard !vertices.isEmpty, start != nil || mid != nil || end != nil else { return }

        for vertex in vertices {
            if let start, vertex.start { drawMarker(start, vertex, vertex.outX, vertex.outY, reverse: true, style, transform, &content, depth) }
            if let end, vertex.end { drawMarker(end, vertex, vertex.inX, vertex.inY, reverse: true, style, transform, &content, depth) }
            if let mid, !vertex.start, !vertex.end {
                let lengthIn = (vertex.inX * vertex.inX + vertex.inY * vertex.inY).squareRoot()
                let lengthOut = (vertex.outX * vertex.outX + vertex.outY * vertex.outY).squareRoot()
                var directionX = (lengthIn > 0 ? vertex.inX / lengthIn : 0) + (lengthOut > 0 ? vertex.outX / lengthOut : 0)
                var directionY = (lengthIn > 0 ? vertex.inY / lengthIn : 0) + (lengthOut > 0 ? vertex.outY / lengthOut : 0)
                if abs(directionX) + abs(directionY) < 1e-9 { directionX = vertex.outX; directionY = vertex.outY }
                drawMarker(mid, vertex, directionX, directionY, reverse: false, style, transform, &content, depth)
            }
        }
    }

    private func drawMarker(
        _ reference: String, _ vertex: SvgVertex, _ directionX: Double, _ directionY: Double, reverse: Bool,
        _ style: Style, _ transform: Matrix, _ content: inout String, _ depth: Int
    ) {
        guard let open = reference.range(of: "#"), let close = reference.range(of: ")", range: open.upperBound..<reference.endIndex),
              let marker = ids[String(reference[open.upperBound..<close.lowerBound])], marker.name.localName == "marker" else {
            reports.append("SVG: the marker '\(reference)' is not found.")
            return
        }
        if marker.attribute("", "viewBox") != nil {
            reports.append("SVG: a marker with a view box is not drawn.")
            return
        }
        func number(_ name: String, _ fallback: Double) -> Double { Self.parseNumber(marker.attribute("", name)) ?? fallback }
        let width = number("markerWidth", 3), height = number("markerHeight", 3)
        let refX = number("refX", 0), refY = number("refY", 0)
        let scale = (marker.attribute("", "markerUnits") ?? "strokeWidth") == "userSpaceOnUse" ? 1 : max(0.1, style.strokeWidth)
        let orient = marker.attribute("", "orient") ?? "0"
        var angle: Double
        if orient == "auto" { angle = atan2(directionY, directionX) * 180 / .pi }
        else if orient == "auto-start-reverse", reverse { angle = atan2(directionY, directionX) * 180 / .pi + 180 }
        else { angle = Self.parseNumber(orient) ?? 0 }
        if (directionX * directionX + directionY * directionY).squareRoot() < 1e-9, orient.hasPrefix("auto") { angle = 0 }

        let radians = -angle * .pi / 180
        let n = Self.number
        var output = "q\n"
        appendMatrix(&output, transform)
        output += "\(n(cos(radians) * scale)) \(n(sin(radians) * scale)) \(n(-sin(radians) * scale)) \(n(cos(radians) * scale)) \(n(vertex.x)) \(n(vertex.y)) cm\n"
        output += "1 0 0 1 \(n(-refX)) \(n(-refY)) cm\n0 0 \(n(width)) \(n(height)) re W n\n"
        // Inside a marker only plain shapes are supported: no opacity, gradients or clip paths.
        let savedAlpha = alphaState, savedGradients = gradients, savedClips = clips
        alphaState = { _ in "UNSUPPORTED-MARKER" }
        gradients = [:]
        clips = [:]
        let markerStyle = readStyle(marker, Style())
        for child in marker.elements { renderElement(child, markerStyle, &output, depth: depth + 1) }
        alphaState = savedAlpha
        gradients = savedGradients
        clips = savedClips
        output += "Q\n"
        if output.contains("UNSUPPORTED-MARKER") {
            reports.append("SVG: a marker that needs unsupported content is not drawn.")
        } else {
            content += output
        }
    }

    // MARK: - Images

    /// Draws an embedded (`data:` URI) PNG or JPEG into its box; other references are reported.
    private func renderImage(_ element: XmlElement, _ content: inout String) {
        guard let reference = element.attribute("", "href") ?? element.attribute(Self.xlink, "href"), !reference.isEmpty else {
            reports.append("SVG: an image without a reference is not drawn.")
            return
        }
        guard let registerImage, reference.lowercased().hasPrefix("data:") else {
            reports.append("SVG: an embedded image with an external reference is not drawn.")
            return
        }
        guard let marker = reference.range(of: ";base64,", options: .caseInsensitive) else {
            reports.append("SVG: an embedded image that is not base64 encoded is not drawn.")
            return
        }
        let mediaType: ImageMediaType
        switch reference[reference.index(reference.startIndex, offsetBy: 5)..<marker.lowerBound].lowercased() {
        case "image/png": mediaType = .png
        case "image/jpeg", "image/jpg": mediaType = .jpeg
        default:
            reports.append("SVG: an embedded image of an unsupported type is not drawn.")
            return
        }
        // Foundation 6.0 on Linux decodes text without any base64 character to empty data instead of nil.
        guard let data = Data(base64Encoded: String(reference[marker.upperBound...]), options: .ignoreUnknownCharacters),
              !data.isEmpty else {
            reports.append("SVG: an embedded image is not valid base64 and is not drawn.")
            return
        }
        guard let handle = registerImage(Array(data), mediaType) else {
            reports.append("SVG: an embedded image could not be embedded and is not drawn.")
            return
        }
        let x = element.attribute("", "x").map { parseLength($0, "x", pixels: true) } ?? 0
        let y = element.attribute("", "y").map { parseLength($0, "y", pixels: true) } ?? 0
        // Without a size the image keeps its intrinsic one; the handle is in points.
        let naturalWidth = handle.width * Self.pixelsPerInch / 72
        let naturalHeight = handle.height * Self.pixelsPerInch / 72
        var width = element.attribute("", "width").map { parseLength($0, "width", pixels: true) } ?? 0
        var height = element.attribute("", "height").map { parseLength($0, "height", pixels: true) } ?? 0
        if width <= 0, height <= 0 { width = naturalWidth; height = naturalHeight }
        else if width <= 0 { width = height * naturalWidth / naturalHeight }
        else if height <= 0 { height = width * naturalHeight / naturalWidth }
        guard width > 0, height > 0 else {
            reports.append("SVG: an embedded image without a usable size is not drawn.")
            return
        }
        let n = Self.number
        content += "q\n\(n(x)) \(n(y)) \(n(width)) \(n(height)) re W n\n"
        // The unit square of the image is mapped to the box; the content space grows downwards.
        content += "\(n(width)) 0 0 \(n(-height)) \(n(x)) \(n(y + height)) cm\n/\(handle.resourceName) Do\nQ\n"
    }

    // MARK: - Text

    private struct TextSegment {
        var text: String
        var style: Style
        var x: Double?
        var y: Double?
        var dx = 0.0
        var dy = 0.0
        var rotate: Double
        var textLength: Double?
    }

    private static let xmlSpace = "http://www.w3.org/XML/1998/namespace"

    private func rotations(_ element: XmlElement) -> [Double]? {
        guard let value = element.attribute("", "rotate") else { return nil }
        let parts = value.split(whereSeparator: { $0.isWhitespace })
        if parts.isEmpty {
            reports.append("SVG: an empty rotation list is ignored.")
            return nil
        }
        var result: [Double] = []
        for part in parts {
            guard let rotation = Double(part) else {
                reports.append("SVG: the rotation '\(part)' is not a number; the text is not rotated.")
                return nil
            }
            result.append(rotation)
        }
        return result
    }

    private func rotation(_ element: XmlElement) -> Double {
        guard let list = rotations(element) else { return 0 }
        if list.count > 1 {
            reports.append("SVG: a rotation per glyph on a tspan is not supported; the text is not rotated.")
            return 0
        }
        return list[0]
    }

    /// Draws single-line text with positioned `tspan`s. Text it cannot place is reported and skipped.
    private func renderText(_ element: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String) {
        if element.attributes.contains(where: { $0.name.localName == "dx" || $0.name.localName == "dy" }) {
            reports.append("SVG: complex texts are not drawn.")
            return
        }
        var list = rotations(element)
        let rotate = list?.count == 1 ? list![0] : 0
        let textLength = element.attribute("", "textLength").map { parseLength($0, "textLength", pixels: true) }
        let x = element.attribute("", "x").map { Self.parseNumber($0) } ?? 0
        let y = element.attribute("", "y").map { Self.parseNumber($0) } ?? 0
        let preserve = element.attribute(Self.xmlSpace, "space") == "preserve"

        var segments: [TextSegment] = []
        var started = false
        var pendingSpace = false
        func collect(_ parent: XmlElement, _ current: Style, _ depth: Int) -> Bool {
            if depth > 32 { return false }
            for node in parent.children {
                switch node {
                case let .text(text):
                    var value = ""
                    for character in text {
                        if !preserve, character == " " || character == "\t" || character == "\r" || character == "\n" {
                            pendingSpace = started
                            continue
                        }
                        if pendingSpace { value.append(" "); pendingSpace = false }
                        value.append(character)
                        started = true
                    }
                    if !value.isEmpty { segments.append(TextSegment(text: value, style: current, x: nil, y: nil, rotate: rotate, textLength: textLength)) }
                case let .element(span):
                    let unsupported = ["rotate", "textLength", "lengthAdjust", "transform", "clip-path"]
                    guard span.name.localName == "tspan",
                          !span.attributes.contains(where: { unsupported.contains($0.name.localName) || ($0.name.namespace == Self.xmlSpace && $0.name.localName == "space") })
                    else { return false }
                    let child = readStyle(span, current)
                    if child.textAnchor != style.textAnchor || child.clipPath != nil { return false }
                    if child.displayNone { continue }
                    let before = segments.count
                    if !collect(span, child, depth + 1) { return false }
                    if segments.count > before {
                        // x/y place the cursor absolutely, dx/dy shift it; both belong to the first text of the tspan.
                        func length(_ name: String) -> Double? { span.attribute("", name).map { parseLength($0, name, pixels: true) } }
                        segments[before].x = length("x") ?? segments[before].x
                        segments[before].y = length("y") ?? segments[before].y
                        segments[before].dx = length("dx") ?? 0
                        segments[before].dy = length("dy") ?? 0
                        if span.attribute("", "rotate") != nil { segments[before].rotate = rotation(span) }
                        if let spanLength = length("textLength") { segments[before].textLength = spanLength }
                    }
                }
            }
            return true
        }
        guard collect(element, style, 0) else {
            reports.append("SVG: complex texts are not drawn.")
            return
        }
        if segments.isEmpty { return }
        if let glyphRotations = list, glyphRotations.count > 1 {
            if textLength != nil || segments.contains(where: { $0.textLength != nil }) {
                reports.append("SVG: a rotation per glyph combined with textLength is not supported; the text is not rotated.")
                list = nil
            } else {
                if segments.contains(where: { abs($0.rotate) > 1e-9 }) {
                    reports.append("SVG: a tspan rotation combined with a rotation per glyph is not supported; the outer list is used.")
                }
                var expanded: [TextSegment] = []
                var glyph = 0
                for segment in segments {
                    var first = true
                    for character in segment.text {
                        var piece = segment
                        piece.text = String(character)
                        piece.rotate = glyphRotations[min(glyph, glyphRotations.count - 1)]
                        if !first { piece.x = nil; piece.y = nil; piece.dx = 0; piece.dy = 0 }
                        expanded.append(piece)
                        first = false
                        glyph += 1
                    }
                }
                segments = expanded
            }
        }
        if segments.contains(where: { $0.style.visible && $0.style.stroke != nil }) { reports.append("SVG: text strokes are not drawn.") }
        if segments.allSatisfy({ !$0.style.visible || $0.style.fill == nil }) { return }

        var rendered: [(style: Style, content: String, width: Double)] = []
        for segment in segments {
            guard let part = renderText?(segment.text, segment.style.fontFamily, segment.style.fontBold, segment.style.fontItalic,
                                         segment.style.fontSize, segment.style.fill ?? .black) else {
                reports.append("SVG: texts with unsupported positioning or characters are not drawn.")
                return
            }
            rendered.append((segment.style, part.content, part.width))
        }
        guard let x, let y else {
            reports.append("SVG: texts with unsupported positioning or characters are not drawn.")
            return
        }
        // An anchored text is offset as a whole; a tspan that places itself starts on its own.
        let totalWidth = rendered.reduce(0) { $0 + $1.width }
        let anchored = segments.allSatisfy { $0.x == nil && $0.y == nil }
        let offset = anchored ? (style.textAnchor == "middle" ? totalWidth / 2 : style.textAnchor == "end" ? totalWidth : 0) : 0
        content += "q\n"
        appendMatrix(&content, transform)
        var cursor = x - offset
        var baseline = y
        for (index, part) in rendered.enumerated() {
            let segment = segments[index]
            if let placed = segment.x { cursor = placed }
            if let placed = segment.y { baseline = placed }
            cursor += segment.dx
            baseline += segment.dy
            let advance = segment.textLength ?? part.width
            if part.style.visible, part.style.fill != nil {
                content += "q\n"
                let alpha = part.style.fillOpacity * part.style.fillAlpha * part.style.groupOpacity
                if alpha < 1 { content += "/\(alphaState("pair:\(Self.number(alpha)):1")) gs\n" }
                if abs(segment.rotate) > 1e-9 {
                    // SVG rotates clockwise and the content space grows downwards.
                    let radians = segment.rotate * .pi / 180
                    let n = Self.number
                    content += "\(n(cos(radians))) \(n(sin(radians))) \(n(-sin(radians))) \(n(cos(radians))) \(n(cursor)) \(n(baseline)) cm\n1 0 0 -1 0 0 cm\n"
                } else {
                    content += "1 0 0 -1 \(Self.number(cursor)) \(Self.number(baseline)) cm\n"
                }
                if let length = segment.textLength, part.width > 0 {
                    content += "\(Self.number(length / part.width)) 0 0 1 0 0 cm\n" // the glyphs are stretched
                }
                content += part.content + "Q\n"
            }
            cursor += advance
        }
        content += "Q\n"
    }

    // MARK: - Stroke paint

    /// Strokes a shape with a gradient or pattern: the paint server fills the shape, limited to the
    /// stroke by an alpha soft mask made from the stroke itself. The element's own transform and
    /// clip are applied by the nested `renderElement` calls.
    private func renderStrokePaint(
        _ element: XmlElement, _ style: Style, _ content: inout String, _ depth: Int, _ paint: String,
        _ registerAlphaMask: (String, Double, Double, Double, Double) -> String
    ) {
        var silhouette = style
        silhouette.strokePaint = nil
        silhouette.fill = nil
        silhouette.paintServer = nil
        silhouette.groupOpacity = 1
        silhouette.ownOpacity = nil
        silhouette.mask = nil
        silhouette.stroke = .black
        silhouette.strokeAlpha = 1
        silhouette.strokeOpacity = 1

        // The silhouette is plain: no paint servers, opacity, text or forms, and its warnings are dropped.
        let saved = (alphaState, registerForm, renderText, registerMask, registerImage, registerGradient, registerPattern)
        let before = reports.count
        var mask = ""
        alphaState = { _ in "UNSUPPORTED-SILHOUETTE" }
        renderElement(element, silhouette, &mask, depth: depth + 1, forced: silhouette)
        reports.removeSubrange(before...)
        guard !mask.contains("UNSUPPORTED-SILHOUETTE") else {
            alphaState = saved.0
            reports.append("SVG: the stroke paint 'url(#\(paint))' is not applied.")
            return
        }
        alphaState = saved.0
        let state = registerAlphaMask(mask, box.minX, box.minY, box.maxX, box.maxY)

        var paintStyle = style
        paintStyle.stroke = nil
        paintStyle.strokePaint = nil
        paintStyle.mask = nil
        paintStyle.ownOpacity = nil
        paintStyle.groupOpacity = 1
        paintStyle.fill = nil
        paintStyle.paintServer = paint
        content += "q\n/\(state) gs\n"
        renderElement(element, paintStyle, &content, depth: depth + 1, forced: paintStyle)
        content += "Q\n"
    }

    // MARK: - Patterns

    /// Fills a shape with a tiling pattern. Returns false after reporting a pattern it cannot draw.
    private func renderPattern(
        _ target: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String, _ reference: XmlElement, _ depth: Int
    ) -> Bool {
        guard style.visible else { return true }
        guard let source = resolveChain(reference, patterns, "pattern") else { return false }
        let units = source.attribute("patternUnits") ?? "objectBoundingBox"
        let contentUnits = source.attribute("patternContentUnits") ?? "userSpaceOnUse"
        let valid = ["userSpaceOnUse", "objectBoundingBox"]
        guard let registerPattern, valid.contains(units), valid.contains(contentUnits),
              !(units == "objectBoundingBox" && source.attribute("patternTransform") != nil),
              source.attribute("viewBox") == nil else {
            reports.append("SVG: this pattern's units, reference or view box are not supported.")
            return false
        }
        func coordinate(_ name: String, _ fallback: Double) -> Double? {
            guard let value = source.attribute(name) else { return fallback }
            guard let (number, rest) = Self.readNumberPrefix(value.trimmingCharacters(in: .whitespaces)) else { return nil }
            switch rest.trimmingCharacters(in: .whitespaces) {
            case "": return number
            case "px" where units == "userSpaceOnUse": return number
            case "%" where units == "objectBoundingBox": return number / 100
            default: return nil
            }
        }
        var x = coordinate("x", 0), y = coordinate("y", 0)
        var width = coordinate("width", 0), height = coordinate("height", 0)
        var bounds = Matrix.identity
        if units == "objectBoundingBox" || contentUnits == "objectBoundingBox" {
            guard let box = targetBounds(target) else {
                reports.append("SVG: pattern object bounding-box geometry is not supported.")
                return false
            }
            bounds = box
        }
        if units == "objectBoundingBox" {
            x = x.map { bounds.e + $0 * bounds.a }
            y = y.map { bounds.f + $0 * bounds.d }
            width = width.map { $0 * bounds.a }
            height = height.map { $0 * bounds.d }
        }
        guard let x, let y, let width, let height, width > 0, height > 0, (x + width).isFinite, (y + height).isFinite else {
            reports.append("SVG: pattern dimensions are not supported.")
            return false
        }
        guard let path = shapePath(target, "patterns") else { return false }

        // The tile is drawn with plain shapes, gradients and images: no opacity, text, masks or forms.
        let before = reports.count
        var inner = ""
        if contentUnits == "objectBoundingBox" { inner += "q\n"; appendMatrix(&inner, bounds) }
        let patternStyle = readStyle(reference, Style())
        let saved = (alphaState, registerForm, renderText, registerMask)
        let shapeCtm = ctm
        alphaState = { _ in "UNSUPPORTED" }
        registerForm = nil; renderText = nil; registerMask = nil
        ctm = .identity // the tile is its own space
        for child in source.children { renderElement(child, patternStyle, &inner, depth: depth + 1) }
        ctm = shapeCtm
        (alphaState, registerForm, renderText, registerMask) = saved
        if contentUnits == "objectBoundingBox" { inner += "Q\n" }
        let matrix = Matrix.multiply(ctm, readTransform(source.attribute("patternTransform")))
        let innerReports = Array(reports[before...])
        if !innerReports.isEmpty || inner.contains("/UNSUPPORTED gs") {
            reports.removeSubrange(before...)
            reports.append("SVG: pattern content requiring unsupported elements or opacity is not drawn.")
            reports.append(contentsOf: innerReports)
            return false
        }
        let name = registerPattern(SvgPattern(x: x, y: y, width: width, height: height,
                                              matrix: [matrix.a, matrix.b, matrix.c, matrix.d, matrix.e, matrix.f], content: inner))
        usedPatterns = true
        content += "q\n"
        appendMatrix(&content, transform)
        let alpha = style.fillOpacity * style.groupOpacity
        if alpha < 1 { content += "/\(alphaState("pair:\(Self.number(alpha)):1")) gs\n" }
        content += "/Pattern cs\n/\(name) scn\n" + path + (style.evenOdd ? "f*\nQ\n" : "f\nQ\n")
        return true
    }

    // MARK: - Shapes

    private func renderPath(_ element: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String, _ depth: Int) {
        guard let data = element.attribute("", "d"), !data.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        content += "q\n"
        appendMatrix(&content, transform)
        markerSubpaths = []
        buildPath(data, &content)
        let subpaths = markerSubpaths ?? []
        markerSubpaths = nil
        paint(&content, style)
        content += "Q\n"
        renderMarkers(element, style, transform, &content, subpaths.flatMap(Self.subpathVertices), depth)
    }

    private func renderRect(_ element: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String) {
        func value(_ name: String) -> Double? { Self.parseNumber(element.attribute("", name)) }
        let x = value("x") ?? 0, y = value("y") ?? 0
        let width = value("width") ?? 0, height = value("height") ?? 0
        let rx = value("rx"), ry = value("ry")
        guard width > 0, height > 0 else { return }
        content += "q\n"
        appendMatrix(&content, transform)
        if let radiusX = rx, let radiusY = ry, radiusX > 0, radiusY > 0 {
            appendRoundedRectangle(&content, x, y, width, height, min(radiusX, width / 2), min(radiusY, height / 2))
        } else if let onlyX = rx, onlyX > 0 {
            appendRoundedRectangle(&content, x, y, width, height, min(onlyX, width / 2), min(onlyX, height / 2))
        } else {
            content += "\(Self.number(x)) \(Self.number(y)) \(Self.number(width)) \(Self.number(height)) re\n"
        }
        paint(&content, style)
        content += "Q\n"
    }

    private func renderEllipse(_ element: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String, circle: Bool) {
        func value(_ name: String) -> Double? { Self.parseNumber(element.attribute("", name)) }
        let centerX = value("cx") ?? 0, centerY = value("cy") ?? 0
        let radiusX = circle ? (value("r") ?? 0) : (value("rx") ?? 0)
        let radiusY = circle ? radiusX : (value("ry") ?? 0)
        guard radiusX > 0, radiusY > 0 else { return }
        content += "q\n"
        appendMatrix(&content, transform)
        appendEllipse(&content, centerX, centerY, radiusX, radiusY)
        paint(&content, style)
        content += "Q\n"
    }

    private func renderLine(_ element: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String, _ depth: Int) {
        func value(_ name: String) -> Double { Self.parseNumber(element.attribute("", name)) ?? 0 }
        content += "q\n"
        appendMatrix(&content, transform)
        content += "\(Self.number(value("x1"))) \(Self.number(value("y1"))) m\n"
        content += "\(Self.number(value("x2"))) \(Self.number(value("y2"))) l\n"
        paint(&content, style, withFill: false)
        content += "Q\n"
        let (x1, y1, x2, y2) = (value("x1"), value("y1"), value("x2"), value("y2"))
        renderMarkers(element, style, transform, &content, [
            SvgVertex(x: x1, y: y1, inX: 0, inY: 0, outX: x2 - x1, outY: y2 - y1, start: true, end: false),
            SvgVertex(x: x2, y: y2, inX: x2 - x1, inY: y2 - y1, outX: 0, outY: 0, start: false, end: true),
        ], depth)
    }

    private func renderPolyline(_ element: XmlElement, _ style: Style, _ transform: Matrix, _ content: inout String, close: Bool, _ depth: Int) {
        guard let points = Self.parseNumbers(element.attribute("", "points")), points.count >= 4 else { return }
        content += "q\n"
        appendMatrix(&content, transform)
        content += "\(Self.number(points[0])) \(Self.number(points[1])) m\n"
        var index = 2
        while index + 1 < points.count {
            content += "\(Self.number(points[index])) \(Self.number(points[index + 1])) l\n"
            index += 2
        }
        if close { content += "h\n" }
        paint(&content, style)
        content += "Q\n"
        let pairs = stride(from: 0, to: points.count - 1, by: 2).map { (points[$0], points[$0 + 1]) }
        renderMarkers(element, style, transform, &content, Self.subpathVertices(pairs), depth)
    }

    // MARK: - Painting

    /// Writes the fill and stroke operators of the current path.
    private func paint(_ content: inout String, _ style: Style, withFill: Bool = true) {
        let fillColor = withFill && style.visible ? style.fill : nil
        let strokeColor = style.visible && style.strokeWidth > 0 ? style.stroke : nil
        guard fillColor != nil || strokeColor != nil else {
            content += "n\n" // end the path without painting
            return
        }
        let fillAlpha = style.fillOpacity * style.fillAlpha * style.groupOpacity
        let strokeAlpha = style.strokeOpacity * style.strokeAlpha * style.groupOpacity
        if let fill = fillColor {
            content += "\(Self.number(Double(fill.red) / 255)) \(Self.number(Double(fill.green) / 255)) \(Self.number(Double(fill.blue) / 255)) rg\n"
        }
        if let stroke = strokeColor {
            content += "\(Self.number(Double(stroke.red) / 255)) \(Self.number(Double(stroke.green) / 255)) \(Self.number(Double(stroke.blue) / 255)) RG\n"
            content += "\(Self.number(style.strokeWidth)) w\n"
            appendStrokeSettings(&content, style)
        }
        // One ExtGState carries both alphas; two separate ones would reset each other.
        let a = fillColor != nil ? fillAlpha : 1, b = strokeColor != nil ? strokeAlpha : 1
        if a < 1 || b < 1 { content += "/\(alphaState("pair:\(Self.number(a)):\(Self.number(b))")) gs\n" }
        switch (fillColor != nil, strokeColor != nil, style.evenOdd) {
        case (true, true, true): content += "B*\n"
        case (true, true, false): content += "B\n"
        case (true, false, true): content += "f*\n"
        case (true, false, false): content += "f\n"
        default: content += "S\n"
        }
    }

    private func appendStrokeSettings(_ content: inout String, _ style: Style) {
        if let dashes = style.dashArray, !dashes.isEmpty {
            content += "[" + dashes.map(Self.number).joined(separator: " ") + "] \(Self.number(style.dashOffset)) d\n"
        }
        if style.lineCap != 0 { content += "\(style.lineCap) J\n" }
        if style.lineJoin != 0 { content += "\(style.lineJoin) j\n" }
        if style.miterLimit != 4 { content += "\(Self.number(style.miterLimit)) M\n" }
    }

    private func appendEllipse(_ content: inout String, _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) {
        let kx = rx * Self.ellipseKappa, ky = ry * Self.ellipseKappa
        let n = Self.number
        content += "\(n(cx + rx)) \(n(cy)) m\n"
        content += "\(n(cx + rx)) \(n(cy + ky)) \(n(cx + kx)) \(n(cy + ry)) \(n(cx)) \(n(cy + ry)) c\n"
        content += "\(n(cx - kx)) \(n(cy + ry)) \(n(cx - rx)) \(n(cy + ky)) \(n(cx - rx)) \(n(cy)) c\n"
        content += "\(n(cx - rx)) \(n(cy - ky)) \(n(cx - kx)) \(n(cy - ry)) \(n(cx)) \(n(cy - ry)) c\n"
        content += "\(n(cx + kx)) \(n(cy - ry)) \(n(cx + rx)) \(n(cy - ky)) \(n(cx + rx)) \(n(cy)) c\nh\n"
    }

    private func appendRoundedRectangle(
        _ content: inout String, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ rx: Double, _ ry: Double
    ) {
        let kx = rx * Self.ellipseKappa, ky = ry * Self.ellipseKappa
        let n = Self.number
        content += "\(n(x + rx)) \(n(y)) m\n"
        content += "\(n(x + w - rx)) \(n(y)) l\n"
        content += "\(n(x + w - rx + kx)) \(n(y)) \(n(x + w)) \(n(y + ry - ky)) \(n(x + w)) \(n(y + ry)) c\n"
        content += "\(n(x + w)) \(n(y + h - ry)) l\n"
        content += "\(n(x + w)) \(n(y + h - ry + ky)) \(n(x + w - rx + kx)) \(n(y + h)) \(n(x + w - rx)) \(n(y + h)) c\n"
        content += "\(n(x + rx)) \(n(y + h)) l\n"
        content += "\(n(x + rx - kx)) \(n(y + h)) \(n(x)) \(n(y + h - ry + ky)) \(n(x)) \(n(y + h - ry)) c\n"
        content += "\(n(x)) \(n(y + ry)) l\n"
        content += "\(n(x)) \(n(y + ry - ky)) \(n(x + rx - kx)) \(n(y)) \(n(x + rx)) \(n(y)) c\nh\n"
    }

    // MARK: - Path data

    private struct PathScanner {
        private let chars: [Character]
        private var position = 0
        init(_ text: String) { chars = Array(text) }

        private mutating func skipSeparators() {
            while position < chars.count, chars[position].isWhitespace || chars[position] == "," { position += 1 }
        }

        mutating func readCommand() -> Character? {
            skipSeparators()
            guard position < chars.count, chars[position].isLetter else { return nil }
            position += 1
            return chars[position - 1]
        }

        mutating func readNumber() -> Double? {
            skipSeparators()
            guard position < chars.count, let (value, end) = SvgConverter.readNumber(chars, at: position) else { return nil }
            position = end
            return value
        }

        mutating func peekNumber() -> Bool {
            var index = position
            while index < chars.count, chars[index].isWhitespace || chars[index] == "," { index += 1 }
            guard index < chars.count else { return false }
            let next = chars[index]
            return next.isASCII && next.isNumber || next == "-" || next == "+" || next == "."
        }
    }

    /// The points of the last `buildPath` run when `collected` was set (bounding boxes for gradients).
    private var collected: [(Double, Double)]?
    /// The on-curve vertices of each subpath of the last `buildPath` run (markers), when set.
    private var markerSubpaths: [[(Double, Double)]]?

    private func buildPath(_ data: String, _ content: inout String) {
                var scanner = PathScanner(data)
        var currentX = 0.0, currentY = 0.0, startX = 0.0, startY = 0.0
        var lastControlX = 0.0, lastControlY = 0.0
        var hasControl = false
        var previous: Character = "\0"
        let n = Self.number

        while let command = scanner.readCommand() {
            let relative = command.isLowercase
            let upper = Character(command.uppercased())
            var first = true
            repeat {
                switch upper {
                case "M":
                    guard var x = scanner.readNumber(), var y = scanner.readNumber() else { return }
                    if relative { x += currentX; y += currentY }
                    if first {
                        content += "\(n(x)) \(n(y)) m\n"
                        markerSubpaths?.append([(x, y)])
                        startX = x; startY = y
                    } else {
                        content += "\(n(x)) \(n(y)) l\n" // further pairs after a moveto are line commands
                    }
                    currentX = x; currentY = y
                    collected?.append((x, y))
                case "L":
                    guard var x = scanner.readNumber(), var y = scanner.readNumber() else { return }
                    if relative { x += currentX; y += currentY }
                    content += "\(n(x)) \(n(y)) l\n"
                    currentX = x; currentY = y
                    collected?.append((x, y))
                case "H":
                    guard var x = scanner.readNumber() else { return }
                    if relative { x += currentX }
                    content += "\(n(x)) \(n(currentY)) l\n"
                    collected?.append((x, currentY))
                    currentX = x
                case "V":
                    guard var y = scanner.readNumber() else { return }
                    if relative { y += currentY }
                    content += "\(n(currentX)) \(n(y)) l\n"
                    collected?.append((currentX, y))
                    currentY = y
                case "C":
                    guard var x1 = scanner.readNumber(), var y1 = scanner.readNumber(), var x2 = scanner.readNumber(),
                          var y2 = scanner.readNumber(), var x = scanner.readNumber(), var y = scanner.readNumber() else { return }
                    if relative { x1 += currentX; y1 += currentY; x2 += currentX; y2 += currentY; x += currentX; y += currentY }
                    appendCurve(&content, currentX, currentY, x1, y1, x2, y2, x, y)
                    lastControlX = x2; lastControlY = y2; hasControl = true
                    currentX = x; currentY = y
                case "S":
                    guard var x2 = scanner.readNumber(), var y2 = scanner.readNumber(), var x = scanner.readNumber(),
                          var y = scanner.readNumber() else { return }
                    if relative { x2 += currentX; y2 += currentY; x += currentX; y += currentY }
                    let smooth = (previous == "C" || previous == "S") && hasControl
                    let x1 = smooth ? 2 * currentX - lastControlX : currentX
                    let y1 = smooth ? 2 * currentY - lastControlY : currentY
                    appendCurve(&content, currentX, currentY, x1, y1, x2, y2, x, y)
                    lastControlX = x2; lastControlY = y2; hasControl = true
                    currentX = x; currentY = y
                case "Q":
                    guard var qx = scanner.readNumber(), var qy = scanner.readNumber(), var x = scanner.readNumber(),
                          var y = scanner.readNumber() else { return }
                    if relative { qx += currentX; qy += currentY; x += currentX; y += currentY }
                    appendQuadratic(&content, currentX, currentY, qx, qy, x, y)
                    lastControlX = qx; lastControlY = qy; hasControl = true
                    currentX = x; currentY = y
                case "T":
                    guard var x = scanner.readNumber(), var y = scanner.readNumber() else { return }
                    if relative { x += currentX; y += currentY }
                    let smooth = (previous == "Q" || previous == "T") && hasControl
                    let qx = smooth ? 2 * currentX - lastControlX : currentX
                    let qy = smooth ? 2 * currentY - lastControlY : currentY
                    appendQuadratic(&content, currentX, currentY, qx, qy, x, y)
                    lastControlX = qx; lastControlY = qy; hasControl = true
                    currentX = x; currentY = y
                case "A":
                    guard let radiusX = scanner.readNumber(), let radiusY = scanner.readNumber(),
                          let rotation = scanner.readNumber(), let largeArc = scanner.readNumber(),
                          let sweep = scanner.readNumber(), var x = scanner.readNumber(), var y = scanner.readNumber() else { return }
                    if relative { x += currentX; y += currentY }
                    appendArc(&content, currentX, currentY, radiusX, radiusY, rotation, largeArc != 0, sweep != 0, x, y)
                    currentX = x; currentY = y
                case "Z":
                    content += "h\n"
                    currentX = startX; currentY = startY
                    hasControl = false
                default:
                    reports.append("SVG: an unknown path command was ignored.")
                    return
                }
                if markerSubpaths != nil, "LHVCSQTA".contains(upper), !markerSubpaths!.isEmpty,
                   let last = markerSubpaths![markerSubpaths!.count - 1].last, last.0 != currentX || last.1 != currentY {
                    markerSubpaths![markerSubpaths!.count - 1].append((currentX, currentY))
                }
                first = false
                previous = upper // per segment, so a repeated S/T reflects its own predecessor
            } while upper != "Z" && scanner.peekNumber()
        }
    }

    private func appendCurve(
        _ content: inout String, _ sx: Double, _ sy: Double, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double, _ y: Double
    ) {
        content += "\(Self.number(x1)) \(Self.number(y1)) \(Self.number(x2)) \(Self.number(y2)) \(Self.number(x)) \(Self.number(y)) c\n"
        if collected != nil {
            for step in 1...8 {
                let t = Double(step) / 8, u = 1 - t
                collected!.append((
                    u * u * u * sx + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t * x,
                    u * u * u * sy + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t * y))
            }
        }
    }

    private func appendQuadratic(
        _ content: inout String, _ sx: Double, _ sy: Double, _ cx: Double, _ cy: Double, _ ex: Double, _ ey: Double
    ) {
        appendCurve(&content, sx, sy, sx + 2.0 / 3.0 * (cx - sx), sy + 2.0 / 3.0 * (cy - sy),
                    ex + 2.0 / 3.0 * (cx - ex), ey + 2.0 / 3.0 * (cy - ey), ex, ey)
    }

    private func appendArc(
        _ content: inout String, _ startX: Double, _ startY: Double, _ radiusXIn: Double, _ radiusYIn: Double,
        _ rotation: Double, _ largeArc: Bool, _ sweep: Bool, _ endX: Double, _ endY: Double
    ) {
        var radiusX = radiusXIn, radiusY = radiusYIn
        if radiusX == 0 || radiusY == 0 {
            content += "\(Self.number(endX)) \(Self.number(endY)) l\n" // a degenerate arc is a straight line
            return
        }
        let radians = rotation * .pi / 180
        let cosRotation = cos(radians), sinRotation = sin(radians)

        // Endpoint to center parameterization (SVG 1.1, appendix F.6.5).
        let dx = (startX - endX) / 2, dy = (startY - endY) / 2
        let x1 = cosRotation * dx + sinRotation * dy
        let y1 = -sinRotation * dx + cosRotation * dy
        let lambda = (x1 * x1) / (radiusX * radiusX) + (y1 * y1) / (radiusY * radiusY)
        if lambda > 1 {
            let scale = lambda.squareRoot()
            radiusX *= scale
            radiusY *= scale
        }
        let sign = largeArc == sweep ? -1.0 : 1.0
        let numerator = radiusX * radiusX * radiusY * radiusY - radiusX * radiusX * y1 * y1 - radiusY * radiusY * x1 * x1
        let denominator = radiusX * radiusX * y1 * y1 + radiusY * radiusY * x1 * x1
        let coefficient = denominator == 0 ? 0 : sign * max(0, numerator / denominator).squareRoot()
        let centerXPrime = coefficient * (radiusX * y1 / radiusY)
        let centerYPrime = -coefficient * (radiusY * x1 / radiusX)
        let centerX = cosRotation * centerXPrime - sinRotation * centerYPrime + (startX + endX) / 2
        let centerY = sinRotation * centerXPrime + cosRotation * centerYPrime + (startY + endY) / 2

        let startAngle = atan2((y1 - centerYPrime) / radiusY, (x1 - centerXPrime) / radiusX)
        let endAngle = atan2((-y1 - centerYPrime) / radiusY, (-x1 - centerXPrime) / radiusX)
        var delta = endAngle - startAngle
        if !sweep, delta > 0 { delta -= 2 * .pi } else if sweep, delta < 0 { delta += 2 * .pi }

        let segments = max(1, Int((abs(delta) / (.pi / 2)).rounded(.up)))
        let deltaAngle = delta / Double(segments)
        let alpha = 4.0 / 3.0 * tan(deltaAngle / 4)
        var angle = startAngle
        var pointX = startX, pointY = startY
        for _ in 0..<segments {
            let nextAngle = angle + deltaAngle
            let cosA = cos(angle), sinA = sin(angle), cosB = cos(nextAngle), sinB = sin(nextAngle)
            let nextX = centerX + cosRotation * radiusX * cosB - sinRotation * radiusY * sinB
            let nextY = centerY + sinRotation * radiusX * cosB + cosRotation * radiusY * sinB
            let derivativeX1 = -cosRotation * radiusX * sinA - sinRotation * radiusY * cosA
            let derivativeY1 = -sinRotation * radiusX * sinA + cosRotation * radiusY * cosA
            let derivativeX2 = -cosRotation * radiusX * sinB - sinRotation * radiusY * cosB
            let derivativeY2 = -sinRotation * radiusX * sinB + cosRotation * radiusY * cosB
            appendCurve(&content, pointX, pointY, pointX + alpha * derivativeX1, pointY + alpha * derivativeY1,
                        nextX - alpha * derivativeX2, nextY - alpha * derivativeY2, nextX, nextY)
            pointX = nextX; pointY = nextY; angle = nextAngle
        }
    }

    // MARK: - Transformations

    private struct Matrix: Equatable {
        var a, b, c, d, e, f: Double
        init(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double) {
            self.a = a; self.b = b; self.c = c; self.d = d; self.e = e; self.f = f
        }
        static let identity = Matrix(1, 0, 0, 1, 0, 0)
        static func multiply(_ l: Matrix, _ r: Matrix) -> Matrix {
            Matrix(l.a * r.a + l.c * r.b, l.b * r.a + l.d * r.b, l.a * r.c + l.c * r.d, l.b * r.c + l.d * r.d,
                   l.a * r.e + l.c * r.f + l.e, l.b * r.e + l.d * r.f + l.f)
        }
        var isFinite: Bool { [a, b, c, d, e, f].allSatisfy(\.isFinite) }
    }

    private func appendMatrix(_ content: inout String, _ matrix: Matrix) {
        guard matrix != .identity else { return }
        let n = Self.number
        content += "\(n(matrix.a)) \(n(matrix.b)) \(n(matrix.c)) \(n(matrix.d)) \(n(matrix.e)) \(n(matrix.f)) cm\n"
    }

    private func readTransform(_ value: String?) -> Matrix {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .identity }
        var result = Matrix.identity
        let text = Array(value)
        var position = 0
        while position < text.count {
            while position < text.count, text[position].isWhitespace || text[position] == "," { position += 1 }
            let nameStart = position
            while position < text.count, text[position].isLetter { position += 1 }
            if nameStart == position { break }
            let name = String(text[nameStart..<position])
            while position < text.count, text[position].isWhitespace { position += 1 }
            guard position < text.count, text[position] == "(" else { break }
            guard let end = text[position...].firstIndex(of: ")") else { break }
            let arguments = Self.parseNumbers(String(text[(position + 1)..<end])) ?? []
            position = end + 1

            var matrix = Matrix.identity
            switch name {
            case "translate" where arguments.count >= 1: matrix = Matrix(1, 0, 0, 1, arguments[0], arguments.count > 1 ? arguments[1] : 0)
            case "scale" where arguments.count >= 1: matrix = Matrix(arguments[0], 0, 0, arguments.count > 1 ? arguments[1] : arguments[0], 0, 0)
            case "rotate" where arguments.count >= 1: matrix = Self.rotate(arguments)
            case "matrix" where arguments.count >= 6:
                matrix = Matrix(arguments[0], arguments[1], arguments[2], arguments[3], arguments[4], arguments[5])
            case "skewX" where arguments.count >= 1: matrix = Matrix(1, 0, tan(arguments[0] * .pi / 180), 1, 0, 0)
            case "skewY" where arguments.count >= 1: matrix = Matrix(1, tan(arguments[0] * .pi / 180), 0, 1, 0, 0)
            default: break
            }
            if matrix == .identity, name != "matrix" {
                reports.append("SVG: the transformation '\(name)' is not supported.")
            }
            let combined = Matrix.multiply(result, matrix)
            guard combined.isFinite else {
                reports.append("SVG: a transformation exceeds the supported numeric range.")
                return .identity
            }
            result = combined
        }
        return result
    }

    private static func rotate(_ arguments: [Double]) -> Matrix {
        let radians = arguments[0] * .pi / 180
        let cosine = cos(radians), sine = sin(radians)
        if arguments.count < 3 { return Matrix(cosine, sine, -sine, cosine, 0, 0) }
        let cx = arguments[1], cy = arguments[2]
        return Matrix.multiply(Matrix.multiply(Matrix(1, 0, 0, 1, cx, cy), Matrix(cosine, sine, -sine, cosine, 0, 0)),
                               Matrix(1, 0, 0, 1, -cx, -cy))
    }

    // MARK: - Colors

    private static let namedColors: [String: Color] = [
        "black": .black, "white": .white, "red": Color(r: 255, g: 0, b: 0), "green": Color(r: 0, g: 128, b: 0),
        "lime": Color(r: 0, g: 255, b: 0), "blue": Color(r: 0, g: 0, b: 255), "yellow": Color(r: 255, g: 255, b: 0),
        "cyan": Color(r: 0, g: 255, b: 255), "aqua": Color(r: 0, g: 255, b: 255),
        "magenta": Color(r: 255, g: 0, b: 255), "fuchsia": Color(r: 255, g: 0, b: 255),
        "gray": Color(r: 128, g: 128, b: 128), "grey": Color(r: 128, g: 128, b: 128),
        "silver": Color(r: 192, g: 192, b: 192), "maroon": Color(r: 128, g: 0, b: 0),
        "olive": Color(r: 128, g: 128, b: 0), "navy": Color(r: 0, g: 0, b: 128), "teal": Color(r: 0, g: 128, b: 128),
        "purple": Color(r: 128, g: 0, b: 128), "orange": Color(r: 255, g: 165, b: 0),
        "pink": Color(r: 255, g: 192, b: 203), "brown": Color(r: 165, g: 42, b: 42),
    ]

    private func parseColor(_ value: String) -> (color: Color?, alpha: Double) {
        let lower = value.lowercased()
        if lower == "none" || lower == "transparent" { return (nil, 1) }
        if lower == "currentcolor" { return (.black, 1) }
        if value.hasPrefix("#") {
            let hex = String(value.dropFirst())
            let isHex = hex.allSatisfy { $0.isASCII && $0.isHexDigit }
            if hex.count == 3, isHex {
                let digits = hex.map { UInt8(String($0), radix: 16)! * 17 }
                return (Color(r: digits[0], g: digits[1], b: digits[2]), 1)
            }
            if hex.count == 6, isHex, let color = try? Color(hex: hex) { return (color, 1) }
            if hex.count == 8, isHex, let color = try? Color(hex: String(hex.prefix(6))) {
                return (color, Double(Int(hex.suffix(2), radix: 16)!) / 255)
            }
            reports.append("SVG: the color '\(value)' is not supported.")
            return (nil, 1)
        }
        if let open = value.firstIndex(of: "("), open != value.startIndex, value.hasSuffix(")") {
            let function = value[..<open].trimmingCharacters(in: .whitespaces).lowercased()
            if function == "rgb" || function == "rgba" {
                let parts = value[value.index(after: open)..<value.index(before: value.endIndex)]
                    .split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 3 || parts.count == 4, let red = Self.channel(parts[0]), let green = Self.channel(parts[1]),
                   let blue = Self.channel(parts[2]), parts.count == 3 || Self.parseOpacity(parts[3]) != nil {
                    return (Color(r: red, g: green, b: blue), parts.count == 4 ? Self.parseOpacity(parts[3])! : 1)
                }
            }
        }
        if let named = Self.namedColors[lower] { return (named, 1) }
        reports.append("SVG: the color '\(value)' is not supported.")
        return (nil, 1)
    }

    private static func channel(_ part: String) -> UInt8? {
        let percent = part.hasSuffix("%")
        guard let value = Double(percent ? String(part.dropLast()) : part), value.isFinite else { return nil }
        return UInt8(min(255, max(0, (percent ? value * 2.55 : value).rounded(.toNearestOrAwayFromZero))))
    }

    private func parseDashArray(_ value: String) -> [Double]? {
        if value.isEmpty || value.lowercased() == "none" { return nil }
        guard let lengths = Self.parseNumbers(value), !lengths.isEmpty, !lengths.contains(where: { $0 < 0 || !$0.isFinite }) else {
            reports.append("SVG: the stroke dash pattern '\(value)' is not supported.")
            return nil
        }
        if lengths.allSatisfy({ $0 == 0 }) { return nil }
        return lengths.count % 2 == 0 ? lengths : lengths + lengths
    }

    private static func parseOpacity(_ value: String) -> Double? {
        if value.hasSuffix("%"), let percent = Double(value.dropLast()), percent.isFinite { return min(1, max(0, percent / 100)) }
        if let number = Double(value), number.isFinite { return min(1, max(0, number)) }
        return nil
    }

    // MARK: - Numbers and lengths

    /// Parses a length to points; with `pixels` the result is in CSS pixels (user units).
    private func parseLength(_ value: String, _ name: String, pixels: Bool = false) -> Double {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("%") {
            reports.append("SVG: the relative length '\(name)' is not supported.")
            return 0
        }
        guard let (number, rest) = Self.readNumberPrefix(text) else {
            reports.append("SVG: the length '\(value)' is not valid.")
            return 0
        }
        var factor = 72.0 / Self.pixelsPerInch
        switch rest.trimmingCharacters(in: .whitespaces).lowercased() {
        case "", "px": break
        case "pt": factor = 1
        case "mm": factor = 72 / 25.4
        case "cm": factor = 72 / 2.54
        case "in": factor = 72
        case "pc": factor = 12
        case let suffix: reports.append("SVG: the unit '\(suffix)' is not supported.")
        }
        let points = number * factor
        return pixels ? points * Self.pixelsPerInch / 72 : points
    }

    fileprivate static func readNumber(_ chars: [Character], at start: Int) -> (Double, Int)? {
        var position = start
        if position < chars.count, chars[position] == "-" || chars[position] == "+" { position += 1 }
        let digitsStart = position
        var seenDot = false
        while position < chars.count, (chars[position].isASCII && chars[position].isNumber) || (chars[position] == "." && !seenDot) {
            if chars[position] == "." { seenDot = true }
            position += 1
        }
        if position == digitsStart || (position == digitsStart + 1 && seenDot) { return nil }
        // An exponent belongs to the number.
        if position < chars.count, chars[position] == "e" || chars[position] == "E" {
            let exponent = position
            position += 1
            if position < chars.count, chars[position] == "+" || chars[position] == "-" { position += 1 }
            let digits = position
            while position < chars.count, chars[position].isASCII, chars[position].isNumber { position += 1 }
            if position == digits { position = exponent }
        }
        guard let value = Double(String(chars[start..<position])), value.isFinite else { return nil }
        return (value, position)
    }

    private static func readNumberPrefix(_ text: String) -> (Double, String)? {
        let chars = Array(text)
        guard let (value, end) = readNumber(chars, at: 0) else { return nil }
        return (value, String(chars[end...]))
    }

    private static func parseNumber(_ value: String?) -> Double? {
        value.flatMap { readNumberPrefix($0.trimmingCharacters(in: .whitespacesAndNewlines))?.0 }
    }

    private static func parseNumbers(_ value: String?) -> [Double]? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let chars = Array(value)
        var numbers: [Double] = []
        var position = 0
        while position < chars.count {
            while position < chars.count, chars[position].isWhitespace || chars[position] == "," { position += 1 }
            if position >= chars.count { break }
            guard let (number, end) = readNumber(chars, at: position) else { return nil }
            numbers.append(number)
            position = end
        }
        return numbers
    }

    /// A number as PDF text (at most four decimals); overflowing values never write `inf` or `nan`.
    static func number(_ value: Double) -> String {
        var value = value
        if !value.isFinite || abs(value) < 0.00005 { value = 0 }
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
}
