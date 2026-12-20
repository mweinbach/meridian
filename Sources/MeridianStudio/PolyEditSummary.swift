#if os(macOS)
import Foundation
import Meridian

/// Words for edits and selectors, as the edit stack and history list show them.
extension PolySelector {
    private static func plural(_ element: PolyElement?, _ count: Int = 2) -> String {
        let word = element?.rawValue ?? "face"
        return count == 1 ? word : word == "vertex" ? "vertices" : word + "s"
    }

    /// `+Y` for an axis direction, otherwise the rounded vector.
    static func direction(_ d: V3) -> String {
        let n = normalized(d)
        for (i, name) in ["X", "Y", "Z"].enumerated() where abs(n[i]) > 0.999 { return (n[i] > 0 ? "+" : "−") + name }
        return String(format: "(%.2f, %.2f, %.2f)", n.x, n.y, n.z)
    }

    static func point(_ p: V3) -> String { String(format: "(%.2f, %.2f, %.2f)", p.x, p.y, p.z) }

    var summary: String {
        let inner = of?.first?.summary ?? ""
        let result: String
        switch kind {
        case "all": result = "all \(Self.plural(element))"
        case "index":
            let n = indices?.count ?? 0
            result = n == 0 ? "nothing" : "\(n) \(Self.plural(element, n)) by number"
        case "normal": result = "faces facing \(Self.direction(direction ?? V3(0, 1, 0)))"
        case "box": result = "\(Self.plural(element ?? .vertex)) in a box"
        case "nearest":
            let n = count ?? 1
            result = "\(n == 1 ? Self.plural(element ?? .vertex, 1) : "\(n) \(Self.plural(element ?? .vertex))") nearest \(Self.point(point ?? .zero))"
        case "part": result = "part \(part ?? 0)"
        case "sharp": result = angle.map { String(format: "edges bent past %.0f°", $0 * 180 / .pi) } ?? "sharp edges"
        case "boundary": result = "open edges"
        case "coplanar": result = "faces coplanar with \(inner)"
        case "loop": result = "loop through \(inner)"
        case "ring": result = "ring through \(inner)"
        case "linked": result = "everything linked to \(inner)"
        case "grow", "shrink": result = "\(inner), \(kind == "grow" ? "grown" : "shrunk") \(steps ?? 1)"
        case "invert": result = "all but \(inner)"
        case "union", "intersect", "subtract":
            let parts = (of ?? []).map(\.summary)
            if parts.count == 1 { return element.map { "\(Self.plural($0)) of \(parts[0])" } ?? parts[0] }
            let joint = kind == "union" ? " + " : kind == "intersect" ? " ∩ " : " − "
            result = parts.count > 3 ? "\(parts.count) selections" : parts.joined(separator: joint)
        default: result = kind
        }
        if let element, !["all", "index", "box", "nearest", "union", "intersect", "subtract"].contains(kind) {
            return "\(Self.plural(element)) of \(result)"
        }
        return result
    }

    /// Element numbers change whenever an earlier edit changes topology, so a selector
    /// that names them is the one form that does not survive such a change.
    var isIndexed: Bool { kind == "index" && indices?.isEmpty == false || (of ?? []).contains(where: \.isIndexed) }
}

extension PolyEdit {
    static let titles: [String: String] = [
        "transform": "Transform", "extrude": "Extrude", "inset": "Inset", "bevel": "Bevel", "loopCut": "Loop cut",
        "edgeSlide": "Edge slide", "subdivideEdges": "Subdivide edges", "bisect": "Bisect", "knife": "Knife",
        "delete": "Delete", "dissolve": "Dissolve", "fill": "Fill", "gridFill": "Grid fill", "bridge": "Bridge",
        "merge": "Merge", "split": "Split", "rip": "Rip", "flip": "Flip normals",
        "recalculateNormals": "Recalculate normals", "triangulate": "Triangulate", "trisToQuads": "Tris to quads",
        "mirror": "Mirror", "array": "Array", "solidify": "Solidify", "subdivide": "Subdivide",
        "sharp": "Mark sharp", "crease": "Crease", "autoSmooth": "Auto smooth", "part": "Assign part",
        "boolean": "Boolean", "decimate": "Decimate", "repair": "Repair", "unwrap": "Unwrap",
        "limitedDissolve": "Limited dissolve", "spin": "Spin", "extrudeAlong": "Extrude along path",
        "extrudeAlongPath": "Extrude along curve",
        "deform": "Deform", "displace": "Displace", "quadRemesh": "Quad remesh", "voxelRemesh": "Voxel remesh",
        "multires": "Multires",
    ].merging(deformerTitles) { first, _ in first }.merging(uvTitles) { old, _ in old }.merging(retopologyTitles) { first, _ in first }

