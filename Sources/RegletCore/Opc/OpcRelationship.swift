/// A single OPC relationship.
package struct OpcRelationship {
    /// Unique ID within the source part.
    package let id: String
    /// Relationship type (URI).
    package let type: String
    /// Target part or external address.
    package let target: String
    /// Optional `External` for external targets.
    package let targetMode: String?

    package init(_ id: String, _ type: String, _ target: String, _ targetMode: String? = nil) {
        self.id = id
        self.type = type
        self.target = target
        self.targetMode = targetMode
    }
}
