import RegletCore

/// The state shared while the blocks of one part are written: table numbering, list ids and
/// the numbering definitions of the document.
final class OdtBlockState {
    private var lastListIds: [String: String] = [:]
    private var listId = 0

    /// The object names of the charts of the body (ADR-0025).
    var charts: [ObjectIdentifier: String] = [:]
    /// The part names of the embedded objects of the body (ADR-0029).
    var objects: [ObjectIdentifier: String] = [:]
    /// The object names of the equations of the body (ADR-0031).
    var equations: [ObjectIdentifier: String] = [:]

    /// The control ids of the form fields of the body (ADR-0024).
    var forms: [ObjectIdentifier: String] = [:]

    /// The index of the last table that was written; tables are named "Table{index}".
    var tableIndex: Int
    /// The numbering definitions of the document (level lookup).
    let numbering: NumberingLookup

    init(tableIndexStart: Int, numbering: [NumberingDefinition]) {
        tableIndex = tableIndexStart
        self.numbering = NumberingLookup(numbering)
    }

    /// Reserves the ODT id of a list (a valid NCName).
    func nextListId() -> String {
        listId += 1
        return "List\(listId)"
    }

    /// How many lists are open around the block being written.
    var listDepth = 0

    /// The id of the last outermost list with the given definition, or nil when this is the first
    /// list of that definition.
    func lastListId(_ definitionName: String) -> String? { lastListIds[definitionName] }

    /// Remembers the id of a written list, so the next one can continue it.
    func setLastListId(_ definitionName: String, _ id: String) { lastListIds[definitionName] = id }
}
