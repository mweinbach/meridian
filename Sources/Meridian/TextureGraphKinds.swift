import Foundation

/// Every node kind, its inputs with their defaults, and what it gives.
/// Validation, evaluation and the agent schema all read this one table.
enum TextureKind: String, CaseIterable, Sendable {
    case constant, uv, gradient, noise, cellular, fractal
    case checker, stripes, bricks, tiles, hexagons, dots, weave, rings, scratches, cracks
    case add, subtract, multiply, divide, min, max, power, abs, clamp, mix, step, smoothstep, remap, invert, threshold
    case ramp, hsv, variation, channel, combine
    case scale, rotate, offset, warp, mirror, polar
    case blur, slope, normal, curvature, occlusion, edgeWear, erode

    /// Kinds that read their input's neighbours, so the input is evaluated
    /// into a whole wrapped image first.
    var isFilter: Bool { [.blur, .slope, .normal, .curvature, .occlusion, .erode].contains(self) }
    var isDomain: Bool { [.scale, .rotate, .offset, .warp, .mirror, .polar].contains(self) }

    enum Result { case scalar, colour, input, widest }
    var result: Result {
        switch self {
        case .constant, .add, .subtract, .multiply, .divide, .min, .max, .power, .abs, .clamp, .mix,
             .step, .smoothstep, .remap, .invert, .threshold: .widest
        case .ramp, .hsv, .variation, .combine, .normal, .erode: .colour
        case .scale, .rotate, .offset, .warp, .mirror, .polar, .blur: .input
        default: .scalar
        }
    }
}

/// How an input may be written.
enum TextureInput: Sendable {
    /// A number, a colour or a node name. Nil default means required.
    case field(TextureValue?)
    /// A number or a scalar node.
    case scalarField(Float?)
    /// A colour or a colour node.
    case colourField
    /// A constant number in a range.
    case number(Float, ClosedRange<Float>)
    /// A constant whole number in a range.
    case whole(Int, ClosedRange<Int>)
    /// A number or [a,b] pair of constants in a range.
    case pair(SIMD2<Float>, ClosedRange<Float>, whole: Bool)
    /// One of a list of words; the first is the default.
    case choice([String])
    /// Ramp stops: [[position, colour], ...] with colour as [r,g,b] or "#rrggbb".
    case stops
}

struct TextureInputSpec: Sendable {
    let name: String
    let input: TextureInput
    let note: String
}

struct TextureKindSpec: Sendable {
    let summary: String
    let inputs: [TextureInputSpec]
}

extension TextureKind {
    private static func i(_ name: String, _ input: TextureInput, _ note: String = "") -> TextureInputSpec {
        TextureInputSpec(name: name, input: input, note: note)
    }

    var spec: TextureKindSpec { Self.specs[self]! }

