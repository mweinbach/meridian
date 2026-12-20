#if os(macOS)
import Foundation
import Meridian

/// Fields of the modifier kinds, and of the modifier options of mirror, array and solidify.
/// Every setter clamps to what `PolyEdit.validate` accepts, so a typed value never makes the
/// core refuse the stack; optional values return to nil at their default to keep saves small.
extension PolyEdit {
    static func flag(_ label: String, _ path: WritableKeyPath<PolyEdit, Bool?>, default fallback: Bool) -> Field {
        Field(id: label, control: .toggle({ $0[keyPath: path] ?? fallback }, { $0[keyPath: path] = $1 == fallback ? nil : $1 }))
    }

    static func whole(_ label: String, _ path: WritableKeyPath<PolyEdit, Int?>, _ range: ClosedRange<Int>, default fallback: Int) -> Field {
        Field(id: label, control: .integer(range, { $0[keyPath: path] ?? fallback }, { $0[keyPath: path] = min(range.upperBound, max(range.lowerBound, $1)) }))
    }

    /// A vector kept within `limit` per axis, in display units.
    static func bounded(_ label: String, _ path: WritableKeyPath<PolyEdit, V3?>, default fallback: V3 = .zero,
                        limit: Double = 1e6, scale: Double = 1) -> Field {
        Field(id: label, control: .vector({ D3($0[keyPath: path] ?? fallback) * scale }, {
            $0[keyPath: path] = V3(D3(min(limit, max(-limit, $1.x)), min(limit, max(-limit, $1.y)), min(limit, max(-limit, $1.z))) / scale)
        }))
    }

    /// An angle in degrees that is nil at zero, for "off unless set" angles.
    static func optionalAngle(_ label: String, _ path: WritableKeyPath<PolyEdit, Float?>) -> Field {
        Field(id: label, control: .number({ Double($0[keyPath: path] ?? 0) * degrees }, {
            $0[keyPath: path] = $1 > 0 ? Float(min(halfTurn, $1) / degrees) : nil
        }))
    }

    static let sweepLimit = Double(8 * Float.pi) * degrees
    static func sweep(_ label: String, default fallback: Float) -> Field {
        number(label, \.modifier.sweep, default: fallback, in: -sweepLimit...sweepLimit, scale: degrees)
    }

    static let axes = ["x", "y", "z"]

