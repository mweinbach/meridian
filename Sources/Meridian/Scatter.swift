import Foundation

/// Where to strew copies of some models: over a surface, or through a box.
/// Lengths are metres. The same recipe and seed always give the same
/// placements, in the same order.
public struct ScatterRecipe: Codable, Sendable, Equatable {
    public static let maximumPlacements = 65536

    /// How many to place. Fewer are placed when the limits leave no room.
    public var count: Int?
    /// Or how many per square metre of surface, or per cubic metre of the box.
    public var density: Float?
    public var seed: UInt32?
    /// A box. Alone it is the volume to fill; with a surface it keeps only what falls inside.
    public var lower, upper: V3?
    /// Least and greatest slope of the surface in degrees from level, 0...180.
    public var slope: V2?
    /// Least and greatest world height.
    public var height: V2?
    /// Least distance between any two placements.
    public var spacing: Float?
    /// Measure `spacing` between copies of size 1: two copies keep `spacing`
    /// times the mean of their sizes apart, so big copies get more room.
    public var spacingBySize: Bool?
    /// Place exactly `count`, or exactly the copies `density` asks for, or
    /// fail: keep trying until that many fit and refuse if they do not.
    public var exact: Bool?
    /// Range of the turn about each copy's own up axis, radians. Default a full turn.
    public var yaw: V2?
    /// Greatest random lean away from its up axis, radians. Default 0.
    public var tilt: Float?
    /// Range of each copy's size. Default 1.
    public var scale: V2?
    /// 0 stands every copy upright, 1 stands it along the surface normal. Default 1.
    public var align: Float?
    /// Distance to lift each copy along its up axis; negative sinks it.
    public var offset: Float?

    public init() {}
}

/// One copy: which model, and where and how it stands.
public struct ScatterPlacement: Sendable, Equatable {
    public var source: Int
    public var position: D3
    public var orientation: Quaternion
    public var scale: Float
}

/// Triangles to scatter over, in world space.
public struct ScatterSurface: Sendable {
    var positions: [D3] = []
    var normals: [V3] = []
    var uvs: [V2] = []
    var indices: [UInt32] = []

    /// The meshes of one entity, moved to where it stands.
    public init(_ meshes: [Mesh], position: D3 = .zero, orientation: Quaternion = Quaternion(x: 0, y: 0, z: 0, w: 1), scale: V3 = V3(repeating: 1)) {
        for mesh in meshes {
            let base = UInt32(positions.count)
            for vertex in mesh.vertices {
                positions.append(position + orientation.rotate(D3(vertex.position * scale)))
                let turned = orientation.rotate(D3(vertex.normal / scale))
                normals.append(normalized(V3(turned)))
                uvs.append(vertex.uv)
            }
            indices.append(contentsOf: mesh.indices.map { $0 + base })
        }
    }
}

public struct ScatterResult: Sendable {
    public var placements: [ScatterPlacement]
    /// Places tried, including those the limits turned down.
    public var tried: Int
    /// Square metres of surface, or cubic metres of box, scattered over.
    public var measure: Double
}

extension ScatterRecipe {
    /// A number in 0..<1 that depends only on the seed, the try and which draw of that try it is.
    private func draw(_ index: Int, _ stream: UInt32) -> Double {
        var h = (seed ?? 0) &* 0x9e37_79b9 &+ UInt32(truncatingIfNeeded: index) &* 0x85eb_ca6b &+ stream &* 0xc2b2_ae35 &+ 0x27d4_eb2f
        h ^= h >> 16; h = h &* 0x7feb_352d; h ^= h >> 15; h = h &* 0x846c_a68b; h ^= h >> 16
        return Double(h) / 4294967296
    }

    private func checked() throws {
        func range(_ v: V2?, _ low: Float, _ high: Float) -> Bool { v.map { $0.x >= low && $0.y <= high && $0.x <= $0.y } ?? true }
        guard (count == nil) != (density == nil) else { throw ModelingError("Give count or density, one of them") }
        guard count.map({ (1...ScatterRecipe.maximumPlacements).contains($0) }) ?? true else {
            throw ModelingError("count must be within 1...\(ScatterRecipe.maximumPlacements)")
        }
        guard density.map({ $0 > 0 && $0.isFinite }) ?? true else { throw ModelingError("density must be positive") }
        guard (lower == nil) == (upper == nil) else { throw ModelingError("Give lower and upper together") }
        if let lower, let upper {
            guard (0..<3).allSatisfy({ lower[$0] < upper[$0] && abs(lower[$0]) <= 1e6 && abs(upper[$0]) <= 1e6 }) else {
                throw ModelingError("lower must be below upper on every axis, within ±1000000")
            }
        }
        guard range(slope, 0, 180), range(height, -1e6, 1e6), range(yaw, -1000, 1000), range(scale, 0.0001, 10000) else {
            throw ModelingError("slope, height, yaw and scale are [least, greatest]: slope within 0...180 degrees, scale within 0.0001...10000")
        }
        guard (0...Float.pi).contains(tilt ?? 0), (0...1).contains(align ?? 1), abs(offset ?? 0) <= 1e6,
              spacing.map({ $0 > 0 && $0 <= 1e6 }) ?? true else {
            throw ModelingError("tilt must be within 0...π, align within 0...1 and spacing positive")
        }
    }

