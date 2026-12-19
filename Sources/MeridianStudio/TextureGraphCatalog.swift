#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI

/// Visual grouping for texture graph node kinds in the Add Node menu and node headers.
enum TextureNodeCategory: String, CaseIterable, Identifiable, Sendable {
    case generators = "Generators"
    case patterns = "Patterns"
    case shapes = "Shapes"
    case coordinates = "Coordinates"
    case mathBlend = "Math / Blend"
    case colour = "Colour"
    case filters = "Filters"
    case terrain = "Terrain"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .generators: "waveform.path.ecg"
        case .patterns: "square.grid.3x3"
        case .shapes: "hexagon"
        case .coordinates: "arrow.up.and.down.and.arrow.left.and.right"
        case .mathBlend: "plus.forwardslash.minus"
        case .colour: "paintpalette"
        case .filters: "camera.filters"
        case .terrain: "mountain.2"
        }
    }

    var rgb: (Double, Double, Double) {
        switch self {
        case .generators: (0.24, 0.78, 0.66)
        case .patterns: (0.31, 0.61, 0.96)
        case .shapes: (0.49, 0.49, 0.96)
        case .coordinates: (0.24, 0.72, 0.82)
        case .mathBlend: (0.90, 0.67, 0.25)
        case .colour: (0.90, 0.44, 0.54)
        case .filters: (0.66, 0.45, 0.93)
        case .terrain: (0.56, 0.75, 0.34)
        }
    }

    var color: Color { Color(red: rgb.0, green: rgb.1, blue: rgb.2) }
    var nsColor: NSColor { NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1) }
}

/// Visual wire/socket color role.
enum TextureWireTone: Sendable {
    case scalar, colour, normal, any, mask

    var rgb: (Double, Double, Double) {
        switch self {
        case .scalar: (0.36, 0.84, 0.73)
        case .colour: (0.96, 0.63, 0.36)
        case .normal: (0.52, 0.57, 0.98)
        case .any: (0.72, 0.77, 0.84)
        case .mask: (0.68, 0.82, 0.42)
        }
    }

    var color: Color { Color(red: rgb.0, green: rgb.1, blue: rgb.2) }
    var nsColor: NSColor { NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1) }
}

/// Starter graph templates offered from the editor's New menu.
enum TextureGraphPreset: String, CaseIterable, Identifiable, Sendable {
    case blank = "Blank"
    case stone = "Stone / Noise"
    case brick = "Brick / Tile"
    case wood = "Wood / Stripes"

    var id: String { rawValue }

    var defaultName: String {
        switch self {
        case .blank: "Material"
        case .stone: "Stone"
        case .brick: "Brick"
        case .wood: "Wood"
        }
    }