    static let symbols: [String: String] = [
        "transform": "arrow.up.and.down.and.arrow.left.and.right", "extrude": "square.stack.3d.up", "inset": "square.inset.filled",
        "bevel": "square.on.square.dashed", "loopCut": "square.split.2x1", "edgeSlide": "arrow.left.and.right",
        "subdivideEdges": "point.3.connected.trianglepath.dotted", "bisect": "square.split.diagonal", "knife": "scissors",
        "delete": "trash", "dissolve": "square.dashed", "fill": "square.fill", "gridFill": "square.grid.3x3.fill",
        "bridge": "rectangle.connected.to.line.below", "merge": "arrow.triangle.merge", "split": "square.on.square",
        "rip": "bolt.horizontal", "flip": "arrow.up.arrow.down", "recalculateNormals": "arrow.up.forward.circle",
        "triangulate": "triangle", "trisToQuads": "square", "mirror": "arrow.left.and.right.righttriangle.left.righttriangle.right",
        "array": "square.grid.3x1.below.line.grid.1x2", "solidify": "cube", "subdivide": "square.grid.3x3",
        "sharp": "angle", "crease": "line.diagonal", "autoSmooth": "circle.lefthalf.filled", "part": "paintpalette",
        "boolean": "square.on.circle", "decimate": "triangle.inset.filled", "repair": "bandage", "unwrap": "map",
        "limitedDissolve": "square.dashed.inset.filled", "spin": "arrow.triangle.2.circlepath",
        "extrudeAlong": "point.topleft.down.to.point.bottomright.curvepath",
        "extrudeAlongPath": "scribble.variable", "deform": "wave.3.right", "displace": "water.waves",
        "quadRemesh": "square.grid.3x3.square",
        "voxelRemesh": "cube.transparent",
        "multires": "square.3.layers.3d",
    ].merging(deformerSymbols) { first, _ in first }.merging(uvSymbols) { old, _ in old }.merging(retopologySymbols) { first, _ in first }

    var title: String {
        if kind == "sharp", mode == "clear" { return "Clear sharp" }
        if let uvTitle { return uvTitle }
        if kind == "transform" {
            let moved = offset.map { length($0) > 0 } ?? false, turned = rotation.map { length($0) > 0 } ?? false
            let sized = scale.map { $0 != V3(repeating: 1) } ?? false
            if moved, !turned, !sized { return "Move" }
            if turned, !moved, !sized { return "Rotate" }
            if sized, !moved, !turned { return "Scale" }
        }
        return Self.titles[kind] ?? kind
    }

    var symbol: String { Self.symbols[kind] ?? "square.dashed" }

    static func metres(_ x: Float) -> String { String(format: "%.3g m", x) }
    static func degrees(_ x: Float) -> String { String(format: "%.3g°", x * 180 / .pi) }
    static func vector(_ v: V3, _ format: String = "%.3g") -> String {
        [v.x, v.y, v.z].map { String(format: format, $0) }.joined(separator: ", ")
    }

