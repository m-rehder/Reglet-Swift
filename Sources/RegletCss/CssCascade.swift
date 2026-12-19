import RegletCore
import RegletHtml

/// The cascade of step 10a (as .NET `CssCascade`): the default style sheet of a browser, the presentational attributes of
/// HTML and the author's declarations (the rules of `<style>` already merged into each element's `style` by
/// `HtmlStylesheet`), in that order, over the properties inherited from the parent.
enum CssCascade {
    private static let hiddenElement = "display:none"
    private static let block = "display:block"

    // The default style sheet, after the one of the HTML standard and as Chrome prints it.
    private static let defaults: [String: String] = {
        var d: [String: String] = [
            "html": block,
            "body": "display:block;margin:8px",
            "address": block + ";font-style:italic",
            "center": block + ";text-align:center",
            "p": block + ";margin:1em 0",
            "blockquote": block + ";margin:1em 40px",
            "figure": block + ";margin:1em 40px",
            "dl": block + ";margin:1em 0", "dt": block, "dd": block + ";margin-left:40px",
            "fieldset": block + ";margin:0 2px;padding:0.35em 0.75em 0.625em;border:2px groove #c0c0c0",
            "pre": block + ";font-family:monospace;white-space:pre;margin:1em 0",
            "listing": block + ";font-family:monospace;white-space:pre;margin:1em 0",
            "xmp": block + ";font-family:monospace;white-space:pre;margin:1em 0",
            "plaintext": block + ";font-family:monospace;white-space:pre",
            "hr": block + ";margin:0.5em auto;border:1px inset #808080",
            "h1": block + ";font-size:2em;font-weight:bold;margin:0.67em 0",
            "h2": block + ";font-size:1.5em;font-weight:bold;margin:0.83em 0",
            "h3": block + ";font-size:1.17em;font-weight:bold;margin:1em 0",
            "h4": block + ";font-weight:bold;margin:1.33em 0",
            "h5": block + ";font-size:0.83em;font-weight:bold;margin:1.67em 0",
            "h6": block + ";font-size:0.67em;font-weight:bold;margin:2.33em 0",
            "ul": block + ";margin:1em 0;padding-left:40px;list-style-type:disc",
            "menu": block + ";margin:1em 0;padding-left:40px;list-style-type:disc",
            "dir": block + ";margin:1em 0;padding-left:40px;list-style-type:disc",
            "ol": block + ";margin:1em 0;padding-left:40px;list-style-type:decimal",
            "li": "display:list-item",
            "table": "display:table;border-collapse:separate;border-spacing:2px;text-indent:0", "caption": "display:table-caption;text-align:center",
            "thead": "display:table-header-group;vertical-align:middle", "tbody": "display:table-row-group;vertical-align:middle",
            "tfoot": "display:table-footer-group;vertical-align:middle", "tr": "display:table-row;vertical-align:middle",
            "td": "display:table-cell;padding:1px;vertical-align:inherit",
            "th": "display:table-cell;padding:1px;vertical-align:inherit;font-weight:bold;text-align:center",
            "col": "display:table-column", "colgroup": "display:table-column-group",
            "b": "font-weight:bold", "strong": "font-weight:bold",
            "i": "font-style:italic", "em": "font-style:italic", "cite": "font-style:italic", "var": "font-style:italic", "dfn": "font-style:italic",
            "u": "text-decoration:underline", "ins": "text-decoration:underline",
            "s": "text-decoration:line-through", "strike": "text-decoration:line-through", "del": "text-decoration:line-through",
            "code": "font-family:monospace", "kbd": "font-family:monospace", "samp": "font-family:monospace", "tt": "font-family:monospace",
            "small": "font-size:smaller", "big": "font-size:larger",
            "sub": "vertical-align:sub;font-size:smaller", "sup": "vertical-align:super;font-size:smaller",
            "mark": "background-color:yellow;color:black",
            "a": "",
            "nobr": "white-space:nowrap",
        ]
        for name in ["head", "title", "style", "script", "meta", "link", "template", "noscript", "base", "area", "map", "param", "datalist", "dialog"] {
            d[name] = hiddenElement
        }
        for name in ["article", "aside", "details", "div", "footer", "header", "hgroup", "main", "nav", "section", "summary", "form", "figcaption", "legend"] {
            d[name] = block
        }
        return d
    }()

    private static let initial = CssStyle()

    /// The style of an element, from its parent's.
    static func compute(_ element: HtmlNode, _ parent: CssStyle, _ rootFontSize: Double, _ warn: (String) -> Void) -> CssStyle {
        let name = element.name!
        var declarations: [(String, String)] = []
        if let defaults = defaults[name] { declarations += HtmlStylesheet.allDeclarations(defaults) }
        contextual(element, &declarations)
        presentational(element, &declarations)
        author(HtmlStylesheet.allDeclarations(element.attribute("style")), &declarations)
        if element.attributes["hidden"] != nil { declarations.append(("display", "none")) }

        let style = parent.inherit()

        // The font size first: the em of every other value of the element is its own font size.
        for (property, value) in declarations where property == "font-size" || property == "font" {
            apply(style, parent, property, value, rootFontSize, warn, sizeOnly: true)
        }
        // Only the last declaration of a property reports what it leaves out, not those it replaces.
        var last: [String: Int] = [:]
        for (i, declaration) in declarations.enumerated() { last[declaration.0] = i }
        for (i, (property, value)) in declarations.enumerated() where property != "font-size" {
            apply(style, parent, property, value, rootFontSize, last[property] == i ? warn : { _ in }, sizeOnly: false)
        }

        for side in 0..<4 where style.border[side].color == nil && !style.border[side].transparent {
            style.border[side].color = style.color
        }

        // An inline box sits on the baseline its parent's box was moved to (a link inside <sup>).
        if style.display == .inline { style.baselineShift += parent.baselineShift }
        return style
    }

    /// Adds the author's declarations, also several of one property: an invalid value leaves the one before it. A keyword
    /// like `initial` is always valid, so the author's values before it go.
    private static func author(_ author: [(String, String)], _ declarations: inout [(String, String)]) {
        var start: [String: Int] = [:]
        for (i, (property, value)) in author.enumerated()
        where ["inherit", "initial", "unset", "revert", "revert-layer"].contains(value.lowercased()) {
            start[property] = i
        }
        declarations += author.enumerated().filter { $0.offset >= start[$0.element.0, default: 0] }.map(\.element)
    }

    /// The style of the root above `html`: the initial values, a 16 px serif font.
    static func root() -> CssStyle {
        let style = CssStyle()
        style.display = .block
        return style
    }

    private static let lists: Set<String> = ["ul", "ol", "menu", "dir"]