    func makeGraph() -> TextureGraph {
        switch self {
        case .blank:
            return TextureGraph(
                nodes: [
                    "base": TextureNode("constant", ["value": "#808080"]),
                ],
                outputs: [
                    "color": "base",
                    "roughness": 0.6,
                ],
                width: 512, height: 512, seed: 1
            )
        case .stone:
            return TextureGraph(
                nodes: [
                    "macro": TextureNode("fractal", ["type": "fbm", "basis": "simplex", "scale": 4, "octaves": 5, "seed": 1]),
                    "detail": TextureNode("fractal", ["type": "ridged", "basis": "cellular", "scale": 10, "octaves": 4, "seed": 7]),
                    "blend": TextureNode("mix", ["a": "macro", "b": "detail", "t": 0.28]),
                    "height": TextureNode("remap", ["input": "blend", "to": .list([0.2, 0.85])]),
                    "albedo": TextureNode("ramp", ["input": "blend", "stops": .list([
                        .list([0.0, "#383b3f"]),
                        .list([0.45, "#666b70"]),
                        .list([0.8, "#8c8f8a"]),
                        .list([1.0, "#b0b2ab"]),
                    ])]),
                    "rough": TextureNode("remap", ["input": "macro", "to": .list([0.62, 0.92])]),
                    "ao": TextureNode("occlusion", ["input": "height", "radius": 0.035, "strength": 1.2]),
                    "bump": TextureNode("normal", ["input": "height", "strength": 2.2]),
                ],
                outputs: [
                    "color": "albedo",
                    "normal": "bump",
                    "height": "height",
                    "occlusion": "ao",
                    "roughness": "rough",
                ],
                width: 1024, height: 1024, seed: 3
            )
        case .brick:
            return TextureGraph(
                nodes: [
                    "shape": TextureNode("bricks", ["count": .list([4, 8]), "mortar": 0.07, "output": "bevel"]),
                    "mask": TextureNode("bricks", ["count": .list([4, 8]), "mortar": 0.07, "output": "mask"]),
                    "id": TextureNode("bricks", ["count": .list([4, 8]), "mortar": 0.07, "output": "id"]),
                    "grain": TextureNode("fractal", ["scale": 16, "octaves": 4]),
                    "red": TextureNode("variation", ["input": "#8a3b26", "id": "id", "value": 0.2]),
                    "speckle": TextureNode("remap", ["input": "grain", "to": .list([0.78, 1.15])]),
                    "face": TextureNode("hsv", ["input": "red", "value": "speckle"]),
                    "mortar": TextureNode("ramp", ["input": "grain", "stops": .list([
                        .list([0.0, "#7c766c"]),
                        .list([1.0, "#b3ada0"]),
                    ])]),
                    "albedo": TextureNode("mix", ["a": "mortar", "b": "face", "t": "mask"]),
                    "pits": TextureNode("multiply", ["a": "grain", "b": 0.08]),
                    "height": TextureNode("add", ["a": "shape", "b": "pits"]),
                    "rough": TextureNode("mix", ["a": 0.94, "b": 0.78, "t": "mask"]),
                ],
                outputs: [
                    "color": "albedo",
                    "height": "height",
                    "roughness": "rough",
                ],
                width: 1024, height: 1024, seed: 5
            )
        case .wood:
            return TextureGraph(
                nodes: [
                    "boards": TextureNode("bricks", ["count": .list([1, 6]), "bond": "stack", "mortar": 0.02, "output": "mask"]),
                    "boardId": TextureNode("bricks", ["count": .list([1, 6]), "bond": "stack", "mortar": 0.02, "output": "id"]),
                    "grainLines": TextureNode("rings", ["count": 18, "stretch": 12, "distortion": 0.55]),
                    "turned": TextureNode("rotate", ["input": "grainLines", "angle": 90]),
                    "wobble": TextureNode("fractal", ["scale": .list([8, 2]), "octaves": 3]),
                    "grain": TextureNode("warp", ["input": "turned", "by": "wobble", "amount": 0.03]),
                    "wood": TextureNode("ramp", ["input": "grain", "stops": .list([
                        .list([0.0, "#5e3a1f"]),
                        .list([0.65, "#9c6a3b"]),
                        .list([1.0, "#c28c55"]),
                    ])]),
                    "tone": TextureNode("variation", ["input": "wood", "id": "boardId", "hue": 0.005, "saturation": 0.06, "value": 0.16]),
                    "albedo": TextureNode("mix", ["a": "#291b11", "b": "tone", "t": "boards"]),
                    "lift": TextureNode("multiply", ["a": "grain", "b": 0.06]),
                    "height": TextureNode("mix", ["a": 0.44, "b": "lift", "t": "boards"]),
                    "rough": TextureNode("remap", ["input": "grain", "to": .list([0.48, 0.72])]),
                ],
                outputs: [
                    "color": "albedo",
                    "height": "height",
                    "roughness": "rough",
                ],
                width: 1024, height: 1024, seed: 9
            )
        }
    }
}

/// One catalog entry pairing an engine `TextureNodeSpec` with its Studio category and display label.
struct TextureNodeCatalogEntry: Sendable, Identifiable {
    var id: String { spec.kind }
    let spec: TextureNodeSpec
    let category: TextureNodeCategory
    let displayName: String
    var wireableInputs: [TexturePortSpec] { spec.inputs.filter(\.kind.isWireable) }
}

