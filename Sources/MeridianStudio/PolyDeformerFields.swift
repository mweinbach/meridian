#if os(macOS)
import Foundation
import Meridian

/// Fields, words and icons of the deforming and cleanup kinds (shrinkwrap through selection),
/// and the gradient that fades the deforming ones. Setters clamp to what the core accepts.
extension PolyEdit {
    static let deformerTitles: [String: String] = [
        "shrinkwrap": "Shrinkwrap", "smooth": "Smooth", "lattice": "Lattice", "curveDeform": "Curve deform", "cast": "Cast",
        "wireframe": "Wireframe", "weld": "Weld", "screw": "Screw", "weightedNormals": "Weighted normals",
        "edgeSplit": "Edge split", "mask": "Mask", "selection": "Save selection",
    ]

    static let deformerSymbols: [String: String] = [
        "shrinkwrap": "arrow.down.right.and.arrow.up.left", "smooth": "drop", "lattice": "grid",
        "curveDeform": "point.bottomleft.forward.to.point.topright.scurvepath", "cast": "circle.circle",
        "wireframe": "cube.transparent", "weld": "link", "screw": "tornado", "weightedNormals": "arrow.up.to.line",
        "edgeSplit": "scissors", "mask": "eye.slash", "selection": "bookmark",
    ]

    /// Kinds whose movement a gradient can fade.
    static let fading: Set<String> = ["shrinkwrap", "smooth", "lattice", "curveDeform", "cast", "transform", "deform", "displace"]

    private static func positive(_ x: Double, _ high: Double = 1e6) -> Float? { x > 0 ? Float(min(high, x)) : nil }

    /// Fade: none, along a line, or around a point, with its curve.
    var gradientFields: [PolyEditField] {
        let shape = modifier.gradient.map { $0.point != nil ? "around a point" : "along a line" } ?? "none"
        var all = [Field(id: "Fade", control: .choice(["none", "along a line", "around a point"], { _ in shape }, { edit, next in
            switch next {
            case "along a line": edit.modifier.gradient = PolyGradient(from: V3(0, -0.5, 0), to: V3(0, 0.5, 0))
            case "around a point": edit.modifier.gradient = PolyGradient(point: .zero, radius: 1)
            default: edit.modifier.gradient = nil
            }
        }))]
        guard let gradient = modifier.gradient else { return all }
        func point(_ label: String, _ path: WritableKeyPath<PolyGradient, V3?>, other: WritableKeyPath<PolyGradient, V3?>?) -> Field {
            Field(id: label, control: .vector({ D3($0.modifier.gradient?[keyPath: path] ?? .zero) }, { edit, v in
                let next = V3(D3(min(1e6, max(-1e6, v.x)), min(1e6, max(-1e6, v.y)), min(1e6, max(-1e6, v.z))))
                // The two ends of a line must stay apart.
                if let other, let end = edit.modifier.gradient?[keyPath: other], length(end - next) <= 1e-6 { return }
                edit.modifier.gradient?[keyPath: path] = next
            }))
        }
        if gradient.point != nil {
            all += [point("Fade center · m", \.point, other: nil),
                    Field(id: "Fade radius · m", control: .number({ Double($0.modifier.gradient?.radius ?? 1) }, { edit, v in
                        if let r = Self.positive(v) { edit.modifier.gradient?.radius = r }
                    }))]
        } else {
            all += [point("Fade from · m", \.from, other: \.to), point("Fade to · m", \.to, other: \.from)]
        }
        all += [Field(id: "Fade curve", control: .choice(PolyGradient.curves, { $0.modifier.gradient?.curve ?? "smooth" }, {
                    $0.modifier.gradient?.curve = $1 == "smooth" ? nil : $1
                })),
                Field(id: "Invert fade", control: .toggle({ $0.modifier.gradient?.invert == true }, {
                    $0.modifier.gradient?.invert = $1 ? true : nil
                }))]
        return all
    }