    var modifierFields: [PolyEditField] {
        switch kind {
        case "boolean":
            return [Field(id: "Operation", control: .choice(["difference", "union", "intersection"],
                                                           { $0.mode ?? "difference" }, { $0.mode = $1 == "difference" ? nil : $1 })),
                    Field(id: "Operand", control: .asset(.operand, none: nil, { $0.modifier.operand }, {
                        if $0.modifier.operand != $1 { $0.modifier.operandPart = nil }
                        $0.modifier.operand = $1
                    })),
                    Field(id: "Model part", control: .modelPart({ $0.modifier.operand }, { $0.modifier.operandPart }, { $0.modifier.operandPart = $1 })),
                    Self.bounded("Offset · m", \.offset), Self.bounded("Rotate · °", \.rotation, limit: 2 * Self.halfTurn, scale: Self.degrees),
                    Field(id: "Scale", control: .vector({ D3($0.scale ?? V3(repeating: 1)) }, { edit, v in
                        func size(_ x: Double) -> Float { Float((x < 0 ? -1 : 1) * min(1e6, max(1e-3, abs(x)))) }
                        let next = V3(size(v.x), size(v.y), size(v.z))
                        edit.scale = next == V3(repeating: 1) ? nil : next
                    })),
                    // −1 keeps the parts the operand's faces already have.
                    Field(id: "Part of cut faces", control: .integer(-1...65535, { $0.part ?? -1 }, { $0.part = $1 < 0 ? nil : min(65535, $1) })),
                    Self.flag("Merge into polygons", \.modifier.merge, default: true)]
        case "decimate":
            let by = Field(id: "Reduce by", control: .choice(["share", "triangles", "error"], { $0.decimateTarget }, { edit, target in
                edit.modifier.ratio = target == "share" ? edit.modifier.ratio ?? 0.5 : nil
                edit.count = target == "triangles" ? edit.count ?? 100 : nil
                if target == "error" { edit.amount = edit.amount ?? 0.01 }
            }))
            var all = [by]
            switch decimateTarget {
            case "share": all.append(Self.number("Keep · %", \.modifier.ratio, default: 0.5, in: 0.1...100, scale: 100))
            case "triangles": all.append(Self.whole("Triangles", \.count, 0...Int(Int32.max), default: 100))
            default: break
            }
            // Only the error bound limits an error-only decimate, so it cannot switch off there.
            all.append(Field(id: "Most error · m", control: .number({ Double($0.amount ?? 0) }, { edit, value in
                let alone = edit.modifier.ratio == nil && edit.count == nil
                edit.amount = alone ? Float(min(1e6, max(1e-6, value))) : value > 0 ? Float(min(1e6, value)) : nil
            })))
            all += [Self.optionalAngle("Keep edges past · °", \.angle), Self.flag("Lock open edges", \.modifier.lock, default: false),
                    Self.flag("Recover quads", \.modifier.quads, default: false)]
            return all
        case "repair":
            return [Field(id: "Weld · m", control: .number({ Double($0.amount ?? 0) }, { $0.amount = $1 > 0 ? Float(min(1e6, $1)) : nil })),
                    Self.whole("Fill holes up to · edges", \.count, 0...1_000_000, default: 4096),
                    Self.flag("Wind outward", \.modifier.orient, default: true)]
        case "unwrap":
            let method = mode ?? "charts"
            var all = [Self.mode("Method", ["charts", "angle", "seams"])]
            if method != "seams" { all.append(Self.number("Angle · °", \.angle, default: .pi / 3, in: 0...Self.halfTurn, scale: Self.degrees)) }
            if method == "charts" { all.append(Self.number("Most stretch", \.modifier.stretch, default: 1.15, in: 1...1000)) }
            all += [Self.whole("Relax rounds", \.count, 0...1000, default: 0),
                    Field(id: "Texture size · px", control: .integer(16...16384, { $0.modifier.resolution ?? 1024 }, { edit, size in
                        let next = min(16384, max(16, size))
                        edit.modifier.resolution = next
                        if let margin = edit.modifier.margin { edit.modifier.margin = min(margin, next / 4) }
                    })),
                    Field(id: "Margin · px", control: .integer(0...4096, { $0.modifier.margin ?? 4 }, { edit, margin in
                        edit.modifier.margin = min((edit.modifier.resolution ?? 1024) / 4, max(0, margin))
                    })),
                    Field(id: "Seams", control: .seams({ $0.modifier.seams?.count ?? 0 }))]
            return all
        case "limitedDissolve": return [Self.number("Angle · °", \.angle, default: 0.0873, in: 0...Self.halfTurn, scale: Self.degrees)]
        case "spin":
            let isFull = abs(abs(modifier.sweep ?? angle ?? 2 * .pi) - 2 * .pi) <= 1e-5
            return [Self.sweep("Angle · °", default: 2 * .pi),
                    Field(id: "Steps", control: .integer(1...256, { $0.modifier.steps ?? $0.count ?? 12 }, { edit, n in
                        let clamped = min(256, max(1, n))
                        edit.count = clamped
                        edit.modifier.steps = nil
                    })),
                    Field(id: "Axis", control: .vector({ D3($0.normal ?? V3(0, 1, 0)) }, { edit, v in
                        // A zero axis has no direction; keep the last one.
                        let next = V3(D3(min(1e6, max(-1e6, v.x)), min(1e6, max(-1e6, v.y)), min(1e6, max(-1e6, v.z))))
                        if length(next) > 0 { edit.normal = next }
                    })),
                    Self.bounded("Axis point · m", \.pivot),
                    Field(id: "Duplicate", control: .toggle({ $0.modifier.duplicate == true }, {
                        $0.modifier.duplicate = $1 ? true : nil
                    })),
                    Field(id: "Auto merge", control: .toggle({ $0.modifier.autoMerge ?? isFull }, {
                        $0.modifier.autoMerge = $1 == isFull ? nil : $1
                    })),
                    Self.number("Merge distance · m", \.modifier.mergeDistance, default: 1e-5, in: 0...1e6)]
        case "extrudeAlong":
            return [Field(id: "Path · m", control: .points(2...4096, { $0.modifier.path ?? [] }, { edit, points in
                        edit.modifier.path = points.map { V3(min(1e6, max(-1e6, $0.x)), min(1e6, max(-1e6, $0.y)), min(1e6, max(-1e6, $0.z))) }
                    })),
                    Field(id: "Twist · °", control: .number({ Double($0.modifier.sweep ?? 0) * Self.degrees }, {
                        $0.modifier.sweep = $1 == 0 ? nil : Float(min(Self.sweepLimit, max(-Self.sweepLimit, $1)) / Self.degrees)
                    })),
                    Self.number("End scale", \.amount, default: 1, in: 1e-3...1000)]
        case "extrudeAlongPath":
            return [Field(id: "Curve", control: .asset(.curve, none: nil, { $0.modifier.curve }, { $0.modifier.curve = $1 })),
                    Field(id: "Steps", control: .integer(1...256, { $0.modifier.steps ?? $0.count ?? 16 }, {
                        $0.modifier.steps = min(256, max(1, $1))
                        $0.count = nil
                    })),
                    Field(id: "Twist · °", control: .number({ Double($0.modifier.twist ?? 0) * Self.degrees }, {
                        $0.modifier.twist = $1 == 0 ? nil : Float(min(Self.sweepLimit, max(-Self.sweepLimit, $1)) / Self.degrees)
                    })),
                    Self.number("Taper", \.modifier.taper, default: 1, in: 0.01...10),
                    Field(id: "Flip normals", control: .toggle({ $0.modifier.flipNormals == true }, {
                        $0.modifier.flipNormals = $1 ? true : nil
                    }))]
        case "deform":
            let how = mode ?? "twist"
            var all = [Field(id: "Deform", control: .choice(["twist", "bend", "taper", "stretch", "shear"], { $0.mode ?? "twist" }, { edit, next in
                           edit.mode = next
                           if next == "taper" { edit.amount = edit.amount ?? 0.5; edit.modifier.sweep = nil }
                           else if next == "stretch" || next == "shear" { edit.amount = edit.amount ?? (next == "stretch" ? 1.5 : 0.5); edit.modifier.sweep = nil }
                           else { edit.modifier.sweep = edit.modifier.sweep ?? .pi / 4; edit.amount = nil }
                           if next != "bend" { edit.normal = nil }
                       })),
                       Field(id: "Along", control: .choice(Self.axes, { $0.axis ?? "y" }, { $0.axis = $1 }))]
            switch how {
            case "taper": all.append(Self.number("End scale", \.amount, default: 0.5, in: 0...1000))
            case "stretch": all.append(Self.number("Stretch", \.amount, default: 1.5, in: 1e-3...1000))
            case "shear": all.append(Self.number("Slope", \.amount, default: 0.5, in: -1000...1000))
            default: all.append(Self.sweep("Angle · °", default: .pi / 4))
            }
            if how == "bend" {
                // The core bends toward the next axis unless told otherwise.
                var next = V3.zero
                next[(Self.axes.firstIndex(of: axis ?? "y")! + 1) % 3] = 1
                all.append(Self.bounded("Bend toward", \.normal, default: next))
            }
            // Without a fixed center the deformation runs through the middle of what it moves.
            all.append(Field(id: "Fixed center", control: .toggle({ $0.pivot != nil }, { $0.pivot = $1 ? $0.pivot ?? .zero : nil })))
            if pivot != nil { all.append(Self.bounded("Center · m", \.pivot)) }
            return all + gradientFields
        case "displace":
            var all = [Field(id: "Source", control: .asset(.texture, none: "Noise", { $0.modifier.texture }, { edit, name in
                           edit.modifier.texture = name
                           edit.mode = name == nil ? nil : "texture"
                           edit.modifier.midlevel = nil
                           if name != nil { edit.modifier.seed = nil; edit.modifier.size = nil; edit.count = nil }
                       })),
                       Self.number("Strength · m", \.amount, default: 0.1)]
            if mode == "texture" {
                all.append(Self.number("Midlevel", \.modifier.midlevel, default: 0.5))
            } else {
                all += [Field(id: "Pattern", control: .choice(["noise", "cell", "ridged", "billow"], { $0.mode ?? "noise" }, {
                            $0.mode = $1 == "noise" ? nil : $1
                        })),
                        Self.number("Feature size · m", \.modifier.size, default: 1, in: 1e-6...1e6),
                        Self.whole("Octaves", \.count, 1...8, default: 3),
                        Field(id: "Seed", control: .seed({ $0.modifier.seed ?? 0 }, { $0.modifier.seed = $1 == 0 ? nil : $1 })),
                        Self.number("Offset", \.modifier.midlevel)]
            }
            all.append(Field(id: "Fixed direction", control: .toggle({ $0.normal != nil }, { $0.normal = $1 ? $0.normal ?? V3(0, 1, 0) : nil })))
            if normal != nil {
                all.append(Field(id: "Direction", control: .vector({ D3($0.normal ?? V3(0, 1, 0)) }, { edit, v in
                    let next = V3(D3(min(1e6, max(-1e6, v.x)), min(1e6, max(-1e6, v.y)), min(1e6, max(-1e6, v.z))))
                    if length(next) > 0 { edit.normal = next }
                })))
            }
            return all + gradientFields
        case "quadRemesh": return quadRemeshFields
        case "multires":
            // Nil levels follow the sculpt: the viewport shows its active level, renders the viewport level.
            let levels = (0...MultiresSculpt.maximumLevel).map(String.init)
            return [Field(id: "Sculpt", control: .text({ $0.modifier.sculpt ?? "" }, { edit, text in
                        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty { edit.modifier.sculpt = String(name.prefix(160)) }
                    })),
                    Field(id: "Viewport level", control: .choice(["sculpt"] + levels, { $0.modifier.level.map(String.init) ?? "sculpt" }, {
                        $0.modifier.level = Int($1)
                    })),
                    Field(id: "Render level", control: .choice(["viewport"] + levels, { $0.modifier.renderLevel.map(String.init) ?? "viewport" }, {
                        $0.modifier.renderLevel = Int($1)
                    }))]
        case "voxelRemesh":
            let by = Field(id: "Voxels by", control: .choice(["resolution", "size", "quads"], { $0.voxelTarget }, { edit, target in
                edit.modifier.resolution = target == "resolution" ? edit.modifier.resolution ?? 128 : nil
                edit.modifier.size = target == "size" ? edit.modifier.size ?? 0.05 : nil
                edit.count = target == "quads" ? edit.count ?? 5000 : nil
            }))
            var all = [by]
            switch voxelTarget {
            case "size": all.append(Self.number("Voxel · m", \.modifier.size, default: 0.05, in: 1e-5...1e5))
            case "quads": all.append(Self.whole("Quads", \.count, 8...PolyMesh.maximumTriangles / 2, default: 5000))
            default: all.append(Self.whole("Resolution", \.modifier.resolution, 4...VoxelRemeshOptions.maximumResolution, default: 128))
            }
            all += [Self.optionalAngle("Sharp edges past · °", \.angle),
                    Self.number("Project", \.modifier.project, default: 0, in: 0...1),
                    Self.whole("Smooth rounds", \.modifier.smooth, 0...100, default: 0),
                    Self.number("Adaptivity", \.modifier.adaptivity, default: 0, in: 0...1),
                    Field(id: "Mirror", control: .choice(["none"] + Self.axes, { $0.axis ?? "none" }, { $0.axis = $1 == "none" ? nil : $1 })),
                    Field(id: "Sheet shell", control: .choice(["auto", "set", "none"], { $0.shellChoice }, { edit, next in
                        edit.modifier.shell = next == "auto" ? nil : next == "none" ? 0 : edit.modifier.shell.flatMap { $0 > 0 ? $0 : nil } ?? 0.01
                    }))]
            if shellChoice == "set" { all.append(Self.number("Shell · m", \.modifier.shell, default: 0.01, in: 1e-6...1e5)) }
            all.append(Self.flag("Keep parts and UVs", \.modifier.transfer, default: true))
            return all
        default: return deformerFields
        }
    }

