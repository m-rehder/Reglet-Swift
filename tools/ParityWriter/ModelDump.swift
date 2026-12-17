import Foundation
import Reglet
import RegletCore
import RegletPdf

/// Dumps the model the Swift reader builds, one "path = value" line per leaf, normalized like
/// the .NET dumper used for reader parity checks. Usage: ParityWriter dump <file>...
func dumpModels(_ paths: [String]) {
    for path in paths {
        var lines: [String] = []
        do {
            // "x.recover.pdf": a PDF read with the structure recovery (ADR-0033).
            let result = path.hasSuffix(".recover.pdf")
                ? try PdfDocumentReader.read([UInt8](try Data(contentsOf: URL(fileURLWithPath: path))), options: PdfReadOptions(recoverStructure: true, recoverFormulas: true))
                : try DocumentReader.read(path)
            var seen = Set<ObjectIdentifier>()
            walk("doc", result.document, &lines, 0, &seen)
            lines += result.warnings.map { "warning = \($0.message)" }
        } catch RegletError.validation(let message) {
            // The .NET dumper writes the exception type and its message.
            lines.append("error = DocumentValidationException: \(message)")
        } catch {
            lines.append("error = \(error)")
        }
        try? (lines.joined(separator: "\n") + "\n").write(toFile: path + ".swift.txt", atomically: false, encoding: .utf8)
    }
}

/// Swift names of properties whose .NET name differs (the dumper lowercases the first letter of the .NET name).
private let renamed = ["isChecked": "checked", "op": "operator"]

private func number(_ value: Double) -> String {
    let rounded = (value * 1000).rounded(.toNearestOrEven) / 1000  // like .NET Math.Round
    return rounded == rounded.rounded() && abs(rounded) < 1e15 ? String(Int64(rounded)) : String(rounded)
}

private func walk(_ path: String, _ value: Any, _ lines: inout [String], _ depth: Int, _ seen: inout Set<ObjectIdentifier>) {
    if depth > 60 { lines.append("\(path) = <deep>"); return }
    let mirror = Mirror(reflecting: value)
    if mirror.displayStyle == .optional {
        if let child = mirror.children.first { walk(path, child.value, &lines, depth, &seen) }
        return
    }
    switch value {
    case let text as String:
        lines.append("\(path) = " + text.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")); return
    case let flag as Bool: lines.append("\(path) = \(flag)"); return
    case let value as Double: lines.append("\(path) = \(number(value))"); return
    case let value as Float: lines.append("\(path) = \(number(Double(value)))"); return
    case let value as any BinaryInteger: lines.append("\(path) = \(value)"); return
    case let length as Length: lines.append("\(path) = \(number(length.points))pt"); return
    case let color as Color: lines.append("\(path) = \(color.description)"); return
    case let date as Date:
        let formatter = ISO8601DateFormatter()
        lines.append("\(path) = \(formatter.string(from: date))"); return
    // An empty array of any element type casts to [UInt8]; only the exact type is binary data.
    case let bytes as [UInt8] where type(of: value) == [UInt8].self: lines.append("\(path) = <\(bytes.count) bytes>"); return
    case let data as Data: lines.append("\(path) = <\(data.count) bytes>"); return
    default: break
    }
    if let object = value as AnyObject?, mirror.displayStyle == .class {
        if !seen.insert(ObjectIdentifier(object)).inserted { lines.append("\(path) = <cycle>"); return }
    }
    switch mirror.displayStyle {
    case .enum:
        if mirror.children.isEmpty { lines.append("\(path) = \(value)"); return }
        for child in mirror.children { lines.append("\(path) = \(child.label ?? "?")"); walk(path, child.value, &lines, depth + 1, &seen) }
        return
    case .collection, .set:
        for (index, child) in mirror.children.enumerated() { walk("\(path)[\(index)]", child.value, &lines, depth + 1, &seen) }
        return
    case .dictionary:
        let pairs = mirror.children.map { child -> (String, Any) in
            let pair = Array(Mirror(reflecting: child.value).children)
            return ("\(pair[0].value)", pair[1].value)
        }
        for (key, item) in pairs.sorted(by: { $0.0 < $1.0 }) { walk("\(path)[\(key)]", item, &lines, depth + 1, &seen) }
        return
    default: break
    }
    // .NET's char is Swift's Character.
    lines.append("\(path).@type = \(value is Character ? "Char" : String(describing: type(of: value)))")
    var children: [(String, Any)] = []
    var current: Mirror? = mirror
    while let level = current {
        for child in level.children {
            guard var label = child.label else { continue }
            if label.hasPrefix("_") { label.removeFirst() }
            if label.hasPrefix("source") && label != "sourceHasUnmodelledContent" { continue }
            // Stored only for the limits (internal in .NET, so its dumper does not see them).
            if label == "nodeCount" || label == "depth" { continue }
            children.append((renamed[label] ?? label, child.value))
        }
        current = level.superclassMirror
    }
    // A computed property in Swift, a public one in .NET.
    if let nary = value as? MathNary { children.append(("limitsAbove", nary.limitsAbove)) }
    for (label, child) in children.sorted(by: { $0.0 < $1.0 }) { walk("\(path).\(label)", child, &lines, depth + 1, &seen) }
}