    /// The values that matter for this kind, in a few words.
    var values: String {
        var parts = [String]()
        switch kind {
        case "transform":
            if let offset, length(offset) > 0 { parts.append("by \(Self.vector(offset)) m") }
            if let rotation, length(rotation) > 0 { parts.append("turn \(Self.vector(rotation * (180 / .pi), "%.4g"))°") }
            if let scale, scale != V3(repeating: 1) { parts.append("× \(Self.vector(scale))") }
            if let radius { parts.append("falloff \(Self.metres(radius)) \(falloff ?? "smooth")") }
        case "extrude":
            parts.append(offset.map { "by \(Self.vector($0)) m" } ?? Self.metres(amount ?? 0))
            if mode == "individual" { parts.append("each face") }
        case "inset":
            parts.append(Self.metres(amount ?? 0))
            if let depth, depth != 0 { parts.append("depth \(Self.metres(depth))") }
            if mode == "individual" { parts.append("each face") }
        case "bevel":
            parts.append(Self.metres(amount ?? 0.1))
            parts.append("\(count ?? 1) segment\(count ?? 1 == 1 ? "" : "s")")
            if let profile, profile != 0.5 { parts.append(String(format: "profile %.2g", profile)) }
        case "loopCut":
            parts.append("\(count ?? 1) cut\(count ?? 1 == 1 ? "" : "s")")
            if let amount, amount != 0 { parts.append(String(format: "slide %.2g", amount)) }
        case "edgeSlide": parts.append(String(format: "%.2g", amount ?? 0))
        case "subdivideEdges": parts.append("\(count ?? 1) cut\(count ?? 1 == 1 ? "" : "s")")
        case "bisect", "knife":
            parts.append("plane \(PolySelector.direction(normal ?? V3(0, 1, 0))) at \(PolySelector.point(point ?? .zero))")
            if kind == "bisect", let mode, mode != "split" { parts.append("keep \(mode == "above" ? "front" : "back")") }
            if fill == true { parts.append("capped") }
        case "gridFill": if let count { parts.append("span \(count)") }
        case "bridge": parts.append("\(count ?? 1) row\(count ?? 1 == 1 ? "" : "s")")
        case "merge":
            switch mode ?? "distance" {
            case "center": parts.append("at center")
            case "collapse": parts.append("each group")
            default: parts.append("within \(Self.metres(amount ?? 1e-4))")
            }
        case "recalculateNormals": parts.append(mode == "inside" ? "inside" : "outside")
        case "trisToQuads": parts.append("up to \(Self.degrees(angle ?? 0.7))")
        case "mirror":
            parts.append("across \((axis ?? "x").uppercased())")
            if let point { parts.append("at \(PolySelector.point(point))") }
            if modifier.clip == true { parts.append("clipped") }
        case "array":
            parts.append("\(count ?? 1) copies")
            if mode == "radial" {
                parts.append("around \((axis ?? "y").uppercased())")
                if let sweep = modifier.sweep, abs(abs(sweep) - 2 * .pi) > 1e-4 { parts.append("over \(Self.degrees(sweep))") }
            }
            if let offset, length(offset) > 0 { parts.append("step \(Self.vector(offset)) m") }
            if let rotation, length(rotation) > 0 { parts.append("turn \(Self.vector(rotation * (180 / .pi), "%.4g"))°") }
            if let scale { parts.append("× \(Self.vector(scale)) each") }
        case "solidify":
            parts.append(Self.metres(amount ?? 0.1))
            if let side = modifier.side, side != -1 { parts.append(side == 0 ? "centered" : side == 1 ? "outside" : String(format: "side %.2g", side)) }
            if modifier.even == true { parts.append("even") }
            if modifier.rim == false { parts.append("no rim") }
        case "subdivide": parts.append("\(count ?? 1) level\(count ?? 1 == 1 ? "" : "s")")
        case "crease": parts.append(String(format: "%.2g", amount ?? 0))
        case "autoSmooth": parts.append("past \(Self.degrees(angle ?? 0))")
        case "part": parts.append("part \(part ?? 0)")
        default: parts += Self.uvKinds.contains(kind) ? uvValues : modifierValues
        }
        return parts.joined(separator: " · ")
    }

    /// Kinds that always act on the whole mesh and never read `select`.
    static let whole: Set<String> = ["mirror", "array", "solidify", "subdivide", "boolean", "decimate", "repair", "voxelRemesh", "multires",
                                     "wireframe", "weld", "weightedNormals", "edgeSplit"]

    /// One line for a stack row: values, then what the edit acts on.
    var detail: String {
        let target = Self.whole.contains(kind) ? "" : select.map(\.summary) ?? "whole mesh"
        return [values, target].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Title and values, as an undo step names the edit.
    var label: String { values.isEmpty ? title : "\(title) \(values)" }
}
#endif