    /// Choose the placements. With a surface they lie on it; without, they
    /// fill the box. `mask` gives the chance, 0...1, of keeping a place on
    /// the surface from its texture coordinate. `sources` is how many models
    /// there are to choose among.
    public func place(on surface: ScatterSurface?, mask: ((V2) -> Float)? = nil, sources: Int) throws -> ScatterResult {
        try checked()
        guard sources >= 1 else { throw ModelingError("A scatter needs at least one source model") }
        var cumulative: [Double] = []
        var measure = 0.0
        if let surface {
            cumulative.reserveCapacity(surface.indices.count / 3)
            for t in stride(from: 0, to: surface.indices.count, by: 3) {
                let a = surface.positions[Int(surface.indices[t])], b = surface.positions[Int(surface.indices[t + 1])], c = surface.positions[Int(surface.indices[t + 2])]
                let u = b - a, v = c - a
                let n = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
                measure += (n * n).sum().squareRoot() / 2
                cumulative.append(measure)
            }
            guard measure > 0 else { throw ModelingError("The surface to scatter on has no area") }
        } else {
            guard let lower, let upper else { throw ModelingError("Give a surface to scatter on, or lower and upper for a box to fill") }
            guard slope == nil, mask == nil else { throw ModelingError("slope and mask need a surface") }
            let size = D3(upper - lower)
            measure = size.x * size.y * size.z
        }
        let wanted: Int, tries: Int
        if let density {
            let expected = (Double(density) * measure).rounded()
            guard expected <= Double(ScatterRecipe.maximumPlacements) else {
                throw ModelingError("This density asks for \(Int(expected)) placements; the most is \(ScatterRecipe.maximumPlacements)")
            }
            wanted = Int(expected); tries = exact == true ? min(max(wanted * 64, 4096), 4_000_000) : wanted
        } else {
            wanted = count!; tries = min(max(wanted * 64, 4096), 4_000_000)
        }

        let spread = yaw ?? V2(0, 2 * .pi), sizes = scale ?? V2(1, 1), leaning = Double(align ?? 1), gap = Double(spacing ?? 0)
        // By size, two copies need up to the largest size times the spacing.
        let bySize = spacingBySize == true, reach = bySize ? gap * Double(sizes.y) : gap
        var placements: [ScatterPlacement] = [], taken: [SIMD3<Int32>: [Int]] = [:], tried = 0
        func cell(_ p: D3) -> SIMD3<Int32> { SIMD3<Int32>(Int32((p.x / reach).rounded(.down)), Int32((p.y / reach).rounded(.down)), Int32((p.z / reach).rounded(.down))) }
        while tried < tries && placements.count < wanted {
            let k = tried
            tried += 1
            var point: D3, normal = D3(0, 1, 0)
            if let surface {
                let pick = draw(k, 0) * measure
                var low = 0, high = cumulative.count - 1
                while low < high { let mid = (low + high) / 2; if cumulative[mid] < pick { low = mid + 1 } else { high = mid } }
                let i = (Int(surface.indices[low * 3]), Int(surface.indices[low * 3 + 1]), Int(surface.indices[low * 3 + 2]))
                let root = draw(k, 1).squareRoot(), second = draw(k, 2)
                let wa = 1 - root, wb = root * (1 - second), wc = root * second
                point = surface.positions[i.0] * wa + surface.positions[i.1] * wb + surface.positions[i.2] * wc
                let u = surface.positions[i.1] - surface.positions[i.0], v = surface.positions[i.2] - surface.positions[i.0]
                let flat = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
                var smooth = D3(surface.normals[i.0]) * wa + D3(surface.normals[i.1]) * wb + D3(surface.normals[i.2]) * wc
                if (smooth * smooth).sum() < 1e-12 { smooth = flat }
                normal = smooth / (smooth * smooth).sum().squareRoot()
                if let slope {
                    let steep = acos(min(max(normal.y, -1), 1)) * 180 / .pi
                    guard steep >= Double(slope.x), steep <= Double(slope.y) else { continue }
                }
                if let mask {
                    let uv = surface.uvs[i.0] * Float(wa) + surface.uvs[i.1] * Float(wb) + surface.uvs[i.2] * Float(wc)
                    guard draw(k, 3) < Double(mask(uv)) else { continue }
                }
                if let lower, let upper {
                    guard (0..<3).allSatisfy({ point[$0] >= Double(lower[$0]) && point[$0] <= Double(upper[$0]) }) else { continue }
                }
            } else {
                let low = D3(lower!), size = D3(upper!) - low
                point = low + size * D3(draw(k, 0), draw(k, 1), draw(k, 2))
            }
            if let height { guard point.y >= Double(height.x), point.y <= Double(height.y) else { continue } }
            let size = sizes.x + (sizes.y - sizes.x) * Float(draw(k, 8))
            if gap > 0 {
                let home = cell(point)
                var clear = true
                search: for dx in -1...1 {
                    for dy in -1...1 {
                        for dz in -1...1 {
                            for other in taken[home &+ SIMD3<Int32>(Int32(dx), Int32(dy), Int32(dz))] ?? [] {
                                let d = placements[other].position - point
                                let least = bySize ? gap * Double(placements[other].scale + size) / 2 : gap
                                if (d * d).sum() < least * least { clear = false; break search }
                            }
                        }
                    }
                }
                guard clear else { continue }
                taken[home, default: []].append(placements.count)
            }
            // Stand along the blend of straight up and the surface normal, lean a little, then turn about that axis.
            var axis = D3(0, 1, 0) * (1 - leaning) + normal * leaning
            let reach = (axis * axis).sum().squareRoot()
            axis = reach > 1e-9 ? axis / reach : D3(0, 1, 0)
            let hinge = D3(axis.z, 0, -axis.x), swing = (hinge * hinge).sum().squareRoot()
            var turn = Quaternion(x: 0, y: 0, z: 0, w: 1)
            if swing > 1e-12 { turn = Quaternion(axis: hinge / swing, angle: atan2(swing, axis.y)) }
            else if axis.y < 0 { turn = Quaternion(axis: D3(1, 0, 0), angle: .pi) }
            let bearing = draw(k, 5) * 2 * .pi
            let lean = Quaternion(axis: D3(cos(bearing), 0, sin(bearing)), angle: draw(k, 6) * Double(tilt ?? 0))
            let spin = Quaternion(axis: D3(0, 1, 0), angle: Double(spread.x) + Double(spread.y - spread.x) * draw(k, 7))
            let orientation = (turn * lean * spin).normalized ?? turn
            placements.append(ScatterPlacement(
                source: min(Int(draw(k, 4) * Double(sources)), sources - 1), position: point + axis * Double(offset ?? 0),
                orientation: orientation, scale: size))
        }
        if exact == true, placements.count < wanted {
            throw ModelingError("Only \(placements.count) of \(wanted) copies fit in \(tried) tries. Loosen the slope, height, mask, box or spacing limits, or ask for fewer")
        }
        return ScatterResult(placements: placements, tried: tried, measure: measure)
    }
}

