#if os(macOS)
import Foundation
import Meridian

/// One value of an edit that the adjust and stack panels can change. The list per kind is
/// data, so the panels and their tests read the same description.
struct PolyEditField: Identifiable {
    enum Control {
        case number((PolyEdit) -> Double, (inout PolyEdit, Double) -> Void)
        case integer(ClosedRange<Int>, (PolyEdit) -> Int, (inout PolyEdit, Int) -> Void)
        case vector((PolyEdit) -> D3, (inout PolyEdit, D3) -> Void)
        case choice([String], (PolyEdit) -> String, (inout PolyEdit, String) -> Void)
        case toggle((PolyEdit) -> Bool, (inout PolyEdit, Bool) -> Void)
        /// Another asset of the scene. `none` names the choice of no asset; without it one is required.
        case asset(AssetList, none: String?, (PolyEdit) -> String?, (inout PolyEdit, String?) -> Void)
        /// One part of the model the edit reads, or all of them. Shown only when that asset is a model.
        case modelPart((PolyEdit) -> String?, (PolyEdit) -> ModelPartReference?, (inout PolyEdit, ModelPartReference?) -> Void)
        /// Points edited by number, added, removed and reordered.
        case points(ClosedRange<Int>, (PolyEdit) -> [V3], (inout PolyEdit, [V3]) -> Void)
        /// A whole number that only varies a pattern, with a button for a fresh one.
        case seed((PolyEdit) -> Int, (inout PolyEdit, Int) -> Void)
        /// Unwrap seams: a count, set from the edge selection or cleared.
        case seams((PolyEdit) -> Int)
        /// A name, committed when typing ends.
        case text((PolyEdit) -> String, (inout PolyEdit, String) -> Void)
    }
    /// Which assets an asset field offers.
    enum AssetList { case operand, texture, curve }
    let id: String
    let control: Control
}

extension PolyEdit {
    static let degrees = 180 / Double.pi
    /// The core compares angles as `Float`, where π rounds below `Double.pi`; limits in degrees
    /// come from the `Float` values so a clamped angle never lands a hair past them.
    static let halfTurn = Double(Float.pi) * degrees
    typealias Field = PolyEditField

    static func number(_ label: String, _ path: WritableKeyPath<PolyEdit, Float?>, default fallback: Float = 0,
                               in range: ClosedRange<Double> = -1e6...1e6, scale: Double = 1) -> Field {
        Field(id: label, control: .number({ Double($0[keyPath: path] ?? fallback) * scale },
                                          { $0[keyPath: path] = Float(min(range.upperBound, max(range.lowerBound, $1)) / scale) }))
    }

    static func integer(_ label: String, _ range: ClosedRange<Int>, default fallback: Int = 1) -> Field {
        Field(id: label, control: .integer(range, { $0.count ?? fallback }, { $0.count = min(range.upperBound, max(range.lowerBound, $1)) }))
    }

    static func vector(_ label: String, _ path: WritableKeyPath<PolyEdit, V3?>, default fallback: V3 = .zero, scale: Double = 1) -> Field {
        Field(id: label, control: .vector({ D3($0[keyPath: path] ?? fallback) * scale }, { $0[keyPath: path] = V3($1 / scale) }))
    }

    static func mode(_ label: String, _ options: [String]) -> Field {
        Field(id: label, control: .choice(options, { $0.mode ?? options[0] }, { $0.mode = $1 }))
    }

