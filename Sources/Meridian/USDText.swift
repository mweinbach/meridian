import Foundation

/// Indented USDA text.
struct USDText {
    var text = ""
    var indent = 0

    mutating func line(_ s: String) {
        if !s.isEmpty { text += String(repeating: "    ", count: indent) }
        text += s
        text += "\n"
    }

    mutating func open(_ header: String) {
        for (i, part) in header.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if i == 0 { line(String(part)) } else { text += String(repeating: "    ", count: indent) + part + "\n" }
        }
        line("{")
        indent += 1
    }

    mutating func close() {
        indent -= 1
        line("}")
    }

    /// A single default value when constant, otherwise time samples.
    mutating func samples(_ declaration: String, _ values: [(Int, String)], metadata: String? = nil) {
        guard let first = values.first else { return }
        let suffix = metadata.map { " (\($0))" } ?? ""
        if values.count == 1 && first.0 == 0 {
            line("\(declaration) = \(first.1)\(suffix)")
            return
        }
        if !suffix.isEmpty { line(declaration + suffix) }
        line("\(declaration).timeSamples = {")
        indent += 1
        for (time, value) in values { line("\(time): \(value),") }
        indent -= 1
        line("}")
    }
}