/// Data-driven catalog backed directly by `TextureGraph.nodeSpecs`.
enum TextureGraphCatalog {
    static let categoryByKind: [String: TextureNodeCategory] = [
        // Generators
        "constant": .generators, "uv": .generators, "gradient": .generators,
        "noise": .generators, "cellular": .generators, "fractal": .generators,
        // Patterns
        "checker": .patterns, "stripes": .patterns, "bricks": .patterns,
        "tiles": .patterns, "weave": .patterns, "rings": .patterns,
        // Shapes
        "hexagons": .shapes, "dots": .shapes, "scratches": .shapes, "cracks": .shapes,
        // Coordinates
        "scale": .coordinates, "rotate": .coordinates, "offset": .coordinates,
        "warp": .coordinates, "mirror": .coordinates, "polar": .coordinates,
        // Math / Blend
        "add": .mathBlend, "subtract": .mathBlend, "multiply": .mathBlend,
        "divide": .mathBlend, "min": .mathBlend, "max": .mathBlend,
        "power": .mathBlend, "abs": .mathBlend, "clamp": .mathBlend,
        "mix": .mathBlend, "step": .mathBlend, "smoothstep": .mathBlend,
        "remap": .mathBlend, "invert": .mathBlend, "threshold": .mathBlend,
        // Colour
        "ramp": .colour, "hsv": .colour, "variation": .colour,
        "channel": .colour, "combine": .colour,
        // Filters
        "blur": .filters, "normal": .filters, "curvature": .filters,
        "occlusion": .filters, "edgeWear": .filters,
        // Terrain
        "slope": .terrain, "erode": .terrain,
    ]

    private static let displayNames: [String: String] = [
        "uv": "UV",
        "hsv": "HSV",
        "edgeWear": "Edge Wear",
        "smoothstep": "Smoothstep",
        "abs": "Abs",
        "min": "Min",
        "max": "Max",
    ]

    static let entries: [TextureNodeCatalogEntry] = TextureGraph.nodeSpecs.map { spec in
        let category = categoryByKind[spec.kind] ?? .mathBlend
        let title = displayNames[spec.kind] ?? prettyTitle(spec.kind)
        return TextureNodeCatalogEntry(spec: spec, category: category, displayName: title)
    }

    static let byKind: [String: TextureNodeCatalogEntry] = Dictionary(uniqueKeysWithValues: entries.map { ($0.spec.kind, $0) })

    static func entry(for kind: String) -> TextureNodeCatalogEntry? { byKind[kind] }