    /// The rules of the default style sheet that depend on the attributes or the ancestors: links, table cells, nested lists.
    private static func contextual(_ element: HtmlNode, _ declarations: inout [(String, String)]) {
        if element.name == "td" || element.name == "th" {
            cellAttributes(element, &declarations)
            return
        }
        if element.name == "a" && element.attribute("href") != nil {
            declarations.append(("color", "#0000ee"))
            declarations.append(("text-decoration", "underline"))
        }
        guard let name = element.name, lists.contains(name) else { return }
        var bulletDepth = 0
        var ancestor = element.parent
        while let current = ancestor {
            if let ancestorName = current.name, lists.contains(ancestorName) { bulletDepth += 1 }
            ancestor = current.parent
        }
        if bulletDepth > 0 {
            declarations.append(("margin-top", "0"))
            declarations.append(("margin-bottom", "0"))
        }

        // As Chrome's default style sheet: a bullet list inside any list takes circles, inside two lists squares.
        if name != "ol" && bulletDepth > 0 {
            declarations.append(("list-style-type", bulletDepth == 1 ? "circle" : "square"))
        }
    }

    /// The attributes of the table a cell belongs to that style the cell: `border` and `cellpadding`.
    private static func cellAttributes(_ cell: HtmlNode, _ declarations: inout [(String, String)]) {
        var table = cell.parent
        while let current = table, current.name != "table" { table = current.parent }
        guard let table else { return }
        if let border = table.attribute("border"), CssValues.trim(border).isEmpty || tableBorder(border) > 0 {
            declarations.append(("border", "1px inset gray"))
        }
        if let padding = pixels(table.attribute("cellpadding")) { declarations.append(("padding", padding)) }
    }

