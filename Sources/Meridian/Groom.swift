import Foundation

extension ShapeRecipe {
    var hairSpans: Int { max(12, profile.count * 3) }

    /// Use the unprojected groom before UV remapping. The first side ring
    /// and its separately charted cap must remain pinned together.
    func hairWeight(at index: Int, uv: V2) -> Float {
        let local = index % Groom.verticesPerFiber(spans: hairSpans)
        return local <= 2 * Groom.sides ? 0 : 1 - uv.y
    }

    func hairLock(at index: Int) -> Int {
        index / (Groom.fibers * Groom.verticesPerFiber(spans: hairSpans))
    }

    func hair() throws -> Mesh {
        guard profile.count <= 8 else { throw ModelingError("Hair accepts up to eight XZ guide offsets") }
        let spans = hairSpans
        var groom = Groom(locks: segments, spans: spans)
        // All locks follow the same comb direction. Evaluate the guide only
        // once, using de Casteljau so repeated control points are harmless.
        var guide = [V2](repeating: .zero, count: spans + 1)
        var controls = [V2](repeating: .zero, count: profile.count + 1)
        for i in 1...spans {
            let t = Float(i) / Float(spans)
            if profile.isEmpty {
                guide[i] = V2(0.18, -0.1) * (height * t * t)
            } else {
                controls[0] = .zero
                for j in profile.indices { controls[j + 1] = profile[j] }
                for level in (1...profile.count).reversed() {
                    for j in 0..<level { controls[j] += (controls[j + 1] - controls[j]) * t }
                }
                guide[i] = controls[0]
            }
        }
        for lock in 0..<segments {
            // Vogel disk: equal-area annuli and a golden-angle increment avoid
            // concentric rows. Variation is indexed, never frame/random-state based.
            let azimuth = Float(lock) * 2.3999632
            let distance = radius * ((Float(lock) + 0.5) / Float(segments)).squareRoot()
            let root = V2(cosf(azimuth), sinf(azimuth)) * distance
            try groom.addLock(lock, root: root, guide: guide, height: height, diameter: thickness)
        }
        return groom.mesh.build()
    }
}

struct Groom {
    static let fibers = 7
    static let sides = 5
    static func verticesPerFiber(spans: Int) -> Int { spans * (sides + 1) + 2 * sides }

    private static let circle: [V2] = (0..<sides).map { i in
        let angle = Float(i) * (2 * .pi / Float(sides))
        return V2(cosf(angle), sinf(angle))
    }

    private let spans: Int
    private var spine: [V2]
    private var centers: [V3]
    private var distances: [Float]
    private(set) var mesh: MeshBuilder

    init(locks: Int, spans: Int) {
        self.spans = spans
        spine = Array(repeating: .zero, count: spans + 1)
        centers = Array(repeating: .zero, count: spans + 1)
        distances = Array(repeating: 0, count: spans + 1)
        let count = locks * Self.fibers, sides = Self.sides
        // Each fiber has a split seam, a flat root disk and one tip per wedge.
        mesh = MeshBuilder(vertices: count * Self.verticesPerFiber(spans: spans),
                           triangles: count * (spans * 2 * sides - 2))
    }

    private static func sample(_ index: Int) -> Float {
        var x = UInt32(index) &+ 0x9e3779b9
        x = (x ^ (x >> 16)) &* 0x7feb352d
        x = (x ^ (x >> 15)) &* 0x846ca68b
        return Float((x ^ (x >> 16)) >> 8) / 16_777_216
    }

