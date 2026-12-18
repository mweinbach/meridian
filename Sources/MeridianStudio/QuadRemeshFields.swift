#if os(macOS)
import Foundation
import Meridian

/// The Quad remesh entry in the modifier list. The fields are the ones the
/// agent's `quadRemesh` stack entry carries; guide lines and the finer region
/// come from what was selected when the entry was added.
extension PolyEdit {
    /// Whether the entry's selection marks a region of finer quads and not guide lines:
    /// the tool sets the factor when it is added on selected faces or vertices.
    var quadRemeshRegion: Bool { select != nil && amount != nil }

    var quadRemeshFields: [PolyEditField] {
        var all = [Field(id: "Size by", control: .choice(["quads", "edge length"], { $0.modifier.size == nil ? "quads" : "edge length" }, { edit, next in
            if next == "quads" {
                edit.modifier.size = nil
                edit.count = edit.count ?? 600
            } else {
                edit.count = nil
                edit.modifier.size = edit.modifier.size ?? 0.1
            }
        }))]
        all.append(modifier.size == nil ? Self.whole("Quads", \.count, QuadRemeshOptions.quadRange, default: 600)
                                        : Self.number("Edge · m", \.modifier.size, default: 0.1, in: 1e-6...1e6))
        all += [Field(id: "Adaptive", control: .number({ Double($0.modifier.adaptive ?? 0) }, { $0.modifier.adaptive = $1 > 0 ? Float(min(1, $1)) : nil })),
                Self.flag("Keep sharp edges", \.modifier.sharp, default: true)]
        if modifier.sharp != false {
            all.append(Self.number("Sharp past · °", \.angle, default: 40 * .pi / 180, in: 3...Self.halfTurn, scale: Self.degrees))
        }
        all.append(Field(id: "Symmetry", control: .choice(["none"] + Self.axes, { $0.axis ?? "none" }, { edit, next in
            edit.axis = next == "none" ? nil : next
            if edit.axis == nil { edit.modifier.sides = nil }
        })))
        if axis != nil {
            all.append(Field(id: "Side kept", control: .choice(QuadRemeshOptions.sides, { $0.modifier.sides ?? "positive" }, {
                $0.modifier.sides = $1 == "positive" ? nil : $1
            })))
        }
        all.append(Self.flag("Carry UVs, parts and edges", \.modifier.transfer, default: false))
        if quadRemeshRegion {
            all.append(Field(id: "Finer in selection ×", control: .number({ Double($0.amount ?? 2) }, { $0.amount = Float(min(10, max(0.1, $1))) })))
        }
        return all
    }

    var quadRemeshValues: [String] {
        var parts = [modifier.size.map { "edge \(Self.metres($0))" } ?? "\(count ?? 0) quads"]
        if let adaptive = modifier.adaptive { parts.append(String(format: "adaptive %.2g", adaptive)) }
        if modifier.sharp == false { parts.append("no sharp lines") }
        if let axis { parts.append("mirror \(axis.uppercased())" + (modifier.sides.map { " " + $0 } ?? "")) }
        if modifier.transfer == true { parts.append("UVs, parts and edges carried") }
        if let guides = modifier.guides, !guides.isEmpty { parts.append("\(guides.count) guide\(guides.count == 1 ? "" : "s")") }
        if quadRemeshRegion { parts.append(String(format: "%.3g× finer", amount ?? 2)) }
        return parts
    }
}
#endif