    /// The width of a table's `border` attribute in pixels (an empty value is 1).
    private static func tableBorder(_ value: String) -> Int {
        let text = CssValues.trim(value)
        if text.isEmpty { return 1 }
        guard text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return 0 }
        // As .NET's int parsing: a number beyond Int32 is no width.
        guard let width = Int(text), width <= Int(Int32.max) else { return 0 }
        return min(width, 1000)
    }

    /// A length attribute of HTML: pixels (`px` and `p` endings left out) or a percentage.
    private static func pixels(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = CssValues.trim(value)
        var digits = text
        while digits.hasSuffix("x") { digits.removeLast() }
        while digits.hasSuffix("p") { digits.removeLast() }
        if let number = Double(digits), number.isFinite { return CssFormat.number(number) + "px" }
        return text.hasSuffix("%") ? text : nil
    }

    /// The presentational attributes of HTML 4, below the author's declarations.
    private static func presentational(_ element: HtmlNode, _ declarations: inout [(String, String)]) {
        func add(_ property: String, _ value: String?) {
            if let value, !CssValues.trim(value).isEmpty { declarations.append((property, CssValues.trim(value))) }
        }

        let name = element.name ?? ""
        if ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6"].contains(name), let align = element.attribute("align") {
            add("text-align", align)
        }
        add("background-color", element.attribute("bgcolor"))
        if name == "table" {
            if let border = element.attribute("border"), tableBorder(border) > 0 { add("border", "\(tableBorder(border))px outset gray") }
            add("border-spacing", pixels(element.attribute("cellspacing")))
            if element.attribute("align").map({ CssValues.trim($0).lowercased() }) == "center" {
                add("margin-left", "auto")
                add("margin-right", "auto")
            }
        }
        if ["tr", "td", "th", "thead", "tbody", "tfoot", "col", "colgroup"].contains(name) {
            if name != "col" && name != "colgroup" { add("text-align", element.attribute("align")) }
            add("vertical-align", element.attribute("valign"))
        }
        if (name == "td" || name == "th") && element.attributes["nowrap"] != nil { add("white-space", "nowrap") }
        if ["img", "hr", "table", "td", "th", "col", "colgroup", "tr"].contains(name) {
            if name != "tr" { add("width", pixels(element.attribute("width"))) }
            if name != "col" && name != "colgroup" { add("height", pixels(element.attribute("height"))) }
        }
        if name == "font" {
            add("color", element.attribute("color"))
            add("font-family", element.attribute("face"))
            if let raw = element.attribute("size"), let size = Int(CssValues.trim(raw).hasPrefix("+") ? String(CssValues.trim(raw).dropFirst()) : CssValues.trim(raw)) {
                let first = CssValues.trim(raw).first
                let level = first == "+" || first == "-" ? 3 + size : size
                let keywords = ["x-small", "small", "medium", "large", "x-large", "xx-large", "xxx-large"]
                add("font-size", keywords[min(max(level, 1), 7) - 1])
            }
        }
        if ["ol", "ul", "li"].contains(name), let type = element.attribute("type") {
            switch type {
            case "1": add("list-style-type", "decimal")
            case "a": add("list-style-type", "lower-alpha")
            case "A": add("list-style-type", "upper-alpha")
            case "i": add("list-style-type", "lower-roman")
            case "I": add("list-style-type", "upper-roman")
            default: add("list-style-type", type.lowercased())
            }
        }
        // align left or right makes a picture or table float; br clear moves below the floats.
        if name == "img" || name == "table", let align = element.attribute("align").map({ CssValues.trim($0).lowercased() }),
           align == "left" || align == "right" {
            add("float", align)
        }
        if name == "img" {
            if let hspace = pixels(element.attribute("hspace")) {
                add("margin-left", hspace)
                add("margin-right", hspace)
            }
            if let vspace = pixels(element.attribute("vspace")) {
                add("margin-top", vspace)
                add("margin-bottom", vspace)
            }
        }
        if name == "br", let clear = element.attribute("clear").map({ CssValues.trim($0).lowercased() }) {
            add("clear", clear == "all" ? "both" : clear)
        }
        if name == "body", let text = element.attribute("text") { add("color", text) }
    }

    /// Applies one declaration; an invalid value is left out, as in a browser.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func apply(
        _ style: CssStyle, _ parent: CssStyle, _ property: String, _ value: String, _ rootFontSize: Double,
        _ warn: (String) -> Void, sizeOnly: Bool
    ) {
        let text = CssValues.trim(value)
        if text.isEmpty { return }
        let keyword = text.lowercased()
        if keyword == "inherit" || keyword == "initial" || keyword == "unset" {
            let source = keyword == "inherit" || (keyword == "unset" && isInherited(property)) ? parent : initial
            copy(style, source, property)
            return
        }

        func length(_ word: String) -> CssLength? { CssValues.length(word, style.fontSize, rootFontSize) }

        if sizeOnly {
            if property == "font-size" {
                fontSize(style, parent, keyword, rootFontSize)
            } else if property == "font" {
                font(style, parent, text, rootFontSize, sizeOnly: true)
            }
            return
        }

        switch property {
        case "display":
            display(style, keyword, warn)
        case "color":
            if let color = CssValues.color(text) {
                if let solid = color { style.color = solid }
            } else if keyword == "currentcolor" {
                style.color = parent.color
            }
        case "font-family":
            style.fontFamily = text
        case "font-weight":
            fontWeight(style, parent, keyword)
        case "font-style":
            if keyword == "italic" || keyword == "oblique" || keyword == "normal" { style.italic = keyword != "normal" }
        case "font":
            font(style, parent, text, rootFontSize, sizeOnly: false)
        case "line-height":
            lineHeight(style, keyword, rootFontSize)
        case "text-align":
            switch keyword {
            case "right", "end", "-webkit-right": style.textAlign = .right
            case "center", "-webkit-center": style.textAlign = .center
            case "justify": style.textAlign = .justify
            case "left", "start", "-webkit-left": style.textAlign = .left
            default: break
            }
        case "text-indent":
            if let indent = length(keyword), !indent.isAuto, !indent.isNone { style.textIndent = indent }
        case "text-transform":
            if ["none", "uppercase", "lowercase", "capitalize"].contains(keyword) { style.textTransform = keyword }
        case "text-decoration", "text-decoration-line":
            decoration(style, parent, keyword)
        case "white-space":
            switch keyword {
            case "pre": style.whiteSpace = .pre
            case "nowrap": style.whiteSpace = .noWrap
            case "pre-wrap", "break-spaces": style.whiteSpace = .preWrap
            case "pre-line": style.whiteSpace = .preLine
            case "normal": style.whiteSpace = .normal
            default: break
            }
        case "letter-spacing":
            if keyword == "normal" { style.letterSpacing = 0 } else if let spacing = length(keyword), spacing.kind == .points { style.letterSpacing = spacing.value }
        case "word-spacing":
            if keyword == "normal" { style.wordSpacing = 0 } else if let spacing = length(keyword), spacing.kind == .points { style.wordSpacing = spacing.value }
        case "visibility":
            if keyword == "hidden" || keyword == "collapse" || keyword == "visible" { style.hidden = keyword != "visible" }
        case "list-style-type":
            listStyleType(style, keyword)
        case "list-style-position":
            style.listStyleInside = keyword == "inside" || (keyword != "outside" && style.listStyleInside)
        case "list-style":
            for word in CssValues.words(keyword) {
                if word == "inside" || word == "outside" { style.listStyleInside = word == "inside" } else { listStyleType(style, word) }
            }
        case "orphans", "widows":
            if keyword.allSatisfy({ $0.isASCII && $0.isNumber }), let lines = Int(keyword), lines >= 1 {
                if property == "orphans" { style.orphans = min(lines, 100) } else { style.widows = min(lines, 100) }
            }
        case "margin":
            sides(&style.margin, keyword, length, allowAuto: true)
        case "padding":
            sides(&style.padding, keyword, length, allowAuto: false)
        case "margin-top", "margin-right", "margin-bottom", "margin-left":
            if let margin = length(keyword), !margin.isNone { style.margin[side(property)] = margin }
        case "padding-top", "padding-right", "padding-bottom", "padding-left":
            if let padding = length(keyword), !padding.isNone, !padding.isAuto, padding.value >= 0 { style.padding[side(property)] = padding }
        case "border":
            for s in 0..<4 { style.border[s] = border(keyword, style.border[s], style.fontSize, rootFontSize) }
        case "border-top", "border-right", "border-bottom", "border-left":
            style.border[side(property)] = border(keyword, style.border[side(property)], style.fontSize, rootFontSize)
        case "border-width", "border-style", "border-color":
            borderPart(style, String(property.dropFirst(7)), CssValues.words(text), rootFontSize, [0, 1, 2, 3])
        case "border-top-width", "border-right-width", "border-bottom-width", "border-left-width",
             "border-top-style", "border-right-style", "border-bottom-style", "border-left-style",
             "border-top-color", "border-right-color", "border-bottom-color", "border-left-color":
            let part = property.split(separator: "-").last.map(String.init) ?? ""
            borderPart(style, part, [text], rootFontSize, [side(property)])
        case "border-radius":
            if let word = CssValues.words(keyword).first, let radius = length(String(word.split(separator: "/", omittingEmptySubsequences: false)[0])), radius.kind == .points {
                style.borderRadius = max(0, radius.value)
            }
        case "background-color":
            if let color = CssValues.color(text) { style.background = color }
        case "background":
            background(style, text, warn)
        case "background-image":
            if keyword != "none" { warn("HTML to PDF: background images are not drawn.") }
        case "width":
            style.width = size(length(keyword), style.width, allowAuto: true)
        case "height":
            style.height = size(length(keyword), style.height, allowAuto: true)
        case "min-width":
            style.minWidth = size(length(keyword), style.minWidth, allowAuto: true)
        case "min-height":
            style.minHeight = size(length(keyword), style.minHeight, allowAuto: true)
        case "max-width":
            style.maxWidth = keyword == "none" ? .none : size(length(keyword), style.maxWidth, allowAuto: false)
        case "max-height":
            style.maxHeight = keyword == "none" ? .none : size(length(keyword), style.maxHeight, allowAuto: false)
        case "box-sizing":
            style.borderBox = keyword == "border-box" || (keyword != "content-box" && style.borderBox)
        case "vertical-align":
            if ["baseline", "sub", "super", "top", "text-top", "middle", "bottom", "text-bottom"].contains(keyword)
                || length(keyword).map({ !$0.isAuto && !$0.isNone }) == true {
                verticalAlign(style, parent, keyword, rootFontSize)
                style.verticalAlign = keyword
            }
        case "border-collapse":
            style.borderCollapse = keyword == "collapse" || (keyword != "separate" && style.borderCollapse)
        case "border-spacing":
            let spacings = CssValues.words(keyword).map(length)
            if (spacings.count == 1 || spacings.count == 2),
               spacings.allSatisfy({ $0 != nil && $0!.kind == .points && $0!.value >= 0 }) {
                style.borderSpacingX = spacings[0]!.value
                style.borderSpacingY = spacings[spacings.count - 1]!.value
            }
        case "empty-cells":
            style.emptyCellsHidden = keyword == "hide" || (keyword != "show" && style.emptyCellsHidden)
        case "caption-side":
            style.captionBottom = keyword == "bottom" || (keyword != "top" && style.captionBottom)
        case "table-layout":
            style.fixedTableLayout = keyword == "fixed" || (keyword != "auto" && style.fixedTableLayout)
        case "page-break-before", "break-before":
            style.breakBefore = breakValue(keyword, style.breakBefore)
        case "page-break-after", "break-after":
            style.breakAfter = breakValue(keyword, style.breakAfter)
        case "page-break-inside", "break-inside":
            style.avoidBreakInside = keyword == "avoid" || keyword == "avoid-page" || (keyword != "auto" && style.avoidBreakInside)
        case "float":
            switch keyword {
            case "none", "left", "right": style.float = keyword
            case "inline-start": style.float = "left"
            case "inline-end": style.float = "right"
            default: break
            }
        case "clear":
            if ["none", "left", "right", "both"].contains(keyword) { style.clear = keyword }
        case "overflow", "overflow-x", "overflow-y":
            if ["visible", "hidden", "clip", "scroll", "auto"].contains(keyword) {
                style.overflow = keyword == "visible" && property != "overflow" ? style.overflow : keyword
            }
        case "flex-direction", "flex-wrap", "flex-flow":
            let flow = CssValues.words(keyword)
            guard flow.allSatisfy({ ["row", "row-reverse", "column", "column-reverse", "nowrap", "wrap", "wrap-reverse"].contains($0) }) else { break }
            for word in flow {
                if ["row", "row-reverse", "column", "column-reverse"].contains(word) && property != "flex-wrap" {
                    style.flexDirection = word
                } else if ["nowrap", "wrap", "wrap-reverse"].contains(word) && property != "flex-direction" {
                    style.flexWrap = word
                }
            }
        case "justify-content":
            switch keyword {
            case "normal", "stretch": style.justifyContent = "normal"
            // start, end, left and right are physical: the layout turns them for a reversed direction.
            case "flex-start", "flex-end", "start", "end", "left", "right", "center", "space-between", "space-around", "space-evenly": style.justifyContent = keyword
            default: break
            }
        case "align-items":
            style.alignItems = alignment(keyword) ?? style.alignItems
        case "align-content":
            switch keyword {
            case "normal", "stretch": style.alignContent = "stretch"
            case "baseline", "first baseline": style.alignContent = "start"
            case "last baseline": style.alignContent = "end"
            // start and end do not turn with wrap-reverse, flex-start and flex-end do: the layout tells them apart.
            case "flex-start", "flex-end", "start", "end", "center", "space-between", "space-around", "space-evenly": style.alignContent = keyword
            default: break
            }
        case "align-self":
            style.alignSelf = keyword == "auto" ? "auto" : alignment(keyword) ?? style.alignSelf
        case "justify-items":
            style.justifyItems = alignment(keyword == "left" ? "start" : keyword == "right" ? "end" : keyword) ?? style.justifyItems
        case "justify-self":
            style.justifySelf = keyword == "auto" ? "auto" : alignment(keyword == "left" ? "start" : keyword == "right" ? "end" : keyword) ?? style.justifySelf
        case "place-content", "place-items", "place-self":
            // <align> <justify>?, the first for both when it stands alone.
            let places = CssValues.words(keyword)
            if places.count == 1 || places.count == 2 {
                apply(style, parent, "align" + property.dropFirst(5), places[0], rootFontSize, warn, sizeOnly: sizeOnly)
                apply(style, parent, "justify" + property.dropFirst(5), places[places.count - 1], rootFontSize, warn, sizeOnly: sizeOnly)
            }
        case _ where property.hasPrefix("grid") && !property.hasSuffix("gap"):
            grid(style, property, keyword, length, warn)
        case "flex-grow", "flex-shrink":
            if let value = factor(keyword) {
                if property == "flex-grow" { style.flexGrow = value } else { style.flexShrink = value }
            }
        case "flex-basis":
            (style.flexBasis, style.flexBasisContent) = keyword == "content" ? (.auto, true) : (size(length(keyword), style.flexBasis, allowAuto: true), false)
        case "flex":
            flex(style, keyword, length)
        case "order":
            if let value = Int32(keyword) { style.order = Int(value) }
        case "gap", "row-gap", "column-gap", "grid-gap", "grid-row-gap", "grid-column-gap":
            let gaps = CssValues.words(keyword).map { $0 == "normal" ? CssLength.zero : size(length($0), .none, allowAuto: false) }
            if gaps.count == 1 || gaps.count == 2, gaps.allSatisfy({ !$0.isNone }) {
                if !property.hasSuffix("column-gap") { style.rowGap = gaps[0] }
                if !property.hasSuffix("row-gap") { style.columnGap = gaps[gaps.count - 1] }
            }
        case "position":
            if ["static", "relative", "absolute", "fixed", "sticky"].contains(keyword) { style.position = keyword }
        case "top", "right", "bottom", "left":
            if let inset = length(keyword), !inset.isNone { style.inset[side("-" + property)] = inset }
        case "string-set":
            style.stringSet = keyword == "none" ? nil : text
        case "page":
            if keyword == "auto" {
                style.page = nil
            } else if CssPage.isName(keyword) {
                style.page = keyword
            }
        case "z-index":
            if keyword == "auto" {
                style.zIndex = nil
            } else if let z = Int32(keyword).map(Int.init) {
                style.zIndex = min(max(z, -1_000_000), 1_000_000)
            }
        default:
            break
        }
    }

    static func isInherited(_ property: String) -> Bool {
        property.hasPrefix("font") || property.hasPrefix("list-style")
            || ["color", "line-height", "text-align", "text-indent", "text-transform", "white-space", "letter-spacing",
                "word-spacing", "visibility", "orphans", "widows", "border-collapse", "border-spacing", "empty-cells",
                "caption-side"].contains(property)
    }

    /// The property of `source` taken over, for `inherit`, `initial` and `unset`.
    private static func copy(_ style: CssStyle, _ source: CssStyle, _ property: String) {
        switch property {
        case "color": style.color = source.color
        case "font-size": style.fontSize = source.fontSize
        case "font-family": style.fontFamily = source.fontFamily
        case "font-weight": style.fontWeight = source.fontWeight
        case "font-style": style.italic = source.italic
        case "line-height": (style.lineHeightFactor, style.lineHeightPoints) = (source.lineHeightFactor, source.lineHeightPoints)
        case "text-align": style.textAlign = source.textAlign
        case "text-indent": style.textIndent = source.textIndent
        case "white-space": style.whiteSpace = source.whiteSpace
        case "background-color", "background": style.background = source.background
        case "width": style.width = source.width
        case "height": style.height = source.height
        case "margin": style.margin = source.margin
        case "padding": style.padding = source.padding
        case "border": style.border = source.border
        case "margin-top", "margin-right", "margin-bottom", "margin-left": style.margin[side(property)] = source.margin[side(property)]
        case "padding-top", "padding-right", "padding-bottom", "padding-left": style.padding[side(property)] = source.padding[side(property)]
        case "list-style-type": style.listStyleType = source.listStyleType
        case "display": (style.display, style.flowRoot, style.inlineTable, style.flexContainer, style.gridContainer)
            = (source.display, source.flowRoot, source.inlineTable, source.flexContainer, source.gridContainer)
        case "float": style.float = source.float
        case "position": style.position = source.position
        case "top", "right", "bottom", "left": style.inset[side("-" + property)] = source.inset[side("-" + property)]
        case "z-index": style.zIndex = source.zIndex
        case "clear": style.clear = source.clear
        case "page": style.page = source.page
        case "string-set": style.stringSet = source.stringSet
        case "overflow", "overflow-x", "overflow-y": style.overflow = source.overflow
        case "visibility": style.hidden = source.hidden
        case "text-transform": style.textTransform = source.textTransform
        case "vertical-align": (style.verticalAlign, style.baselineShift) = (source.verticalAlign, source.baselineShift)
        case "border-collapse": style.borderCollapse = source.borderCollapse
        case "border-spacing": (style.borderSpacingX, style.borderSpacingY) = (source.borderSpacingX, source.borderSpacingY)
        case "empty-cells": style.emptyCellsHidden = source.emptyCellsHidden
        case "caption-side": style.captionBottom = source.captionBottom
        case "table-layout": style.fixedTableLayout = source.fixedTableLayout
        case "min-width": style.minWidth = source.minWidth
        case "min-height": style.minHeight = source.minHeight
        case "flex-direction": style.flexDirection = source.flexDirection
        case "flex-wrap": style.flexWrap = source.flexWrap
        case "flex-flow": (style.flexDirection, style.flexWrap) = (source.flexDirection, source.flexWrap)
        case "justify-content": style.justifyContent = source.justifyContent
        case "align-items": style.alignItems = source.alignItems
        case "align-content": style.alignContent = source.alignContent
        case "align-self": style.alignSelf = source.alignSelf
        case "justify-items": style.justifyItems = source.justifyItems
        case "justify-self": style.justifySelf = source.justifySelf
        case "grid-template-columns": style.gridColumns = source.gridColumns
        case "grid-template-rows": style.gridRows = source.gridRows
        case "grid-template-areas": style.gridAreas = source.gridAreas
        case "grid-auto-columns": style.gridAutoColumns = source.gridAutoColumns
        case "grid-auto-rows": style.gridAutoRows = source.gridAutoRows
        case "grid-auto-flow": (style.gridFlowColumn, style.gridDense) = (source.gridFlowColumn, source.gridDense)
        case "grid-template", "grid":
            (style.gridColumns, style.gridRows, style.gridAreas) = (source.gridColumns, source.gridRows, source.gridAreas)
            if property == "grid" {
                (style.gridAutoColumns, style.gridAutoRows, style.gridFlowColumn, style.gridDense)
                    = (source.gridAutoColumns, source.gridAutoRows, source.gridFlowColumn, source.gridDense)
            }
        case "grid-area", "grid-row", "grid-column", "grid-row-start", "grid-row-end", "grid-column-start", "grid-column-end":
            for index in linesOf(property) { style.gridLines[index] = source.gridLines[index] }
        case "flex-grow": style.flexGrow = source.flexGrow
        case "flex-shrink": style.flexShrink = source.flexShrink
        case "flex-basis": (style.flexBasis, style.flexBasisContent) = (source.flexBasis, source.flexBasisContent)
        case "flex": (style.flexGrow, style.flexShrink, style.flexBasis, style.flexBasisContent) = (source.flexGrow, source.flexShrink, source.flexBasis, source.flexBasisContent)
        case "order": style.order = source.order
        case "gap": (style.rowGap, style.columnGap) = (source.rowGap, source.columnGap)
        case "row-gap": style.rowGap = source.rowGap
        case "column-gap": style.columnGap = source.columnGap
        default: break
        }
    }

    private static func side(_ property: String) -> Int {
        if property.contains("-top") { return 0 }
        if property.contains("-right") { return 1 }
        if property.contains("-bottom") { return 2 }
        return 3
    }

    private static func display(_ style: CssStyle, _ keyword: String, _ warn: (String) -> Void) {
        let before = (style.flowRoot, style.inlineTable, style.flexContainer, style.gridContainer)
        (style.flowRoot, style.inlineTable, style.flexContainer, style.gridContainer) = (false, false, false, false)
        switch keyword {
        case "none": style.display = .none
        case "block": style.display = .block
        case "flow-root":
            style.display = .block
            style.flowRoot = true
        case "inline", "contents": style.display = .inline
        case "list-item": style.display = .listItem
        case "table": style.display = .table
        case "inline-table":
            style.display = .table
            style.inlineTable = true
        case "table-row-group": style.display = .tableRowGroup
        case "table-header-group": style.display = .tableHeaderGroup
        case "table-footer-group": style.display = .tableFooterGroup
        case "table-row": style.display = .tableRow
        case "table-cell": style.display = .tableCell
        case "table-caption": style.display = .tableCaption
        case "table-column": style.display = .tableColumn
        case "table-column-group": style.display = .tableColumnGroup
        case "inline-block": style.display = .inlineBlock
        case "flex":
            style.display = .block
            style.flexContainer = true
        case "inline-flex":
            style.display = .inlineBlock
            style.flexContainer = true
        case "grid", "inline-grid":
            style.display = keyword == "grid" ? .block : .inlineBlock
            style.gridContainer = true
        default:
            (style.flowRoot, style.inlineTable, style.flexContainer, style.gridContainer) = before
            warn("HTML to PDF: display '\(keyword)' is not known; the box keeps its display.")
        }
    }

    private static func fontSize(_ style: CssStyle, _ parent: CssStyle, _ keyword: String, _ rootFontSize: Double) {
        if let size = fontSize(parent, keyword, rootFontSize) { style.fontSize = min(max(size, 0.1), 10_000) }
    }

    /// A font size in points, nil for a value that is none.
    private static func fontSize(_ parent: CssStyle, _ keyword: String, _ rootFontSize: Double) -> Double? {
        let size: Double?
        switch keyword {
        case "xx-small": size = 9 * CssValues.pixel
        case "x-small": size = 10 * CssValues.pixel
        case "small": size = 13 * CssValues.pixel
        case "medium": size = 16 * CssValues.pixel
        case "large": size = 18 * CssValues.pixel
        case "x-large": size = 24 * CssValues.pixel
        case "xx-large": size = 32 * CssValues.pixel
        case "xxx-large": size = 48 * CssValues.pixel
        case "smaller": size = parent.fontSize / 1.2
        case "larger": size = parent.fontSize * 1.2
        default:
            if let length = CssValues.length(keyword, parent.fontSize, rootFontSize), length.value >= 0 {
                switch length.kind {
                case .points: size = length.value
                case .percent: size = length.value * parent.fontSize / 100
                default: size = nil
                }
            } else {
                size = nil
            }
        }
        return size
    }

    private static func fontWeight(_ style: CssStyle, _ parent: CssStyle, _ keyword: String) {
        switch keyword {
        case "normal": style.fontWeight = 400
        case "bold": style.fontWeight = 700
        case "bolder": style.fontWeight = parent.fontWeight < 350 ? 400 : parent.fontWeight < 550 ? 700 : 900
        case "lighter": style.fontWeight = parent.fontWeight < 550 ? 100 : parent.fontWeight < 750 ? 400 : 700
        default:
            if let weight = CssValues.number(keyword), weight >= 1, weight <= 1000 { style.fontWeight = Int(weight) }
        }
    }

    /// The `font` shorthand: style, variant and weight, then size with an optional line height, then the family.
    private static func font(_ style: CssStyle, _ parent: CssStyle, _ value: String, _ rootFontSize: Double, sizeOnly: Bool) {
        let words = CssValues.words(value)
        let sizeIndex = words.firstIndex { word in
            let size = String(word.split(separator: "/", omittingEmptySubsequences: false)[0]).lowercased()

            // A plain number before the size is a weight (font: 700 14px Arial).
            if CssValues.number(size) != nil && size != "0" { return false }
            guard let first = size.first else { return false }
            return first.isASCII && first.isNumber || first == "." || size.hasSuffix("small") || size.hasSuffix("large")
                || size == "medium" || size == "smaller" || size == "larger"
        }
        guard let sizeIndex, sizeIndex != words.count - 1 else { return }
        let parts = words[sizeIndex].split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard fontSize(parent, parts[0].lowercased(), rootFontSize) != nil, words.prefix(sizeIndex).allSatisfy({ word in
            let lowered = word.lowercased()
            return CssValues.number(word) != nil || ["normal", "italic", "oblique", "small-caps", "bold", "bolder", "lighter"].contains(lowered)
                || lowered.hasSuffix("condensed") || lowered.hasSuffix("expanded")
        }) else { return }
        if sizeOnly {
            fontSize(style, parent, parts[0].lowercased(), rootFontSize)
            return
        }
        style.italic = false
        style.fontWeight = 400
        style.lineHeightFactor = .nan
        style.lineHeightPoints = nil
        for word in words.prefix(sizeIndex).map({ $0.lowercased() }) {
            if word == "italic" || word == "oblique" {
                style.italic = true
            } else if word == "bold" || word == "bolder" || word == "lighter" || CssValues.number(word) != nil {
                fontWeight(style, parent, word)
            }
        }
        if parts.count == 2 { lineHeight(style, parts[1].lowercased(), rootFontSize) }
        style.fontFamily = words.suffix(from: sizeIndex + 1).joined(separator: " ")
    }

    private static func lineHeight(_ style: CssStyle, _ keyword: String, _ rootFontSize: Double) {
        if keyword == "normal" {
            (style.lineHeightFactor, style.lineHeightPoints) = (.nan, nil)
        } else if let factor = CssValues.number(keyword), factor >= 0 {
            (style.lineHeightFactor, style.lineHeightPoints) = (min(factor, 100), nil)
        } else if let length = CssValues.length(keyword, style.fontSize, rootFontSize), length.value >= 0 {
            if length.kind == .points {
                style.lineHeightPoints = length.value
            } else if length.kind == .percent {
                style.lineHeightPoints = length.value * style.fontSize / 100
            }
        }
    }

    private static func decoration(_ style: CssStyle, _ parent: CssStyle, _ keyword: String) {
        var own: CssDecoration = []
        for word in CssValues.words(keyword) {
            switch word {
            case "underline": own.insert(.underline)
            case "overline": own.insert(.overline)
            case "line-through": own.insert(.lineThrough)
            case "none", "blink", "solid", "double", "dotted", "dashed", "wavy", "auto", "from-font": break
            default:
                if !word.contains("("), CssValues.color(word) == nil, CssValues.length(word, style.fontSize, style.fontSize) == nil { return }
            }
        }
        // Decorations propagate to the descendants; none on a child does not take away its parent's.
        style.decorations = parent.decorations.union(own)
    }

    private static let listStyles: Set<String> = [
        "disc", "circle", "square", "decimal", "decimal-leading-zero", "lower-alpha", "lower-latin", "upper-alpha",
        "upper-latin", "lower-roman", "upper-roman", "lower-greek", "none",
    ]

    private static func listStyleType(_ style: CssStyle, _ keyword: String) {
        if listStyles.contains(keyword) { style.listStyleType = keyword }
    }

    private static func sides(_ sides: inout [CssLength], _ value: String, _ length: (String) -> CssLength?, allowAuto: Bool) {
        let values = CssValues.words(value).map(length)
        guard (1...4).contains(values.count),
              values.allSatisfy({ item in
                  guard let item, !item.isNone else { return false }
                  return allowAuto || (!item.isAuto && item.value >= 0)
              }) else { return }
        let v = values.map { $0! }
        switch v.count {
        case 1: sides = [v[0], v[0], v[0], v[0]]
        case 2: sides = [v[0], v[1], v[0], v[1]]
        case 3: sides = [v[0], v[1], v[2], v[1]]
        default: sides = [v[0], v[1], v[2], v[3]]
        }
    }

    /// A border shorthand, or `before` when a word of it is not valid. A function that is not known (a colour of `var()`)
    /// only leaves a border that is drawn; without one the rest of the shorthand counts.
    private static func border(_ value: String, _ before: CssBorder, _ fontSize: Double, _ rootFontSize: Double) -> CssBorder {
        var border = CssBorder(width: 3 * CssValues.pixel, style: .none, color: nil)
        var (styled, sized, coloured) = (false, false, false)
        for word in CssValues.words(value) {
            // Each part stands at most once.
            let current = word.lowercased() == "currentcolor"
            if !styled, let style = borderStyle(word) {
                (border.style, styled) = (style, true)
            } else if !sized, let width = borderWidth(word, fontSize, rootFontSize) {
                (border.width, sized) = (width, true)
            } else if !coloured, let color = current ? .some(nil) : CssValues.color(word) {
                (border.color, border.transparent, coloured) = (color, color == nil && !current, true)
            } else if !word.contains("(") || before.style != .none {
                return before
            }
        }
        return border
    }

    private static func borderPart(_ style: CssStyle, _ part: String, _ words: [String], _ rootFontSize: Double, _ sides: [Int]) {
        guard (1...4).contains(words.count) else { return }

        // The four-value order of margin: top, right, bottom, left.
        func word(_ side: Int) -> String {
            if sides.count == 1 { return words[0] }
            switch words.count {
            case 1: return words[0]
            case 2: return words[side % 2]
            case 3: return words[side == 3 ? 1 : side]
            default: return words[side]
            }
        }

        // One wrong word makes the whole declaration invalid.
        guard words.allSatisfy({ word in
            switch part {
            case "width": return borderWidth(word, style.fontSize, rootFontSize) != nil
            case "style": return borderStyle(word) != nil
            default: return CssValues.color(word) != nil || word.lowercased() == "currentcolor"
            }
        }) else { return }

        for side in sides {
            let value = word(side).lowercased()
            switch part {
            case "width":
                if let width = borderWidth(value, style.fontSize, rootFontSize) { style.border[side].width = width }
            case "style":
                if let borderStyle = borderStyle(value) { style.border[side].style = borderStyle }
            case "color":
                let color = CssValues.color(value) ?? nil
                style.border[side].color = color
                style.border[side].transparent = color == nil && value != "currentcolor"
            default:
                break
            }
        }
    }

    private static func borderStyle(_ word: String) -> CssBorderStyle? {
        switch word.lowercased() {
        case "none": return CssBorderStyle.none
        case "hidden": return .hidden
        case "solid", "groove", "ridge", "inset", "outset": return .solid
        case "dashed": return .dashed
        case "dotted": return .dotted
        case "double": return .double
        default: return nil
        }
    }

    private static func borderWidth(_ word: String, _ fontSize: Double, _ rootFontSize: Double) -> Double? {
        switch word.lowercased() {
        case "thin": return 1 * CssValues.pixel
        case "medium": return 3 * CssValues.pixel
        case "thick": return 5 * CssValues.pixel
        default:
            guard let length = CssValues.length(word, fontSize, rootFontSize), length.kind == .points, length.value >= 0 else { return nil }
            return length.value
        }
    }

    /// The colour of a background shorthand, none when it gives none. A gradient or another function that is not drawn
    /// leaves the colour before it, which authors write for that case, as does a word that is not valid.
    private static func background(_ style: CssStyle, _ value: String, _ warn: (String) -> Void) {
        var background: Color? = nil
        var (given, skipped) = (false, false)
        for word in CssValues.words(value.replacingOccurrences(of: ",", with: ", ")).map({ $0.trimmingCharacters(in: [","]) }) {
            let lowered = word.lowercased()
            let gradient = lowered.contains("gradient(")
            if gradient || lowered.hasPrefix("url(") {
                warn("HTML to PDF: background images are not drawn.")
                skipped = skipped || gradient
            } else if !given, let color = CssValues.color(word) {
                (background, given) = (color, true)
            } else if word.contains("(") {
                skipped = true
            } else if !word.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ part in
                part.isEmpty || backgroundWords.contains(part.lowercased()) || CssValues.length(String(part), style.fontSize, style.fontSize) != nil
            }) {
                return
            }
        }
        if given || !skipped { style.background = background }
    }

    private static let backgroundWords: Set<String> = [
        "none", "left", "right", "top", "bottom", "center", "repeat", "repeat-x", "repeat-y", "no-repeat", "space", "round", "fixed", "local",
        "scroll", "border-box", "padding-box", "content-box", "text", "cover", "contain", "auto", "currentcolor",
    ]

    /// A box alignment keyword of `align-items` or `align-self` as the layout knows it; nil for an unknown one.
    private static func alignment(_ keyword: String) -> String? {
        switch keyword {
        case "stretch", "normal": return "stretch"
        case "flex-start": return "flex-start"
        case "flex-end": return "flex-end"
        // start and end are the container's own sides: they do not turn with wrap-reverse (the layout tells them apart).
        case "start", "self-start": return "start"
        case "end", "self-end": return "end"
        case "center": return "center"
        case "baseline", "first baseline", "last baseline": return "baseline"
        default: return nil
        }
    }

    /// A flex factor: a number not below 0, cut at 10^6 so a hostile factor gives a big box, not an overflow.
    private static func factor(_ word: String) -> Double? {
        // Swift reads hex ("0x10"), .NET does not: the same CSS gives the same factor in both.
        guard !word.contains(where: { $0 == "x" || $0 == "X" }), let value = Double(word), value >= 0, value.isFinite else { return nil }
        return min(value, 1_000_000)
    }

    /// The `flex` shorthand: none, auto, or up to two factors and a basis (a lone factor sets the basis to 0).
    private static func flex(_ style: CssStyle, _ keyword: String, _ length: (String) -> CssLength?) {
        var value: (grow: Double, shrink: Double, basis: CssLength, content: Bool)
        switch keyword {
        case "none": value = (0, 0, .auto, false)
        case "auto": value = (1, 1, .auto, false)
        default:
            var factors: [Double] = []
            var basis: CssLength?
            var content = false
            var afterFactor = false
            for word in CssValues.words(keyword) {
                // <grow> <shrink>? || <basis>: the factors stand together, the basis before or after them.
                if let value = factor(word), factors.isEmpty || (factors.count == 1 && afterFactor) {
                    factors.append(value)
                    afterFactor = true
                    continue
                }
                afterFactor = false
                if basis != nil || content { return }
                if word == "content" {
                    content = true
                } else if let given = length(word), !given.isNone, given.isAuto || given.value >= 0 {
                    basis = given
                } else {
                    return
                }
            }
            if factors.isEmpty && basis == nil && !content { return }
            value = (factors.first ?? 1, factors.count > 1 ? factors[1] : 1, basis ?? (!factors.isEmpty && !content ? .zero : .auto), content)
        }
        (style.flexGrow, style.flexShrink, style.flexBasis, style.flexBasisContent) = value
    }

    /// The places in `CssStyle.gridLines` a property sets.
    private static func linesOf(_ property: String) -> [Int] {
        switch property {
        case "grid-row-start": return [0]
        case "grid-column-start": return [1]
        case "grid-row-end": return [2]
        case "grid-column-end": return [3]
        case "grid-row": return [0, 2]
        case "grid-column": return [1, 3]
        default: return [0, 1, 2, 3]
        }
    }

    /// A track list, `.some(nil)` for `none`; nil when it is not valid.
    private static func tracks(_ value: String, _ length: (String) -> CssLength?) -> CssTrackList?? {
        if value == "none" { return .some(nil) }
        return CssTrackList.parse(value, length).map { .some($0) }
    }

    /// The sizes of implicit tracks: a track list without an automatic repeat; nil when it is not valid.
    private static func trackSizes(_ value: String, _ length: (String) -> CssLength?) -> [CssTrack]? {
        guard let list = CssTrackList.parse(value, length), list.repeated == nil, !list.head.tracks.isEmpty else { return nil }
        return list.head.tracks
    }

    /// The properties of grids and their items (css-grid-1 §7, §8); a declaration that is not valid is left out.
    private static func grid(_ style: CssStyle, _ property: String, _ keyword: String, _ length: (String) -> CssLength?, _ warn: (String) -> Void) {
        if CssTrackList.tokens(keyword).contains(where: { $0 == "subgrid" || $0 == "masonry" }) {
            warn("HTML to PDF: subgrid and masonry are not supported; the tracks of the grid itself are used.")
            return
        }
        switch property {
        case "grid-template-columns":
            if let columns = tracks(keyword, length) { style.gridColumns = columns }
        case "grid-template-rows":
            if let rows = tracks(keyword, length) { style.gridRows = rows }
        case "grid-template-areas":
            style.gridAreas = keyword == "none" ? nil : CssGrid.areas(keyword) ?? style.gridAreas
        case "grid-auto-columns":
            style.gridAutoColumns = trackSizes(keyword, length) ?? style.gridAutoColumns
        case "grid-auto-rows":
            style.gridAutoRows = trackSizes(keyword, length) ?? style.gridAutoRows
        case "grid-auto-flow":
            let words = CssValues.words(keyword)
            if words.allSatisfy({ ["row", "column", "dense"].contains($0) }) {
                (style.gridFlowColumn, style.gridDense) = (words.contains("column"), words.contains("dense"))
            }
        case "grid-template", "grid":
            gridTemplate(style, property, keyword, length)
        case "grid-area", "grid-row", "grid-column", "grid-row-start", "grid-row-end", "grid-column-start", "grid-column-end":
            let places = linesOf(property)
            let given = keyword.split(separator: "/", omittingEmptySubsequences: false).map { CssGridLine.parse(CssValues.trim(String($0))) }
            if given.count <= places.count && given.allSatisfy({ $0 != nil }) {
                // A line left out is the one before it on its axis when that is a name alone, else auto.
                for index in places.indices {
                    let other = style.gridLines[places[index >= 2 ? index - 2 : 0]]
                    style.gridLines[places[index]] = index < given.count ? given[index]! : other.number == nil && !other.span ? other : CssGridLine()
                }
            }
        default:
            break
        }
    }

    /// `grid-template`: rows / columns, or areas with the sizes of their rows / columns; `grid`: the same, or one side
    /// filled by `auto-flow`.
    private static func gridTemplate(_ style: CssStyle, _ property: String, _ value: String, _ length: (String) -> CssLength?) {
        var (before, after) = (value, "none")
        if value != "none", let slash = value.lastIndex(of: "/") {
            (before, after) = (CssValues.trim(String(value[..<slash])), CssValues.trim(String(value[value.index(after: slash)...])))
        }
        let (rows, columns): (CssTrackList?, CssTrackList?)
        var areas: [[String]]?
        var (autoRows, autoColumns) = ([CssTrack.auto], [CssTrack.auto])
        var (flowColumn, dense) = (false, false)
        if property == "grid" && value.contains("/") && (before.contains("auto-flow") || after.contains("auto-flow")) {
            let inRows = before.contains("auto-flow")
            var words = CssValues.words(inRows ? before : after)
            if let at = words.firstIndex(of: "dense") {
                words.remove(at: at)
                dense = true
            }
            flowColumn = !inRows
            guard let at = words.firstIndex(of: "auto-flow"), let other = tracks(inRows ? after : before, length) else { return }
            words.remove(at: at)
            guard let sizes = words.isEmpty ? [.auto] : trackSizes(words.joined(separator: " "), length) else { return }
            (rows, columns) = inRows ? (nil, other) : (other, nil)
            if inRows { autoRows = sizes } else { autoColumns = sizes }
        } else if before.contains("\"") || before.contains("'") {
            // Each row of areas is a track, of the size after it or auto; names in brackets stay where they are.
            areas = CssGrid.areas(before)
            var list: [String] = []
            var (open, names) = (false, false)
            for word in CssTrackList.tokens(CssGrid.strings(before).rest) {
                names = word == "[" || (names && word != "]")
                if word == "\"" || word == "[" {
                    if open { list.append("auto") }
                    open = word == "\""
                    if open { continue }
                } else if !names && word != "]" {
                    open = false
                }
                list.append(word)
            }
            if open { list.append("auto") }
            guard areas != nil, let given = tracks(list.joined(separator: " "), length), let across = tracks(after, length) else { return }
            (rows, columns) = (given, across)
        } else {
            guard let given = tracks(before, length), let across = tracks(after, length) else { return }
            (rows, columns) = (given, across)
        }
        (style.gridRows, style.gridColumns, style.gridAreas) = (rows, columns, areas)
        if property == "grid" {
            (style.gridAutoRows, style.gridAutoColumns, style.gridFlowColumn, style.gridDense) = (autoRows, autoColumns, flowColumn, dense)
        }
    }

    private static func size(_ length: CssLength?, _ current: CssLength, allowAuto: Bool) -> CssLength {
        guard let value = length, !value.isNone, allowAuto || !value.isAuto, value.value >= 0 else { return current }
        return value
    }

    private static func verticalAlign(_ style: CssStyle, _ parent: CssStyle, _ keyword: String, _ rootFontSize: Double) {
        switch keyword {
        case "sub": style.baselineShift = -parent.fontSize / 5
        case "super": style.baselineShift = parent.fontSize / 3
        default:
            if let length = CssValues.length(keyword, style.fontSize, rootFontSize) {
                switch length.kind {
                case .points: style.baselineShift = length.value
                case .percent: style.baselineShift = length.value * style.lineHeight(1.15) / 100
                // shortcut: top, middle, bottom, text-top and text-bottom stay on the baseline.
                default: style.baselineShift = 0
                }
            } else {
                style.baselineShift = 0
            }
        }
    }

    private static func breakValue(_ keyword: String, _ current: CssBreak) -> CssBreak {
        switch keyword {
        case "always", "page", "left", "right", "recto", "verso": return .page
        case "avoid", "avoid-page": return .avoid
        case "auto": return .auto
        default: return current
        }
    }
}

/// Numbers written as .NET writes them with the invariant culture (no trailing zeros).
enum CssFormat {
    static func number(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(value)
    }
}