extension ScatterResult {
    /// Every copy baked into meshes: one for each part of each source, so
    /// materials stay apart. `sources` holds the parts of each source model.
    public func merged(_ sources: [[(mesh: Mesh, material: Material)]]) throws -> [(mesh: Mesh, material: Material)] {
        var triangles = 0
        for placement in placements { triangles += sources[placement.source].reduce(0) { $0 + $1.mesh.indices.count / 3 } }
        guard triangles <= DenseMeshRecipe.maximumTriangles else {
            throw ModelingError("The merged scatter would have \(triangles) triangles; the most is \(DenseMeshRecipe.maximumTriangles). Place fewer, or decimate the sources")
        }
        var output: [(mesh: Mesh, material: Material)] = []
        for (index, parts) in sources.enumerated() {
            let copies = placements.filter { $0.source == index }
            guard !copies.isEmpty else { continue }
            for part in parts {
                var vertices: [Vertex] = [], indices: [UInt32] = []
                vertices.reserveCapacity(part.mesh.vertices.count * copies.count)
                indices.reserveCapacity(part.mesh.indices.count * copies.count)
                for copy in copies {
                    let base = UInt32(vertices.count)
                    for var vertex in part.mesh.vertices {
                        vertex.position = V3(copy.position + copy.orientation.rotate(D3(vertex.position * copy.scale)))
                        vertex.normal = V3(copy.orientation.rotate(D3(vertex.normal)))
                        vertices.append(vertex)
                    }
                    for i in part.mesh.indices { indices.append(i + base) }
                }
                output.append((Mesh(vertices: vertices, indices: indices), part.material))
            }
        }
        return output
    }
}