    /// How a voxel remesh treats open sheets: its own thickness, a set one, or none.
    var shellChoice: String { modifier.shell == nil ? "auto" : modifier.shell == 0 ? "none" : "set" }

    /// What sets a voxel remesh's voxel: a resolution, a size, or a quad count.
    var voxelTarget: String { count != nil ? "quads" : modifier.size != nil ? "size" : "resolution" }

    /// What limits a decimate: a share of the triangles, a triangle budget, or only the error.
    var decimateTarget: String { count != nil ? "triangles" : modifier.ratio != nil ? "share" : amount != nil ? "error" : "share" }

    var arrayFields: [PolyEditField] {
        var all = [Field(id: "Layout", control: .choice(["linear", "radial", "fit", "path"], { $0.mode ?? "linear" }, { edit, next in
                       edit.mode = next == "linear" ? nil : next
                       if next == "radial" { edit.count = edit.count ?? 6 } else { edit.modifier.sweep = nil; edit.axis = nil }
                       if next == "fit" || next == "path" { edit.count = nil }
                       if next == "fit" {
                           edit.modifier.length = edit.modifier.length ?? 2
                           if edit.offset.map({ length($0) > 0 }) != true { edit.offset = V3(1, 0, 0) }
                       } else { edit.modifier.length = nil }
                       if next == "path", edit.offset.map({ length($0) > 0 }) == false { edit.offset = nil }
                       if next == "path" { edit.modifier.path = edit.modifier.path ?? [.zero, V3(2, 0, 0)] }
                       else if next != "path" { edit.modifier.path = nil }
                   })),
                   Field(id: "Scale step", control: .vector({ D3($0.scale ?? V3(repeating: 1)) }, { edit, v in
                       func size(_ x: Double) -> Float { Float(min(1e6, max(1e-3, x))) }
                       let next = V3(size(v.x), size(v.y), size(v.z))
                       edit.scale = next == V3(repeating: 1) ? nil : next
                   }))]
        if mode == "radial" {
            all += [Self.sweep("Angle · °", default: 2 * .pi),
                    Field(id: "Around", control: .choice(Self.axes, { $0.axis ?? "y" }, { $0.axis = $1 })),
                    Self.bounded("Center · m", \.pivot)]
        }
        if mode == "fit" {
            all.append(Field(id: "Fill length · m", control: .number({ Double($0.modifier.length ?? 2) }, { edit, v in
                if v > 0 { edit.modifier.length = Float(min(1e6, v)) }
            })))
        }
        if mode == "path" {
            all.append(Field(id: "Path · m", control: .points(2...4096, { $0.modifier.path ?? [] }, { edit, points in
                edit.modifier.path = points.map { V3(min(1e6, max(-1e6, $0.x)), min(1e6, max(-1e6, $0.y)), min(1e6, max(-1e6, $0.z))) }
            })))
        }
        all += [Field(id: "Start cap", control: .asset(.operand, none: "None", { $0.modifier.startCap }, { $0.modifier.startCap = $1 })),
                Field(id: "End cap", control: .asset(.operand, none: "None", { $0.modifier.endCap }, { $0.modifier.endCap = $1 }))]
        return all
    }