    mutating func addLock(_ lock: Int, root: V2, guide: [V2], height: Float, diameter: Float) throws {
        let seed = lock * 32
        let phase = Self.sample(seed) * (2 * .pi)
        let direction = V2(cosf(phase), sinf(phase))
        let bend = direction * (height * (0.04 + 0.1 * Self.sample(seed + 1)))
        let twist = 3 * (Self.sample(seed + 2) - 0.5)
        let rise = height * (0.88 + 0.12 * Self.sample(seed + 3))
        for i in 0...spans {
            let t = Float(i) / Float(spans)
            let angle = phase + 5 * t
            let wave = V2(cosf(angle), sinf(angle)) * (0.032 * height * t)
            spine[i] = root + guide[i] + bend * (t * t) + wave
        }
        // Six surrounding hairs spiral loosely toward one core. Let one
        // escape the clump toward the tip to break up a uniform silhouette.
        for fiber in 0..<Self.fibers {
            let angle = phase + Float(fiber) * (.pi / 3)
            let radius = diameter * (0.13 + 0.03 * Self.sample(seed + 4 + fiber))
            let lengthScale = 0.93 + 0.07 * Self.sample(seed + 11 + fiber)
            let drift = height * (fiber == 1 ? 0.09 : 0.018) * Self.sample(seed + 18 + fiber)
            for i in 0...spans {
                let t = Float(i) / Float(spans)
                let turn = angle + twist * t
                let orbit = fiber == 0 ? 0 : (0.34 * diameter) * (1 - 0.75 * t * t)
                let p = spine[i] + V2(cosf(turn), sinf(turn)) * (orbit + drift * t * t)
                centers[i] = V3(p.x, rise * lengthScale * t - height * 0.5, p.y)
                if i > 0 { distances[i] = distances[i - 1] + length(centers[i] - centers[i - 1]) }
            }
            try sweep(radius: radius)
        }
    }

    private mutating func sweep(radius: Float) throws {
        let sides = Self.sides
        var previous: UInt32 = 0
        let total = distances[spans]
        var tangent = V3(0, 1, 0), axis = V3(1, 0, 0)
        for i in 0..<spans {
            let next = normalized(centers[i + 1] - centers[max(0, i - 1)])
            // Shortest-arc parallel transport of an orthogonal vector. A fixed
            // reference up or a Frenet frame would flip at guide inflections.
            let denominator = 1 + dot(tangent, next)
            guard denominator > 1e-5 else { throw ModelingError("Hair guide reverses too sharply") }
            axis -= (tangent + next) * (dot(axis, next) / denominator)
            tangent = next
            let second = normalized(cross(tangent, axis))
            axis = cross(second, tangent)
            let t = distances[i] / total
            let width = radius * (1 - t) * (1 + 0.6 * t)
            let slope = radius * (0.4 + 1.2 * t) / total
            let base = UInt32(mesh.vertices.count)
            for j in 0...sides {
                let d = Self.circle[j == sides ? 0 : j]
                let radial = axis * d.x + second * d.y
                let position = centers[i] + radial * width
                let normal = normalized(radial + tangent * slope)
                mesh.vertices.append(Vertex(position: position, normal: normal, uv: V2(Float(j) / Float(sides), 1 - t)))
                if j > 0, i > 0 {
                    let b = base + UInt32(j), a = previous + UInt32(j)
                    try triangle(a - 1, a, b)
                    try triangle(a - 1, b, b - 1)
                }
            }
            if i == 0 {
                let cap = UInt32(mesh.vertices.count)
                for j in 0..<sides {
                    let p = mesh.vertices[Int(base) + j].position
                    // Inset the disk so the flat cap never wraps into the fiber seam.
                    let uv = Self.circle[j] * 0.48 + V2(repeating: 0.5)
                    mesh.vertices.append(Vertex(position: p, normal: -tangent, uv: uv))
                    if j >= 2 { try triangle(cap, cap + UInt32(j), cap + UInt32(j - 1)) }
                }
            }
            previous = base
        }
        for j in 0..<sides {
            let a = previous + UInt32(j), tip = UInt32(mesh.vertices.count)
            let normal = normalized(mesh.vertices[Int(a)].normal + mesh.vertices[Int(a + 1)].normal)
            let uv = V2((Float(j) + 0.5) / Float(sides), 0)
            mesh.vertices.append(Vertex(position: centers[spans], normal: normal, uv: uv))
            try triangle(a, a + 1, tip)
        }
    }

    /// Extreme dimensions can fold the inside of a bend or collapse the taper
    /// below local Float precision. Don't emit inverted or degenerate surfaces.
    private mutating func triangle(_ i: UInt32, _ j: UInt32, _ k: UInt32) throws {
        let a = mesh.vertices[Int(i)], b = mesh.vertices[Int(j)], c = mesh.vertices[Int(k)]
        let area = cross(b.position - a.position, c.position - a.position)
        guard dot(area, a.normal + b.normal + c.normal) > 0 else {
            throw ModelingError("Hair thickness cannot resolve this guide's bends or dimensions")
        }
        mesh.triangle(i, j, k)
    }
}
