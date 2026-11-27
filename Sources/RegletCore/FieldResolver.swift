/// Calculates uncached general fields without changing the source document.
public enum FieldResolver {
    public static func resolve(_ document: PortableDocument, context: FieldContext) throws -> PortableDocument {
        try DocumentLimits.enforce(document, limits: .default)
        func inlines(_ values: [Inline]) throws -> [Inline] {
            try values.map { inline in
                if let field = inline as? Field, field.result == nil,
                   let value = FieldEvaluator.evaluate(field, context: context) {
                    return try Field(instruction: field.instruction, result: value)
                }
                if let link = inline as? Hyperlink {
                    let inner = try inlines(link.inlines)
                    if !zip(inner, link.inlines).allSatisfy({ $0 === $1 }) {
                        return try Hyperlink(target: link.target, inlines: inner)
                    }
                }
                return inline
            }
        }
        // A document read from a package keeps its bands from the source.
        return try ModelRewriter.rewrite(document, includeBands: document.sourcePackage == nil, inlines)
    }
}