    static func sections(matching query: String) -> [(category: TextureNodeCategory, entries: [TextureNodeCatalogEntry])] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return TextureNodeCategory.allCases.compactMap { category in
            let matches = entries.filter { entry in
                guard entry.category == category else { return false }
                guard !trimmed.isEmpty else { return true }
                return entry.displayName.lowercased().contains(trimmed)
                    || entry.spec.kind.lowercased().contains(trimmed)
                    || entry.spec.summary.lowercased().contains(trimmed)
                    || category.rawValue.lowercased().contains(trimmed)
            }
            return matches.isEmpty ? nil : (category, matches)
        }
    }

    /// Creates a new valid `TextureNode` populated with sensible defaults for all required inputs.
    static func makeDefaultNode(kind: String) -> TextureNode {
        guard let spec = byKind[kind]?.spec else { return TextureNode(kind) }
        var inputs = [String: TextureValue]()
        for port in spec.inputs {
            switch port.kind {
            case .field(nil): inputs[port.name] = .number(0.5)
            case .scalarField(nil): inputs[port.name] = .number(0.5)
            case .colourField: inputs[port.name] = .text("#808080")
            case .stops:
                inputs[port.name] = .list([
                    .list([0.0, "#242424"]),
                    .list([1.0, "#e6e6e6"]),
                ])
            default: break
            }
        }
        return TextureNode(kind, inputs)
    }

    /// Value assigned when disconnecting or deleting a wire feeding `port`.
    /// Returning `nil` removes the key so the engine uses its built-in default.
    static func disconnectedValue(for port: TexturePortSpec) -> TextureValue? {
        switch port.kind {
        case .field(let fallback): fallback == nil ? .number(0.5) : nil
        case .scalarField(let fallback): fallback == nil ? .number(0.5) : nil
        case .colourField: .text("#808080")
        default: nil
        }
    }

    static func wireTone(forOutput kind: String, isColour: Bool?) -> TextureWireTone {
        if kind == "normal" { return .normal }
        if let isColour { return isColour ? .colour : .scalar }
        guard let spec = byKind[kind]?.spec else { return .any }
        switch spec.result {
        case .scalar: return .scalar
        case .colour: return .colour
        case .input, .widest: return .any
        }
    }

    static func wireTone(forInput port: TexturePortKind) -> TextureWireTone {
        switch port {
        case .scalarField: .scalar
        case .colourField: .colour
        case .field: .any
        default: .any
        }
    }

    static func wireTone(forGraphOutput map: String) -> TextureWireTone {
        switch map {
        case "color", "emission": .colour
        case "normal": .normal
        case "flow", "deposition", "slope": .mask
        default: .scalar
        }
    }

    static func prettyTitle(_ identifier: String) -> String {
        guard !identifier.isEmpty else { return identifier }
        var out = ""
        for ch in identifier {
            if ch.isUppercase, !out.isEmpty { out.append(" ") }
            out.append(out.isEmpty ? ch.uppercased() : String(ch))
        }
        return out
    }

    /// Returns the referenced node name when a wireable input holds a non-hex string.
    static func referenceName(in value: TextureValue?) -> String? {
        guard case .text(let text)? = value, !text.hasPrefix("#") else { return nil }
        return text
    }

    /// Format a compact summary for an unwired value badge drawn inside a node card.
    static func compactBadge(for value: TextureValue?, port: TexturePortSpec) -> String? {
        if let value {
            switch value {
            case .number(let x): return formatNumber(x)
            case .flag(let b): return b ? "true" : "false"
            case .text(let s): return s
            case .list(let items):
                if items.count == 3, value.linearRGB != nil { return hex(fromLinear: value.linearRGB!) }
                if items.count == 2, case .number(let a) = items[0], case .number(let b) = items[1] {
                    return "\(formatNumber(a)), \(formatNumber(b))"
                }
                return "[\(items.count)]"
            }
        }
        switch port.kind {
        case .field(let def?): return compactBadge(for: def, port: port)
        case .scalarField(let def?): return formatNumber(Double(def))
        default: return nil
        }
    }

    static func formatNumber(_ value: Double) -> String {
        if abs(value) >= 100 || value == value.rounded() {
            return String(format: "%.0f", value)
        }
        if abs(value) < 0.01 && value != 0 {
            return String(format: "%.4f", value)
        }
        let s = String(format: "%.2f", value)
        if s.hasSuffix("0") { return String(s.dropLast()) }
        return s
    }

    static func linearToSRGB(_ c: Float) -> Double {
        let clamped = Double(max(0, min(1, c)))
        return clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
    }

    static func sRGBToLinear(_ c: Double) -> Float {
        let clamped = max(0, min(1, c))
        return Float(clamped <= 0.04045 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4))
    }

    static func hex(fromLinear rgb: SIMD3<Float>) -> String {
        let r = Int((linearToSRGB(rgb.x) * 255).rounded())
        let g = Int((linearToSRGB(rgb.y) * 255).rounded())
        let b = Int((linearToSRGB(rgb.z) * 255).rounded())
        return String(format: "#%02x%02x%02x", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }

    static func swiftUIColor(from value: TextureValue?, fallback: SIMD3<Float> = SIMD3(0.5, 0.5, 0.5)) -> Color {
        let rgb = value?.linearRGB ?? fallback
        return Color(.sRGBLinear, red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
    }

    static func nsColor(from value: TextureValue?) -> NSColor? {
        guard let rgb = value?.linearRGB else { return nil }
        return NSColor(srgbRed: linearToSRGB(rgb.x), green: linearToSRGB(rgb.y), blue: linearToSRGB(rgb.z), alpha: 1)
    }

    /// Extract ramp stops from a `TextureValue`, falling back to a default black-to-white ramp.
    static func parseStops(_ value: TextureValue?) -> [(position: Double, hex: String)] {
        guard case .list(let items)? = value, !items.isEmpty else {
            return [(0.0, "#242424"), (1.0, "#e6e6e6")]
        }
        var result = [(Double, String)]()
        for item in items {
            guard case .list(let pair) = item, pair.count == 2,
                  case .number(let pos) = pair[0],
                  let rgb = pair[1].linearRGB else { continue }
            result.append((max(0, min(1, pos)), hex(fromLinear: rgb)))
        }
        return result.isEmpty ? [(0.0, "#242424"), (1.0, "#e6e6e6")] : result.sorted { $0.0 < $1.0 }
    }

    static func encodeStops(_ stops: [(position: Double, hex: String)]) -> TextureValue {
        let sorted = stops.sorted { $0.position < $1.position }
        return .list(sorted.map { .list([.number(($0.position * 1000).rounded() / 1000), .text($0.hex)]) })
    }
}
#endif