    /// The values this kind reads, in the order the panels show them.
    var fields: [PolyEditField] {
        switch kind {
        case "transform":
            var all = [Self.vector("Move · m", \.offset), Self.vector("Rotate · °", \.rotation, scale: Self.degrees),
                       Self.vector("Scale", \.scale, default: V3(repeating: 1))]
            if pivot != nil { all.append(Self.vector("Pivot · m", \.pivot)) }
            // Zero turns proportional editing off; the core wants no radius at all then.
            all.append(Field(id: "Falloff radius · m", control: .number({ Double($0.radius ?? 0) }, {
                $0.radius = $1 > 0 ? Float(min($1, 1e6)) : nil
                if $0.radius == nil { $0.falloff = nil }
            })))
            if radius != nil {
                all.append(Field(id: "Falloff", control: .choice(["smooth", "linear", "sharp", "root", "constant"],
                                                                  { $0.falloff ?? "smooth" }, { $0.falloff = $1 })))
            }
            return all + gradientFields
        case "extrude":
            return [offset == nil ? Self.number("Distance · m", \.amount) : Self.vector("Offset · m", \.offset),
                    Self.mode("Faces", ["region", "individual"])]
        case "inset": return [Self.number("Width · m", \.amount), Self.number("Depth · m", \.depth), Self.mode("Faces", ["region", "individual"])]
        case "bevel":
            return [Self.number("Width · m", \.amount, default: 0.1, in: 0...1e6), Self.integer("Segments", 1...16),
                    Self.number("Profile", \.profile, default: 0.5, in: 0...1)]
        // The core takes a slide strictly inside −1…1.
        case "loopCut": return [Self.integer("Cuts", 1...64), Self.number("Slide", \.amount, in: -0.999...0.999)]
        case "edgeSlide": return [Self.number("Slide", \.amount, in: -0.999...0.999)]
        case "subdivideEdges": return [Self.integer("Cuts", 1...64)]
        case "bisect":
            return [Self.vector("Point · m", \.point), Self.vector("Normal", \.normal, default: V3(0, 1, 0)),
                    Self.mode("Keep", ["split", "above", "below"]),
                    Field(id: "Cap the opening", control: .toggle({ $0.fill == true }, { $0.fill = $1 ? true : nil }))]
        case "knife": return [Self.vector("Point · m", \.point), Self.vector("Normal", \.normal, default: V3(0, 1, 0))]
        case "gridFill":
            // Zero leaves the span to the core: a quarter of the loop.
            return [Field(id: "Span", control: .integer(0...4096, { $0.count ?? 0 }, { $0.count = $1 > 0 ? min(4096, $1) : nil })),
                    Self.vector("Start near · m", \.point)]
        case "bridge": return [Self.integer("Rows", 1...64)]
        case "merge":
            let how = Self.mode("Weld", ["distance", "center", "collapse"])
            return mode ?? "distance" == "distance" ? [how, Self.number("Distance · m", \.amount, default: 1e-4, in: 0...1e6)] : [how]
        case "recalculateNormals": return [Self.mode("Point", ["outside", "inside"])]
        case "trisToQuads": return [Self.number("Angle · °", \.angle, default: 0.7, in: 0...Self.halfTurn, scale: Self.degrees)]
        case "mirror":
            return [Field(id: "Axis", control: .choice(["x", "y", "z"], { $0.axis ?? "x" }, { $0.axis = $1 })),
                    Self.bounded("Plane point · m", \.point), Self.number("Weld · m", \.amount, default: 1e-4, in: 0...1e6),
                    Self.flag("Clip at the plane", \.modifier.clip, default: false)]
        case "array":
            // Fit and path work out the count, and a step there may not be zero.
            let counted = mode != "fit" && mode != "path"
            let step = counted ? Self.bounded("Step · m", \.offset) : Field(id: "Step · m", control: .vector({ D3($0.offset ?? .zero) }, {
                let next = V3(D3(min(1e6, max(-1e6, $1.x)), min(1e6, max(-1e6, $1.y)), min(1e6, max(-1e6, $1.z))))
                if length(next) > 0 { $0.offset = next }
            }))
            return (counted ? [Self.integer("Copies", 1...256)] : []) + [step,
                    Self.bounded("Turn · °", \.rotation, limit: 2 * Self.halfTurn, scale: Self.degrees),
                    Self.number("Weld · m", \.amount, default: 1e-4, in: 0...1e6)] + arrayFields
        case "solidify": return [Self.number("Thickness · m", \.amount, default: 0.1)] + solidifyFields
        case "subdivide": return [Self.integer("Levels", 1...6)]
        case "sharp": return [Self.mode("Edges", ["mark", "clear"])]
        case "crease": return [Self.number("Crease", \.amount, in: 0...1)]
        case "autoSmooth": return [Self.number("Angle · °", \.angle, in: 0...Self.halfTurn, scale: Self.degrees)]
        case "part":
            return [Field(id: "Part", control: .integer(0...65535, { $0.part ?? 0 }, { $0.part = min(65535, max(0, $1)) }))]
        default: return Self.uvKinds.contains(kind) ? uvFields : modifierFields
        }
    }
}
#endif
