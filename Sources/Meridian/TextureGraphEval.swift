import Foundation

/// Values of one node across a span: one channel, or three for a colour.
struct TextureLane {
    var r: [Float], g: [Float] = [], b: [Float] = []
    var colour: Bool { !g.isEmpty }

    @inline(__always) func channel(_ c: Int) -> [Float] { c == 0 || g.isEmpty ? r : (c == 1 ? g : b) }
}

/// Where a span is looked up: per-texel UV, the size of one texel in that
/// UV, and the image row when the coordinates are untouched texel centres.
struct TextureSpot {
    var u: [Float], v: [Float]
    var footprint: Float
    var row: Int?
    var key: Int
}

/// Evaluates nodes over one image row. Results are cached per node and per
/// coordinate frame, so a node shared by several others runs once.
final class TextureSpanEvaluator {
    let program: TextureProgram
    let planes: [Int: TexturePlane]
    private var cache: [Int: TextureLane] = [:]
    private var frames: [String: Int] = ["": 0]

    init(program: TextureProgram, planes: [Int: TexturePlane]) {
        self.program = program
        self.planes = planes
    }

    func row(_ y: Int) -> TextureSpot {
        cache.removeAll(keepingCapacity: true)
        let w = program.width, iw = 1 / Float(w), v = (Float(y) + 0.5) / Float(program.height)
        return TextureSpot(u: (0..<w).map { (Float($0) + 0.5) * iw }, v: [Float](repeating: v, count: w),
                           footprint: max(iw, 1 / Float(program.height)), row: y, key: 0)
    }

    /// A new frame derived from `spot` by a domain node, with a stable key.
    func frame(_ spot: TextureSpot, by node: Int, variant: Int = 0, u: [Float], v: [Float], footprint: Float) -> TextureSpot {
        let name = "\(spot.key)/\(node)/\(variant)"
        let key = frames[name] ?? frames.count
        frames[name] = key
        return TextureSpot(u: u, v: v, footprint: footprint, row: nil, key: key)
    }

    func value(_ arg: TextureProgram.Arg, _ spot: TextureSpot) -> TextureLane {
        let n = spot.u.count
        switch arg {
        case .node(let i): return evaluate(i, spot)
        case .colour(let c):
            return TextureLane(r: .init(repeating: c.x, count: n), g: .init(repeating: c.y, count: n), b: .init(repeating: c.z, count: n))
        case .scalar(let x), .number(let x): return TextureLane(r: .init(repeating: x, count: n))
        default: return TextureLane(r: .init(repeating: 0, count: n))
        }
    }

    func evaluate(_ index: Int, _ spot: TextureSpot) -> TextureLane {
        let key = spot.key * program.nodes.count + index
        if let hit = cache[key] { return hit }
        let node = program.nodes[index]
        let result: TextureLane
        if let plane = planes[index] {
            result = plane.lane(spot)
        } else if node.kind.isDomain {
            result = domain(index, node, spot)
        } else {
            result = compute(node, spot)
        }
        cache[key] = result
        return result
    }

    private func compute(_ node: TextureProgram.Node, _ spot: TextureSpot) -> TextureLane {
        func arg(_ name: String) -> TextureProgram.Arg { program.arg(node, name) }
        func lane(_ name: String) -> TextureLane { value(arg(name), spot) }
        switch node.kind {
        case .constant: return lane("value")
        case .add: return zip2(node, lane("a"), lane("b"), +)
        case .subtract: return zip2(node, lane("a"), lane("b"), -)
        case .multiply: return zip2(node, lane("a"), lane("b"), *)
        case .divide: return zip2(node, lane("a"), lane("b")) { $1 == 0 ? 0 : $0 / $1 }
        case .min: return zip2(node, lane("a"), lane("b")) { Swift.min($0, $1) }
        case .max: return zip2(node, lane("a"), lane("b")) { Swift.max($0, $1) }
        case .power: return zip2(node, lane("a"), lane("b")) { powf(Swift.max(0, $0), $1) }
        case .abs: return zip2(node, lane("input"), lane("input")) { a, _ in Swift.abs(a) }
        case .invert: return zip2(node, lane("input"), lane("input")) { a, _ in 1 - a }
        case .clamp: return zip3(node, lane("input"), lane("min"), lane("max")) { Swift.min(Swift.max($0, $1), $2) }
        case .mix: return zip3(node, lane("a"), lane("b"), lane("t")) { $0 + ($1 - $0) * $2 }
        case .step: return zip2(node, lane("input"), lane("edge")) { $0 >= $1 ? 1 : 0 }
        case .smoothstep: return zip3(node, lane("input"), lane("low"), lane("high")) { softwareSmooth($1, $2, $0) }
        case .threshold:
            let soft = arg("softness").number
            return zip2(node, lane("input"), lane("level")) { x, level in
                soft > 0 ? softwareSmooth(level - soft, level + soft, x) : (x >= level ? 1 : 0)
            }
        case .remap:
            let from = arg("from").pairValue, to = arg("to").pairValue, clamp = arg("clamp").word == "true"
            let span = from.y - from.x
            return zip2(node, lane("input"), lane("input")) { x, _ in
                var t = span == 0 ? 0 : (x - from.x) / span
                if clamp { t = saturate(t) }
                return to.x + (to.y - to.x) * t
            }
        case .ramp, .hsv, .variation, .channel, .combine, .edgeWear: return colour(node, spot)
        default: return TexturePatterns(program: program, node: node, spot: spot, evaluator: self).lane()
        }
    }

    func zip2(_ node: TextureProgram.Node, _ a: TextureLane, _ b: TextureLane, _ f: (Float, Float) -> Float) -> TextureLane {
        let n = a.r.count
        var out = [[Float]]()
        for c in 0..<(node.colour ? 3 : 1) {
            let x = a.channel(c), y = b.channel(c)
            out.append([Float](unsafeUninitializedCapacity: n) { buffer, count in
                for i in 0..<n { buffer[i] = f(x[i], y[i]) }
                count = n
            })
        }
        return out.count == 3 ? TextureLane(r: out[0], g: out[1], b: out[2]) : TextureLane(r: out[0])
    }

    func zip3(_ node: TextureProgram.Node, _ a: TextureLane, _ b: TextureLane, _ t: TextureLane,
              _ f: (Float, Float, Float) -> Float) -> TextureLane {
        let n = a.r.count
        var out = [[Float]]()
        for c in 0..<(node.colour ? 3 : 1) {
            let x = a.channel(c), y = b.channel(c), z = t.channel(c)
            out.append([Float](unsafeUninitializedCapacity: n) { buffer, count in
                for i in 0..<n { buffer[i] = f(x[i], y[i], z[i]) }
                count = n
            })
        }
        return out.count == 3 ? TextureLane(r: out[0], g: out[1], b: out[2]) : TextureLane(r: out[0])
    }
}

extension TextureProgram.Arg {
    var number: Float {
        switch self {
        case .number(let x), .scalar(let x): x
        case .whole(let n): Float(n)
        default: 0
        }
    }
    var whole: Int { if case .whole(let n) = self { n } else { Int(number) } }
    var pairValue: SIMD2<Float> { if case .pair(let p) = self { p } else { SIMD2(repeating: number) } }
    var word: String { if case .choice(let s) = self { s } else { "" } }
}
