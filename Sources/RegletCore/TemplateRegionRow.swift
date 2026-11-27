/// One data row of a repeated template region: the values of its placeholders and the rows of the
/// regions nested in it.
public final class TemplateRegionRow: @unchecked Sendable {
    /// The placeholder values (name → value; nil leaves the placeholder unchanged).
    public let values: [String: String?]
    /// The rows of the nested regions (region name → rows).
    public let regions: [String: [TemplateRegionRow]]

    /// - Throws: `RegletError.invalidArgument` if a region name is not a valid placeholder name.
    public init(_ values: [String: String?], regions: [String: [TemplateRegionRow]] = [:]) throws {
        for name in regions.keys { _ = try DocumentTemplate.marker(name) }
        self.values = values
        self.regions = regions
    }
}
