/// What the horizontal position of a floating image or shape counts from (ADR-0038).
public enum HorizontalAnchor: Hashable, Sendable {
    /// The text column (the default).
    case column
    /// The left edge of the page.
    case page
    /// The left page margin.
    case margin
    /// The anchor character; the PDF writer places a block-level object like `column`.
    case character
}

/// What the vertical position of a floating image or shape counts from.
public enum VerticalAnchor: Hashable, Sendable {
    /// The top of the anchor paragraph (the default).
    case paragraph
    /// The top edge of the page.
    case page
    /// The top page margin.
    case margin
    /// The anchor line; the PDF writer places a block-level object like `paragraph`.
    case line
}

/// A horizontal alignment of a floating object within its `HorizontalAnchor`, instead of an offset.
public enum HorizontalFloatAlignment: Hashable, Sendable {
    case left, center, right
}

/// A vertical alignment of a floating object within its `VerticalAnchor`, instead of an offset.
public enum VerticalFloatAlignment: Hashable, Sendable {
    case top, center, bottom
}

/// The position of a floating image or shape, as the writers read it.
package struct FloatPlacement: Hashable, Sendable {
    package var horizontalRelativeTo: HorizontalAnchor = .column
    package var verticalRelativeTo: VerticalAnchor = .paragraph
    package var horizontalAlignment: HorizontalFloatAlignment?
    package var verticalAlignment: VerticalFloatAlignment?
    package var offsetX: Length?
    package var offsetY: Length?

    package init(
        horizontalRelativeTo: HorizontalAnchor = .column, verticalRelativeTo: VerticalAnchor = .paragraph,
        horizontalAlignment: HorizontalFloatAlignment? = nil, verticalAlignment: VerticalFloatAlignment? = nil,
        offsetX: Length? = nil, offsetY: Length? = nil
    ) {
        self.horizontalRelativeTo = horizontalRelativeTo
        self.verticalRelativeTo = verticalRelativeTo
        self.horizontalAlignment = horizontalAlignment
        self.verticalAlignment = verticalAlignment
        self.offsetX = offsetX
        self.offsetY = offsetY
    }

    package init(_ image: ImageBlock) {
        self.init(
            horizontalRelativeTo: image.horizontalRelativeTo, verticalRelativeTo: image.verticalRelativeTo,
            horizontalAlignment: image.horizontalAlignment, verticalAlignment: image.verticalAlignment,
            offsetX: image.offsetX, offsetY: image.offsetY)
    }

    package init(_ shape: DrawingShape) {
        self.init(
            horizontalRelativeTo: shape.horizontalRelativeTo, verticalRelativeTo: shape.verticalRelativeTo,
            horizontalAlignment: shape.horizontalAlignment, verticalAlignment: shape.verticalAlignment,
            offsetX: shape.offsetX, offsetY: shape.offsetY)
    }

    /// Whether the position depends on the page rather than on the text flow.
    package var isPageRelative: Bool { verticalRelativeTo == .page || verticalRelativeTo == .margin }
}