    static let specs: [TextureKind: TextureKindSpec] = {
        let seed = i("seed", .whole(0, 0...65535), "mixed with the graph seed; equal seeds give equal layouts")
        let tilesOut = i("output", .choice(["mask", "id", "edge", "bevel"]),
                         "mask 1 on a tile 0 in the gap, id random 0..1 per tile, edge distance to the gap in tile heights, bevel 0..1 ramp")
        let bevel = i("bevel", .number(0.1, 0...1), "bevel width as a fraction of a tile")
        let a = i("a", .field(0)), b = i("b", .field(0))
        let input = i("input", .field(nil))
        func binary(_ text: String, _ bDefault: TextureValue = 0) -> TextureKindSpec {
            TextureKindSpec(summary: text, inputs: [a, i("b", .field(bDefault))])
        }
        return [
            .constant: .init(summary: "a fixed number or colour", inputs: [i("value", .field(0))]),
            .uv: .init(summary: "the u or v coordinate 0..1 (does not tile)", inputs: [i("axis", .choice(["u", "v"]))]),
            .gradient: .init(summary: "linear (mirrored so it tiles), radial (wrapped distance) or angular (does not tile)", inputs: [
                i("shape", .choice(["linear", "radial", "angular"])), i("axis", .choice(["u", "v"]), "linear direction"),
                i("center", .pair(SIMD2(0.5, 0.5), -4...4, whole: false)), i("radius", .number(0.5, 0.001...4), "radial reach")]),
            .noise: .init(summary: "smooth noise 0..1", inputs: [
                i("type", .choice(["perlin", "value", "simplex"])),
                i("scale", .pair(SIMD2(8, 8), 1...4096, whole: true), "cells per tile, a whole number or [u,v]"), seed]),
            .cellular: .init(summary: "Worley cells", inputs: [
                i("output", .choice(["f1", "f2", "f2-f1", "id", "edge"]), "distances are in cell widths, id random 0..1, edge distance to the cell border"),
                i("scale", .pair(SIMD2(8, 8), 1...4096, whole: true)), i("jitter", .number(1, 0...1)), seed]),
            .fractal: .init(summary: "octaves of noise summed, 0..1", inputs: [
                i("type", .choice(["fbm", "ridged", "turbulence"])), i("basis", .choice(["perlin", "value", "simplex", "cellular"])),
                i("scale", .pair(SIMD2(4, 4), 1...4096, whole: true)), i("octaves", .whole(5, 1...12)),
                i("lacunarity", .number(2, 1...4), "scale step per octave, rounded so it still tiles"),
                i("gain", .number(0.5, 0...1), "amplitude step per octave"), seed]),
            .checker: .init(summary: "alternating 0 and 1 squares", inputs: [i("count", .pair(SIMD2(8, 8), 2...4096, whole: true), "even squares per tile")]),
            .stripes: .init(summary: "1 on a stripe, 0 between", inputs: [
                i("count", .whole(8, 1...4096)), i("axis", .choice(["u", "v"]), "stripes run across this axis"),
                i("width", .number(0.5, 0...1), "stripe fraction of each period"), i("slant", .whole(0, -64...64), "whole-number lean so it tiles"),
                i("softness", .number(0, 0...1))]),
            .bricks: .init(summary: "brick courses with mortar", inputs: [
                i("count", .pair(SIMD2(4, 8), 1...1024, whole: true), "[columns, rows]"),
                i("bond", .choice(["running", "stack", "third"]), "row shift: half, none, a third"),
                i("mortar", .number(0.06, 0...0.9), "gap as a fraction of brick height"), bevel, tilesOut]),
            .tiles: .init(summary: "a grid of rounded tiles with grout", inputs: [
                i("count", .pair(SIMD2(4, 4), 1...1024, whole: true)), i("gap", .number(0.04, 0...0.9), "grout as a fraction of a tile"),
                i("round", .number(0.1, 0...0.5), "corner radius as a fraction of a tile"), bevel, tilesOut]),
            .hexagons: .init(summary: "hexagonal cells, rows stretched slightly so they tile", inputs: [
                i("count", .whole(8, 1...1024), "hexagons across"), i("gap", .number(0.06, 0...0.9)), bevel, tilesOut]),
            .dots: .init(summary: "one round dot per cell", inputs: [
                i("count", .pair(SIMD2(8, 8), 1...2048, whole: true)), i("radius", .number(0.3, 0.001...0.7), "fraction of a cell"),
                i("jitter", .number(0, 0...1)), i("sizeVariation", .number(0, 0...1)),
                i("output", .choice(["mask", "dome", "id"]), "dome is a rounded height 0..1"), seed]),
            .weave: .init(summary: "woven threads; height 0..1", inputs: [
                i("count", .whole(16, 2...2048), "threads per tile, a multiple of 4 for twill"), i("pattern", .choice(["plain", "twill"])),
                i("width", .number(0.8, 0.1...1), "thread width as a fraction of its spacing"),
                i("output", .choice(["height", "mask", "weft"]), "weft is 1 where the crosswise thread is on top")]),
            .rings: .init(summary: "wood growth rings around a wrapped centre, 0..1", inputs: [
                i("count", .number(12, 1...512), "rings per tile"), i("center", .pair(SIMD2(0.5, -0.25), -4...4, whole: false)),
                i("stretch", .number(4, 1...64), "elongation along v"), i("distortion", .number(0.3, 0...4), "noise in ring widths"),
                i("sharpness", .number(0.7, 0...1), "how abruptly late wood ends"), seed]),
            .scratches: .init(summary: "thin random line scratches, 1 on a scratch", inputs: [
                i("count", .whole(60, 1...20000), "scratches per tile"), i("length", .number(0.12, 0.001...0.5)),
                i("width", .number(0.0015, 0.00001...0.05)), i("angle", .number(0, -360...360), "main direction in degrees"),
                i("spread", .number(180, 0...180), "random turn either side in degrees"), seed]),
            .cracks: .init(summary: "branching cracks along warped cell borders, 1 in a crack", inputs: [
                i("scale", .pair(SIMD2(6, 6), 1...1024, whole: true)), i("width", .number(0.004, 0.00001...0.1), "in UV"),
                i("distortion", .number(0.25, 0...1)), i("jitter", .number(1, 0...1)), seed]),
            .add: binary("a + b"), .subtract: binary("a - b"), .multiply: binary("a × b", 1),
            .divide: binary("a ÷ b (0 where b is 0)", 1), .min: binary("smaller of a and b"), .max: binary("larger of a and b"),
            .power: binary("a raised to b (a clamped at 0)", 1),
            .abs: .init(summary: "absolute value", inputs: [input]),
            .clamp: .init(summary: "limit to min..max", inputs: [input, i("min", .field(0)), i("max", .field(1))]),
            .mix: .init(summary: "a + (b - a) × t", inputs: [a, b, i("t", .field(0.5))]),
            .step: .init(summary: "0 below edge, 1 at or above", inputs: [input, i("edge", .field(0.5))]),
            .smoothstep: .init(summary: "smooth 0 to 1 between low and high", inputs: [input, i("low", .field(0)), i("high", .field(1))]),
            .remap: .init(summary: "map from [low, high] to [low, high]", inputs: [
                input, i("from", .pair(SIMD2(0, 1), -1e6...1e6, whole: false)), i("to", .pair(SIMD2(0, 1), -1e6...1e6, whole: false)),
                i("clamp", .choice(["false", "true"]))]),
            .invert: .init(summary: "1 - input", inputs: [input]),
            .threshold: .init(summary: "1 above level, 0 below, softened", inputs: [input, i("level", .field(0.5)), i("softness", .number(0, 0...1))]),
            .ramp: .init(summary: "colour from a scalar 0..1 through stops", inputs: [
                i("input", .scalarField(nil)), i("stops", .stops, "[[0, \"#202020\"], [1, [0.8,0.7,0.6]]]")]),
            .hsv: .init(summary: "shift hue (turns), scale saturation and value", inputs: [
                i("input", .colourField), i("hue", .scalarField(0)), i("saturation", .scalarField(1)), i("value", .scalarField(1))]),
            .variation: .init(summary: "random colour change per id, e.g. a bricks id", inputs: [
                i("input", .colourField), i("id", .scalarField(nil)), i("hue", .number(0.02, 0...0.5), "± turns"),
                i("saturation", .number(0.1, 0...1), "± fraction"), i("value", .number(0.15, 0...1), "± fraction"), seed]),
            .channel: .init(summary: "one channel of a colour as a scalar", inputs: [
                i("input", .colourField), i("channel", .choice(["luminance", "r", "g", "b"]))]),
            .combine: .init(summary: "a colour from three scalars", inputs: [i("r", .scalarField(0)), i("g", .scalarField(0)), i("b", .scalarField(0))]),
            .scale: .init(summary: "repeat the input; whole numbers keep it tiling", inputs: [input, i("by", .pair(SIMD2(2, 2), 0.001...4096, whole: false))]),
            .rotate: .init(summary: "turn the input; multiples of 90 keep it tiling", inputs: [
                input, i("angle", .number(90, -360...360), "degrees"), i("center", .pair(SIMD2(0.5, 0.5), -4...4, whole: false))]),
            .offset: .init(summary: "shift the input in UV", inputs: [input, i("by", .pair(SIMD2(0.5, 0.5), -64...64, whole: false))]),
            .warp: .init(summary: "move the input's lookup by another node", inputs: [
                input, i("by", .field(nil), "scalar or colour node; 0.5 means no move"), i("amount", .number(0.05, 0...2), "largest move in UV")]),
            .mirror: .init(summary: "reflect the input about the tile's middle", inputs: [input, i("axis", .choice(["u", "v", "both"]))]),
            .polar: .init(summary: "read the input in polar coordinates: u is angle, v is twice the radius (does not tile)", inputs: [
                input, i("center", .pair(SIMD2(0.5, 0.5), -4...4, whole: false))]),
            .blur: .init(summary: "soften the input", inputs: [input, i("radius", .number(0.004, 0...0.1), "in UV")]),
            .slope: .init(summary: "steepness of a height, 0 flat", inputs: [i("input", .scalarField(nil)), i("scale", .number(0.05, 0...100))]),
            .normal: .init(summary: "tangent-space normal colour from a height", inputs: [i("input", .scalarField(nil)), i("strength", .number(1, 0...64))]),
            .curvature: .init(summary: "0.5 flat, above on ridges and edges, below in creases", inputs: [
                i("input", .scalarField(nil)), i("radius", .number(0.002, 0...0.05), "in UV"), i("strength", .number(1, 0...1000))]),
            .occlusion: .init(summary: "ambient occlusion of a height, 1 open", inputs: [
                i("input", .scalarField(nil)), i("radius", .number(0.03, 0.0005...0.25), "in UV"),
                i("depth", .number(0.05, 0...10), "tile widths per height unit"), i("strength", .number(1, 0...4))]),
            .edgeWear: .init(summary: "1 on worn convex edges from a curvature", inputs: [
                i("input", .scalarField(nil), "a curvature node"), i("amount", .number(0.5, 0...1)),
                i("breakup", .scalarField(0.5), "a noise to break the wear up"), i("contrast", .number(6, 0.1...100))]),
            .erode: .init(summary: "hydraulic and thermal erosion of a height (does not tile; water drains off the edges). Gives a colour: r the eroded height, g flow 0..1 (log of the water through each texel), b deposition 0..1 (sediment laid down, 1 for the heaviest hundredth); pick them with channel nodes", inputs: [
                i("input", .scalarField(nil), "the height to erode, 0..1"), i("iterations", .whole(40, 1...500), "rounds of rain, carving and slumping"),
                i("strength", .number(1, 0...10), "how fast water carves"), i("deposition", .number(0.5, 0...1), "share of excess sediment laid down each texel"),
                i("talus", .number(35, 0...89), "degrees; steeper slopes slump"), i("thermal", .number(0.5, 0...1), "how fast steep slopes slump"),
                i("relief", .number(0.25, 0.001...4), "height of 1 in tile widths, for slopes"),
                i("focus", .number(1, 1...16), "how strongly water gathers into the steepest way down: 1 shares it among the lower neighbours by slope, 4 to 8 gathers it into channels that cut gullies")])
        ]
    }()
}

