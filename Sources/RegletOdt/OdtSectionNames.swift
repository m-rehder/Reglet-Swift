/// Stable names for the styles per document section (1-based).
enum OdtSectionNames {
    static func pageLayout(_ index: Int) -> String { "pm" + number(index) }

    /// The first master page is named like the ODF standard page `Standard`.
    static func masterPage(_ index: Int) -> String { index == 1 ? "Standard" : "Standard" + number(index) }

    static func sectionStyle(_ index: Int) -> String { "Sect" + number(index) }

    /// Paragraph style that switches the master with a page break.
    static func breakStyle(_ index: Int) -> String { "SectBreak" + number(index) }

    private static func number(_ index: Int) -> String { String(index) }
}
