#if os(macOS)
import Foundation
import Meridian

/// Words, symbols and adjustable values of the texture layout kinds, for the stack, the
/// history and the adjust panel. Setters clamp to what the core accepts.
extension PolyEdit {
    static let uvTitles: [String: String] = [
        "seam": "Mark seam", "uvProject": "Project UVs", "uvUnwrap": "Unwrap UVs", "uvRelax": "Relax UVs",
        "uvTransform": "Transform UVs", "uvAlign": "Align UVs", "uvStraighten": "Straighten UVs", "uvStitch": "Stitch UVs",
        "uvSplit": "Split UVs", "uvWeld": "Weld UVs", "uvPack": "Pack UVs", "uvDensity": "Texel density",
    ]

    static let uvSymbols: [String: String] = [
        "seam": "scissors.badge.ellipsis", "uvProject": "camera.viewfinder", "uvUnwrap": "map", "uvRelax": "wind",
        "uvTransform": "arrow.up.and.down.and.arrow.left.and.right", "uvAlign": "align.horizontal.left", "uvStraighten": "square.grid.2x2",
        "uvStitch": "link", "uvSplit": "rectangle.split.2x1", "uvWeld": "arrow.triangle.merge", "uvPack": "square.grid.3x3.square",
        "uvDensity": "checkerboard.rectangle",
    ]

    /// The title of a texture layout entry, which for seams depends on the mode.
    var uvTitle: String? {
        guard kind == "seam" else { return nil }
        switch mode ?? "mark" {
        case "clear": return "Clear seam"
        case "islands": return "Seams from islands"
        case "sharp": return "Seams from sharp"
        default: return "Mark seam"
        }
    }

    /// One coordinate of a texture-space pair, nil at its default.
    private static func uvNumber(_ label: String, _ path: WritableKeyPath<PolyEdit, V2?>, _ axis: Int, default fallback: V2,
                                 in range: ClosedRange<Double> = -1e6...1e6, nonZero: Bool = false) -> Field {
        Field(id: label, control: .number({ Double(($0[keyPath: path] ?? fallback)[axis]) }, { edit, value in
            var v = edit[keyPath: path] ?? fallback
            var x = min(range.upperBound, max(range.lowerBound, value))
            if nonZero, abs(x) < 1e-4 { x = x < 0 ? -1e-4 : 1e-4 }
            v[axis] = Float(x)
            edit[keyPath: path] = v == fallback ? nil : v
        }))
    }

    private static func uvChoice(_ label: String, _ options: [String], default fallback: String,
                                 _ path: WritableKeyPath<PolyEdit, String?>) -> Field {
        Field(id: label, control: .choice(options, { $0[keyPath: path] ?? fallback }, { $0[keyPath: path] = $1 == fallback ? nil : $1 }))
    }

    /// The margin in texels, kept within a quarter of the texture width.
    private static var uvMargin: Field {
        Field(id: "Margin · texels", control: .integer(0...4096, { $0.modifier.margin ?? 4 }, {
            $0.modifier.margin = min(($0.modifier.resolution ?? 1024) / 4, max(0, $1))
        }))
    }

    private static var uvResolution: Field {
        Field(id: "Texture width · texels", control: .integer(16...16384, { $0.modifier.resolution ?? 1024 }, {
            let width = min(16384, max(16, $1))
            $0.modifier.resolution = width == 1024 ? nil : width
            if let margin = $0.modifier.margin, margin > width / 4 { $0.modifier.margin = width / 4 }
        }))
    }

