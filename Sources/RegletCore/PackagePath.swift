/// Validates internal package paths (ZIP entry names). Absolute paths, drive
/// specifiers and parent traversal (`..`) are rejected so that a package
/// cannot escape the target tree.
package enum PackagePath {
    @discardableResult
    package static func validate(_ partName: String) throws -> String {
        guard !partName.isEmpty else {
            throw RegletError.validation("The package path must not be empty.")
        }
        guard let first = partName.first, first != "/", first != "\\",
              !partName.contains(":") else {
            throw RegletError.validation(
                "The package path '\(partName)' must not be absolute.")
        }
        // Backslashes are read as separators when unzipping under Windows and
        // would bypass the segment check (e.g. "a\..\..\b").
        guard !partName.contains("\\") else {
            throw RegletError.validation(
                "The package path '\(partName)' must not contain backslashes.")
        }
        for segment in partName.split(separator: "/", omittingEmptySubsequences: false) {
            if segment.isEmpty || segment == "." || segment == ".." {
                throw RegletError.validation(
                    "The package path '\(partName)' contains invalid segments.")
            }
        }
        return partName
    }
}