    var solidifyFields: [PolyEditField] {
        [Self.number("Side", \.modifier.side, default: -1, in: -1...1), Self.flag("Even thickness", \.modifier.even, default: false),
         Self.flag("Close open edges", \.modifier.rim, default: true)]
    }
}

extension PolyEdit {
    /// The `values` words of the modifier kinds.
    var modifierValues: [String] {
        var parts = [String]()
        switch kind {
        case "boolean":
            parts.append("\(mode ?? "difference") with \(modifier.operand ?? "nothing")")
            if let part = modifier.operandPart { parts.append(part.description) }
        case "decimate":
            if let ratio = modifier.ratio { parts.append(String(format: "keep %.3g%%", ratio * 100)) }
            if let count { parts.append("keep \(count) triangles") }
            if let amount { parts.append("error ≤ \(Self.metres(amount))") }
            if modifier.lock == true { parts.append("open edges locked") }
        case "repair":
            if let amount, amount > 0 { parts.append("weld \(Self.metres(amount))") }
            parts.append(count == 0 ? "no hole filling" : "holes ≤ \(count ?? 4096) edges")
            if modifier.orient == false { parts.append("winding kept") }
        case "unwrap":
            parts.append(mode ?? "charts")
            if let seams = modifier.seams, !seams.isEmpty { parts.append("\(seams.count) seam\(seams.count == 1 ? "" : "s")") }
            if let size = modifier.resolution { parts.append("\(size) px") }
        case "limitedDissolve": parts.append("under \(Self.degrees(angle ?? 0.0873))")
        case "spin":
            let steps = modifier.steps ?? count ?? 12
            parts.append("\(Self.degrees(modifier.sweep ?? angle ?? 2 * .pi)) · \(steps) step\(steps == 1 ? "" : "s")")
            if modifier.duplicate == true { parts.append("duplicate") }
        case "extrudeAlong":
            parts.append("\(modifier.path?.count ?? 0) points")
            if let sweep = modifier.sweep, sweep != 0 { parts.append("twist \(Self.degrees(sweep))") }
            if let amount, amount != 1 { parts.append(String(format: "end × %.3g", amount)) }
        case "extrudeAlongPath":
            let steps = modifier.steps ?? count ?? 16
            parts.append("along \(modifier.curve ?? "nothing") · \(steps) step\(steps == 1 ? "" : "s")")
            if let twist = modifier.twist, twist != 0 { parts.append("twist \(Self.degrees(twist))") }
            if let taper = modifier.taper, taper != 1 { parts.append(String(format: "taper × %.3g", taper)) }
        case "deform":
            let along = "along \((axis ?? "y").uppercased())"
            if mode == "taper" { parts.append(String(format: "taper to %.3g", amount ?? 1) + " " + along) }
            else if mode == "stretch" || mode == "shear" { parts.append(String(format: "%@ %.3g", mode!, amount ?? 1) + " " + along) }
            else { parts.append("\(mode ?? "twist") \(Self.degrees(modifier.sweep ?? 0)) \(along)") }
        case "displace":
            parts.append(mode == "texture" ? "texture \(modifier.texture ?? "")" : mode ?? "noise")
            parts.append(Self.metres(amount ?? 0))
            if mode != "texture", let seed = modifier.seed { parts.append("seed \(seed)") }
            if modifier.gradient != nil { parts.append("faded") }
        case "quadRemesh": parts += quadRemeshValues
        case "multires":
            parts.append(modifier.sculpt ?? "no sculpt")
            parts.append(modifier.level.map { "level \($0)" } ?? "sculpt level")
            if let render = modifier.renderLevel { parts.append("render \(render)") }
        case "voxelRemesh":
            if let size = modifier.size { parts.append("voxel \(Self.metres(size))") }
            else if let count { parts.append("about \(count) quads") }
            else { parts.append("\(modifier.resolution ?? VoxelRemeshOptions.defaultResolution) voxels") }
            if let angle { parts.append("sharp past \(Self.degrees(angle))") }
            if let axis { parts.append("mirror \(axis.uppercased())") }
            if let smooth = modifier.smooth, smooth > 0 { parts.append("smooth \(smooth)") }
            if let project = modifier.project, project > 0 { parts.append(String(format: "project %.2g", project)) }
            if let adaptivity = modifier.adaptivity, adaptivity > 0 { parts.append(String(format: "adaptive %.2g", adaptivity)) }
        default: parts += deformerValues
        }
        return parts
    }
}
#endif