    var deformerFields: [PolyEditField] {
        switch kind {
        case "shrinkwrap":
            let how = mode ?? "nearest"
            var all = [Self.mode("Wrap", ["nearest", "project", "surface"]),
                       Field(id: "Target", control: .asset(.operand, none: nil, { $0.modifier.operand }, {
                           if $0.modifier.operand != $1 { $0.modifier.operandPart = nil }
                           $0.modifier.operand = $1
                       })),
                       Field(id: "Model part", control: .modelPart({ $0.modifier.operand }, { $0.modifier.operandPart }, { $0.modifier.operandPart = $1 })),
                       Self.bounded("Target offset · m", \.offset),
                       Self.number("Amount", \.amount, default: 1, in: -10...10),
                       Field(id: "Reach · m", control: .number({ Double($0.modifier.limit ?? 0) }, { $0.modifier.limit = Self.positive($1) })),
                       Self.number("Gap · m", \.modifier.gap)]
            if how == "project" {
                all += [Field(id: "Direction", control: .vector({ D3($0.normal ?? .zero) }, { edit, v in
                            let next = V3(D3(min(1e6, max(-1e6, v.x)), min(1e6, max(-1e6, v.y)), min(1e6, max(-1e6, v.z))))
                            edit.normal = length(next) > 0 ? next : nil
                        })),
                        Field(id: "Sides", control: .choice(["both", "forward", "backward"], { $0.modifier.sides ?? "both" }, {
                            $0.modifier.sides = $1 == "both" ? nil : $1
                        }))]
            }
            return all + gradientFields
        case "smooth":
            return [Self.mode("Weights", ["uniform", "cotangent"]), Self.whole("Rounds", \.count, 1...1000, default: 1),
                    Self.number("Factor", \.amount, default: 0.5, in: 0...1), Self.flag("Keep volume", \.modifier.preserve, default: false),
                    Field(id: "Open edges", control: .choice(["along", "fixed", "free"], { $0.modifier.border ?? "along" }, {
                        $0.modifier.border = $1 == "along" ? nil : $1
                    }))] + gradientFields
        case "lattice":
            let grid = modifier.grid ?? [2, 2, 2], total = grid.reduce(1, *)
            var all = Self.axes.indices.map { axis in
                Field(id: "Points along \(Self.axes[axis].uppercased())", control: .integer(2...16, { ($0.modifier.grid ?? [2, 2, 2])[axis] }, {
                    var next = $0.modifier.grid ?? [2, 2, 2]
                    next[axis] = min(16, max(2, $1))
                    // The offsets belong to the old grid; a new grid starts flat.
                    if next != $0.modifier.grid { $0.modifier.offsets = nil }
                    $0.modifier.grid = next
                }))
            }
            all += [Self.mode("Interpolation", ["bezier", "linear", "bspline"]),
                    Field(id: "Fixed box", control: .toggle({ $0.modifier.low != nil }, {
                        $0.modifier.low = $1 ? $0.modifier.low ?? V3(repeating: -0.5) : nil
                        $0.modifier.high = $1 ? $0.modifier.high ?? V3(repeating: 0.5) : nil
                    }))]
            if modifier.low != nil {
                all += [Field(id: "Box low · m", control: .vector({ D3($0.modifier.low ?? .zero) }, { edit, v in
                            let high = D3(edit.modifier.high ?? V3(repeating: 0.5))
                            edit.modifier.low = V3(D3(min(high.x - 1e-4, max(-1e6, v.x)), min(high.y - 1e-4, max(-1e6, v.y)),
                                                      min(high.z - 1e-4, max(-1e6, v.z))))
                        })),
                        Field(id: "Box high · m", control: .vector({ D3($0.modifier.high ?? .zero) }, { edit, v in
                            let low = D3(edit.modifier.low ?? V3(repeating: -0.5))
                            edit.modifier.high = V3(D3(max(low.x + 1e-4, min(1e6, v.x)), max(low.y + 1e-4, min(1e6, v.y)),
                                                       max(low.z + 1e-4, min(1e6, v.z))))
                        }))]
            }
            all.append(Field(id: "Point offsets · m (x fastest)", control: .points(total...total, {
                $0.modifier.offsets ?? Array(repeating: .zero, count: total)
            }, { edit, points in
                var next = points.map { V3(min(1e6, max(-1e6, $0.x)), min(1e6, max(-1e6, $0.y)), min(1e6, max(-1e6, $0.z))) }
                next = Array((next + Array(repeating: V3.zero, count: total)).prefix(total))
                edit.modifier.offsets = next.allSatisfy { $0 == .zero } ? nil : next
            })))
            return all + gradientFields
        case "curveDeform":
            return [Field(id: "Path · m", control: .points(2...4096, { $0.modifier.path ?? [] }, { edit, points in
                        edit.modifier.path = points.map { V3(min(1e6, max(-1e6, $0.x)), min(1e6, max(-1e6, $0.y)), min(1e6, max(-1e6, $0.z))) }
                        if edit.modifier.radii?.count != points.count { edit.modifier.radii = nil }
                    })),
                    Field(id: "Lay along", control: .choice(Self.axes, { $0.axis ?? "x" }, { $0.axis = $1 == "x" ? nil : $1 })),
                    Field(id: "Length", control: .choice(["keep", "stretch"], { $0.mode ?? "keep" }, { $0.mode = $1 == "keep" ? nil : $1 })),
                    Field(id: "Twist · °", control: .number({ Double($0.modifier.sweep ?? 0) * Self.degrees }, {
                        $0.modifier.sweep = $1 == 0 ? nil : Float(min(Self.sweepLimit, max(-Self.sweepLimit, $1)) / Self.degrees)
                    }))] + gradientFields
        case "cast":
            var all = [Self.mode("Form", ["sphere", "cylinder", "box"]), Self.number("Factor", \.amount, default: 1, in: -10...10),
                       Field(id: "Radius · m", control: .number({ Double($0.radius ?? 0) }, { $0.radius = Self.positive($1) }))]
            if mode == "cylinder" { all.append(Field(id: "Axis", control: .choice(Self.axes, { $0.axis ?? "y" }, { $0.axis = $1 }))) }
            all.append(Field(id: "Fixed center", control: .toggle({ $0.pivot != nil }, { $0.pivot = $1 ? $0.pivot ?? .zero : nil })))
            if pivot != nil { all.append(Self.bounded("Center · m", \.pivot)) }
            return all + gradientFields
        case "wireframe":
            return [Field(id: "Thickness · m", control: .number({ Double($0.amount ?? 0.02) }, { edit, v in
                        if let t = Self.positive(v) { edit.amount = t }
                    })),
                    Self.number("Side", \.modifier.side, default: 0, in: -1...1), Self.flag("Even thickness", \.modifier.even, default: true)]
        case "weld":
            return [Self.number("Distance · m", \.amount, default: 0.001, in: 0...1e6), Self.mode("Vertices", ["all", "boundary"])]
        case "screw":
            return [Field(id: "Angle · °", control: .number({ Double($0.modifier.sweep ?? 2 * .pi) * Self.degrees }, { edit, v in
                        guard v != 0 else { return }
                        edit.modifier.sweep = Float(min(Self.sweepLimit, max(-Self.sweepLimit, v)) / Self.degrees)
                    })),
                    Self.whole("Steps", \.count, 1...4096, default: 16), Self.number("Rise per turn · m", \.amount),
                    Field(id: "Axis", control: .vector({ D3($0.normal ?? V3(0, 1, 0)) }, { edit, v in
                        let next = V3(D3(min(1e6, max(-1e6, v.x)), min(1e6, max(-1e6, v.y)), min(1e6, max(-1e6, v.z))))
                        if length(next) > 0 { edit.normal = next }
                    })),
                    Self.bounded("Axis point · m", \.pivot)]
        case "weightedNormals":
            return [Self.mode("Weigh by", ["area", "angle", "areaAngle"]), Self.number("Weight", \.amount, default: 50, in: 1...100)]
        case "edgeSplit":
            return [Self.number("Angle · °", \.angle, default: .pi / 6, in: 0...Self.halfTurn, scale: Self.degrees),
                    Self.mode("Split", ["both", "angle", "sharp"])]
        case "mask": return [Self.mode("Faces", ["keep", "remove"])]
        case "selection":
            return [Field(id: "Name", control: .text({ $0.modifier.name ?? "" }, { edit, text in
                        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty { edit.modifier.name = String(name.prefix(160)) }
                    }))]
        case "triangulate": return [Self.mode("Method", ["clip", "beauty", "shortest", "longest", "fan"])]
        default: return retopologyFields
        }
    }