    /// The values a texture layout kind reads, in the order the panels show them.
    var uvFields: [PolyEditField] {
        switch kind {
        case "seam": return [Self.mode("Edges", PolyEdit.uvModes["seam"]!)]
        case "uvProject":
            var all = [Self.mode("Projection", PolyEdit.uvModes["uvProject"]!), Self.flag("Fit the unit square", \.uv.fit, default: true)]
            switch mode ?? "planar" {
            case "planar": all.append(Self.vector("Looking along −", \.normal, default: V3(0, 0, 1)))
            case "cylinder", "sphere": all.append(Self.uvChoice("Axis", Self.axes, default: "y", \.axis))
            default: break
            }
            return all
        case "uvUnwrap":
            return [Field(id: "Cut", control: .choice(["auto", "seams", "charts", "organic"], { $0.mode ?? "auto" }, { $0.mode = $1 == "auto" ? nil : $1 })),
                    Self.whole("Relax rounds", \.count, 0...1000, default: 0), Self.uvMargin]
        case "uvRelax": return [Self.whole("Rounds", \.count, 1...1000, default: 20)]
        case "uvTransform":
            return [Self.uvNumber("Move u", \.uv.uvOffset, 0, default: .zero), Self.uvNumber("Move v", \.uv.uvOffset, 1, default: .zero),
                    Self.number("Turn · °", \.uv.uvRotation, in: -1440...1440, scale: Self.degrees),
                    Self.uvNumber("Scale u", \.uv.uvScale, 0, default: V2(1, 1), in: -1e4...1e4, nonZero: true),
                    Self.uvNumber("Scale v", \.uv.uvScale, 1, default: V2(1, 1), in: -1e4...1e4, nonZero: true),
                    Self.uvChoice("About", PolyEdit.uvModes["uvTransform"]!, default: "selection", \.mode)]
        case "uvAlign": return [Self.uvChoice("Line", ["auto", "u", "v"], default: "auto", \.mode)]
        case "uvStitch": return [Self.uvChoice("Close by", PolyEdit.uvModes["uvStitch"]!, default: "island", \.mode)]
        case "uvWeld": return [Self.uvChoice("Join", PolyEdit.uvModes["uvWeld"]!, default: "vertices", \.mode)]
        case "uvSplit":
            return [Self.uvNumber("Move u", \.uv.uvOffset, 0, default: .zero), Self.uvNumber("Move v", \.uv.uvOffset, 1, default: .zero)]
        case "uvPack":
            return [Self.uvChoice("Sizes", PolyEdit.uvModes["uvPack"]!, default: "equal", \.mode),
                    Self.uvChoice("Turn", ["right", "none", "any"], default: "right", \.uv.rotate), Self.uvMargin,
                    Self.uvResolution, Field(id: "Tiles", control: .integer(1...100, { $0.uv.tiles ?? 1 }, { $0.uv.tiles = $1 <= 1 ? nil : min(100, $1) }))]
        case "uvDensity":
            return [Self.number("Texels per meter", \.amount, default: 512, in: 0.001...1e6), Self.uvResolution]
        default: return []
        }
    }

    /// The values that matter for a texture layout kind, in a few words.
    var uvValues: [String] {
        var parts = [String]()
        switch kind {
        case "uvProject": parts.append(mode ?? "planar")
        case "uvUnwrap":
            if let mode { parts.append("by \(mode)") }
            if let count, count > 0 { parts.append("relax \(count)") }
        case "uvRelax": parts.append("\(count ?? 20) rounds")
        case "uvTransform":
            if let offset = uv.uvOffset { parts.append(String(format: "by %.3g, %.3g", offset.x, offset.y)) }
            if let turn = uv.uvRotation, turn != 0 { parts.append(String(format: "turn %.3g°", turn * 180 / .pi)) }
            if let scale = uv.uvScale { parts.append(String(format: "× %.3g, %.3g", scale.x, scale.y)) }
            if mode == "islands" { parts.append("each island") }
        case "uvAlign": parts.append(mode.map { "on \($0)" } ?? "auto")
        case "uvStitch", "uvWeld": if let mode { parts.append(mode) }
        case "uvPack":
            parts.append(mode == "keep" ? "keep sizes" : "equal density")
            if let rotate = uv.rotate { parts.append("turn \(rotate)") }
            parts.append("margin \(modifier.margin ?? 4)")
            if let tiles = uv.tiles, tiles > 1 { parts.append("\(tiles) tiles") }
        case "uvDensity": parts.append(String(format: "%.4g texels/m", amount ?? 0))
        default: break
        }
        return parts
    }
}

extension MeshTool {
    /// Seams and layout steps in the edit-mode tool list; the UV panel has the same and more.
    static let uvTools: [MeshTool] = [
        MeshTool("seam", "Mark seam", in: .uv) { $0.uvSeams("mark") },
        MeshTool("seamClear", "Clear seam", symbol: "eraser", in: .uv) { $0.uvSeams("clear") },
        MeshTool("seamSharp", "Seams from sharp", symbol: "angle", in: .uv) { $0.uvSeams("sharp") },
        MeshTool("uvUnwrap", "Unwrap UVs", in: .uv) { $0.uvUnwrap() },
        MeshTool("uvUnwrapOrganic", "Unwrap organic", symbol: "map.fill", in: .uv) { $0.uvUnwrap(mode: "organic") },
        MeshTool("uvPack", "Pack UVs", in: .uv) { $0.uvPack() },
        MeshTool("uvRelax", "Relax UVs", in: .uv) { $0.uvRelax() },
        MeshTool("uvProject", "Project from view", in: .uv) { $0.uvProjectFromView() },
        MeshTool("uvStraighten", "Straighten UVs", in: .uv) { $0.uvStraighten() },
        MeshTool("uvStitch", "Stitch UVs", in: .uv) { $0.uvStitch() },
        MeshTool("uvAlign", "Align UVs", in: .uv) { $0.uvAlign("auto") },
        MeshTool("uvWeld", "Weld UVs", in: .uv) { $0.uvWeld() },
        MeshTool("uvSplit", "Split UVs", in: .uv) { $0.uvSplit() },
        MeshTool("uvTransform", "Turn UVs 90°", symbol: "rotate.right", in: .uv) { editor in
            editor.runUVEdit("uvTransform", whole: true) { edit, _ in
                edit.mode = "islands"
                edit.uv.uvRotation = .pi / 2
            }
        },
        MeshTool("uvDensity", "Even texel density", in: .uv) { $0.uvEvenDensity() },
    ]
}
#endif
