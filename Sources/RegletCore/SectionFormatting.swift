/// When line numbering restarts.
public enum LineNumberRestart: Sendable {
    case continuous, newPage, newSection
}

/// Line numbers placed in the margin of a section.
public struct LineNumbering: Hashable, Sendable {
    public let countBy: Int
    public let start: Int
    public let distance: Length
    public let restart: LineNumberRestart

    public init(countBy: Int = 1, start: Int = 1, distance: Length? = nil,
                restart: LineNumberRestart = .newPage) throws {
        let distance = distance ?? (try! Length(points: 12))
        guard countBy >= 1, start >= 0, distance.points >= 0 else {
            throw RegletError.invalidArgument("Invalid line numbering settings.")
        }
        self.countBy = countBy
        self.start = start
        self.distance = distance
        self.restart = restart
    }
}

/// How a section starts.
public enum SectionStartType: Sendable {
    case nextPage, continuous, oddPage, evenPage
}

/// Optional borders around a section's text area.
public struct PageBorders: Hashable, Sendable {
    public let top: ParagraphBorder?
    public let right: ParagraphBorder?
    public let bottom: ParagraphBorder?
    public let left: ParagraphBorder?
    public let offset: Length?

    public init(top: ParagraphBorder? = nil, right: ParagraphBorder? = nil,
                bottom: ParagraphBorder? = nil, left: ParagraphBorder? = nil,
                offset: Length? = nil) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
        self.offset = offset
    }

    public var isEmpty: Bool { top == nil && right == nil && bottom == nil && left == nil }
}