extension TextureGraph {
    /// One line per node kind: what it gives and each input with its default.
    public static var reference: String {
        func shown(_ value: TextureValue) -> String {
            switch value {
            case .number(let x): return x == x.rounded() ? String(Int(x)) : String(x)
            default: return value.written
            }
        }
        func number(_ x: Float) -> String { x == x.rounded() && abs(x) < 1e6 ? String(Int(x)) : String(x) }
        return TextureKind.allCases.map { kind in
            let inputs = kind.spec.inputs.map { input -> String in
                var text = input.name
                switch input.input {
                case .field(let fallback): text += fallback.map { " " + shown($0) } ?? " (required)"
                case .scalarField(let fallback): text += fallback.map { " " + number($0) } ?? " (required)"
                case .colourField: text += " (required colour)"
                case .number(let x, _): text += " " + number(x)
                case .whole(let n, _): text += " \(n)"
                case .pair(let p, _, _): text += p.x == p.y ? " " + number(p.x) : " [\(number(p.x)),\(number(p.y))]"
                case .choice(let words): text += " " + words.joined(separator: "|")
                case .stops: text += " (required)"
                }
                return input.note.isEmpty ? text : text + " (" + input.note + ")"
            }
            return "\(kind.rawValue): \(kind.spec.summary)" + (inputs.isEmpty ? "" : ". " + inputs.joined(separator: "; "))
        }.joined(separator: "\n")
    }
}

extension TextureGraph {
    /// Every node kind name.
    public static var kinds: [String] { TextureKind.allCases.map(\.rawValue) }
}