    /// The `values` words of these kinds.
    var deformerValues: [String] {
        var parts = [String]()
        switch kind {
        case "shrinkwrap":
            parts.append("\(mode ?? "nearest") onto \(modifier.operand ?? "nothing")")
            if let gap = modifier.gap, gap != 0 { parts.append("gap \(Self.metres(gap))") }
        case "smooth":
            parts.append("\(count ?? 1) round\(count ?? 1 == 1 ? "" : "s") \(mode ?? "uniform")")
            if modifier.preserve == true { parts.append("keeps volume") }
        case "lattice":
            parts.append((modifier.grid ?? []).map(String.init).joined(separator: "×") + " \(mode ?? "bezier")")
            let moved = modifier.offsets?.filter { $0 != .zero }.count ?? 0
            parts.append("\(moved) point\(moved == 1 ? "" : "s") moved")
        case "curveDeform":
            parts.append("\(modifier.path?.count ?? 0) points along \((axis ?? "x").uppercased())")
            if mode == "stretch" { parts.append("stretched") }
            if let sweep = modifier.sweep, sweep != 0 { parts.append("twist \(Self.degrees(sweep))") }
        case "cast": parts.append(String(format: "%@ × %.3g", mode ?? "sphere", amount ?? 1))
        case "wireframe": parts.append(Self.metres(amount ?? 0.02))
        case "weld":
            parts.append("within \(Self.metres(amount ?? 0.001))")
            if mode == "boundary" { parts.append("open edges") }
        case "screw":
            parts.append("\(Self.degrees(modifier.sweep ?? 2 * .pi)) · \(count ?? 16) steps")
            parts.append("rise \(Self.metres(amount ?? 0))")
        case "weightedNormals": parts.append(String(format: "%@ %.3g", mode ?? "area", amount ?? 50))
        case "edgeSplit": parts.append("\(mode ?? "both") past \(Self.degrees(angle ?? .pi / 6))")
        case "mask": parts.append(mode ?? "keep")
        case "selection": parts.append("as \(modifier.name ?? "")")
        case "triangulate": if let mode { parts.append(mode) }
        default: parts += retopologyValues
        }
        if modifier.gradient != nil { parts.append("faded") }
        return parts
    }
}
#endif
