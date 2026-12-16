import Foundation

/// A general field instruction and its optional cached result.
public final class Field: Inline {
    public let instruction: String
    public let result: String?

    public init(instruction: String, result: String? = nil) throws {
        guard !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The field instruction must not be empty.")
        }
        self.instruction = instruction
        self.result = result
    }
}

/// Inline placeholder for the current page number (typically in the header or
/// footer).
public final class PageNumberField: Inline {
    public override init() {}
}

/// Inline placeholder for the total page count of the document (typically in
/// the header or footer of a continuous document).
public final class PageCountField: Inline {
    public override init() {}
}

/// Inline placeholder for a date. In DOCX/ODT a date field is written (the
/// value serves as a cached result); in PDF the value is rendered directly.
public final class DateField: Inline {
    /// The value; `nil` means the current date at runtime.
    public let value: Date?
    /// How the date is shown, as a Word date picture (`M/d/yy`, `MMMM d, yyyy`, `dddd`, `h:mm am/pm`; text in single
    /// quotes). Nil: `yyyy-MM-dd`, and an application that updates the field shows its own default.
    public let format: String?

    /// Creates a date field.
    public init(value: Date? = nil, format: String? = nil) {
        self.value = value
        self.format = format
    }
}

/// Inline placeholder for a document property (DOCPROPERTY), e.g. the title or
/// author.
public final class DocPropertyField: Inline {
    /// Name of the document property (e.g. `Title`, `Author`).
    public let name: String

    /// Creates a document property field.
    /// - Throws: `RegletError.invalidArgument` if the name is empty.
    public init(name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The property name must not be empty.")
        }
        self.name = name
    }
}

/// Inline placeholder for a document variable (DOCVARIABLE).
public final class DocVariableField: Inline {
    /// Name of the document variable.
    public let name: String

    /// Creates a document variable field.
    /// - Throws: `RegletError.invalidArgument` if the name is empty.
    public init(name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The variable name must not be empty.")
        }
        self.name = name
    }
}

/// Inline placeholder for a cross-reference to a bookmark (PAGEREF). In
/// DOCX/ODT the field is written (the application resolves the page number);
/// the PDF shows the displayed page number of the bookmark.
public final class PageRefField: Inline {
    /// Name of the referenced bookmark.
    public let bookmarkName: String
    /// The page number the source document showed (the field's cached result), kept until the application updates
    /// the field. Nil: no cached result.
    public let result: String?

    /// Creates a page reference field.
    /// - Throws: `RegletError.invalidArgument` if the name is empty.
    public init(bookmarkName: String, result: String? = nil) throws {
        guard !bookmarkName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The bookmark name must not be empty.")
        }
        self.bookmarkName = bookmarkName
        self.result = result
    }
}
