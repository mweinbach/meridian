import Foundation

/// A wall uses one batch per material, not one draw per brick. Build in the
/// original wall chart even for debris; re-center only after UV projection.
struct FractureMesh {
    let face, core, joint: Mesh?

    init(wall: Fracture?, fragment: FractureFragment?, scale: V3, uv: UVMapping?) {
        let grid: MasonryGrid
        let indices: Range<Int>
        if let fragment {
            grid = MasonryGrid(fragment.columns, fragment.rows)
            indices = fragment.index..<(fragment.index + 1)
        } else {
            grid = MasonryGrid(wall!.columns, wall!.rows)
            indices = 0..<(grid.columns * grid.rows)
        }
        let width = scale.x / Float(grid.columns), height = scale.y / Float(grid.rows)
        let lip = min(min(width, height) * 0.037, scale.z * 0.12)
        var builder = MasonryBuilder(grid: grid, scale: scale,
                                     bevel: V3(repeating: lip) / scale, damage: wall?.damage,
                                     detached: fragment != nil, capacity: indices.count)
        for i in indices where wall?.damage?[i] != 1 { builder.add(i, source: fragment) }
        func mesh(_ part: MeshBuilder, project: Bool = false) -> Mesh? {
            guard !part.indices.isEmpty else { return nil }
            var result = part.build()
            if project, let uv { result = result.mapped(uv, scale: scale) }
            if let fragment {
                let block = fragment.block
                let inverse = 1 / V3(block.size)
                result = result.applyingTransform(scale: inverse, pitch: 0, roll: 0,
                                                   translation: -V3(block.center) * inverse)
            }
            return result
        }
        face = mesh(builder.face, project: true)
        core = mesh(builder.core)
        joint = mesh(builder.joint)
    }
}

private struct MasonryBuilder {
    let grid: MasonryGrid
    let scale, bevel: V3
    let damage: [Float]?
    let detached: Bool
    var face, joint, core: MeshBuilder

    init(grid: MasonryGrid, scale: V3, bevel: V3, damage: [Float]?, detached: Bool, capacity: Int) {
        self.grid = grid
        self.scale = scale
        self.bevel = bevel
        self.damage = damage
        self.detached = detached
        face = MeshBuilder(vertices: capacity * 40, triangles: capacity * 20)
        joint = MeshBuilder(vertices: detached ? 0 : capacity * 32, triangles: detached ? 0 : capacity * 16)
        core = MeshBuilder(vertices: 16, triangles: 8)
    }

    mutating func add(_ i: Int, source: FractureFragment?) {
        let block = source?.block ?? grid.block(i)
        let low = V3(block.low), high = V3(block.high)
        panel(i, low: low, high: high, sign: 1)
        panel(i, low: low, high: high, sign: -1)
        let x = i % grid.columns, y = i / grid.columns
        let z = 0.5 - bevel.z
        if detached || x == 0 || damage?[i - 1] == 1 {
            side(V3(low.x, low.y, -z), right: V3(0, 0, 2 * z), up: V3(0, high.y - low.y, 0))
        }
        if detached || x + 1 == grid.columns || damage?[i + 1] == 1 {
            side(V3(high.x, low.y, z), right: V3(0, 0, -2 * z), up: V3(0, high.y - low.y, 0))
        }
        // A staggered course can hide only part of a ledge. Emit exactly the
        // intervals that border air, never opposing coplanar interior faces.
        for step in [-1, 1] {
            let row = y + step, top = step == 1
            let edgeY = top ? high.y : low.y
            let depth = top ? z : -z
            if detached || !(0..<grid.rows).contains(row) {
                side(V3(low.x, edgeY, depth), right: V3(high.x - low.x, 0, 0), up: V3(0, 0, -2 * depth))
            } else if let damage {
                for column in max(0, x - 1)...min(grid.columns - 1, x + 1) {
                    let neighbor = row * grid.columns + column
                    guard damage[neighbor] == 1 else { continue }
                    let other = grid.block(neighbor)
                    let a = max(low.x, Float(other.low.x)), b = min(high.x, Float(other.high.x))
                    if b > a { side(V3(a, edgeY, depth), right: V3(b - a, 0, 0), up: V3(0, 0, -2 * depth)) }
                }
            }
        }
    }

    mutating func side(_ origin: V3, right: V3, up: V3) {
        let u = normalized(right) * scale, v = -normalized(up) * scale
        core.patch(origin, origin + right, origin + right + up, origin + up, u: u, v: v)
    }

    mutating func panel(_ i: Int, low: V3, high: V3, sign: Float) {
        let u = V3(sign, 0, 0), v = V3(0, -1, 0)
        let lip = bevel
        func corner(_ n: Int, inset: Float, depth: Float) -> V3 {
            let right = (n == 1 || n == 2) == (sign > 0)
            let x = right ? high.x - inset * lip.x : low.x + inset * lip.x
            let y = n < 2 ? low.y + inset * lip.y : high.y - inset * lip.y
            return V3(x, y, (0.5 - depth * lip.z) * sign)
        }
        var inner = corner(0, inset: 1, depth: 0)
        var outer = corner(0, inset: 0, depth: 1)
        var shoulder = corner(0, inset: 0.55, depth: 0.32)
        let a = inner, b = corner(1, inset: 1, depth: 0)
        let c = corner(2, inset: 1, depth: 0), d = corner(3, inset: 1, depth: 0)
        face.patch(a, b, c, d, u: u, v: v)
        for n in 1...4 {
            let j = n % 4
            let nextInner = corner(j, inset: 1, depth: 0)
            let nextOuter = corner(j, inset: 0, depth: 1)
            if detached {
                face.patch(outer, nextOuter, nextInner, inner, u: u, v: v)
            } else {
                let nextShoulder = corner(j, inset: 0.55, depth: 0.32)
                face.patch(shoulder, nextShoulder, nextInner, inner, u: u, v: v)
                joint.patch(outer, nextOuter, nextShoulder, shoulder, u: u, v: v)
                shoulder = nextShoulder
            }
            inner = nextInner
            outer = nextOuter
        }
        if let stress = damage?[i], stress > 0 {
            joint.cracks(i, stress: stress, origin: a + V3(0, 0, lip.z * sign * 0.12), right: b - a, up: d - a)
        }
    }
}

extension MeshBuilder {
    /// Tapered, kinked fissures grow along the same paths on repeated strikes.
    /// They stay inside the bevel and do not change the collision surface.
    mutating func cracks(_ i: Int, stress: Float, origin: V3, right: V3, up: V3) {
        let seed = i * 97
        let center = V2(0.41 + 0.18 * masonryNoise(seed), 0.41 + 0.18 * masonryNoise(seed + 1))
        let radius = 0.38 * stress.squareRoot()
        let width = 0.003 + 0.012 * stress
        let angle = masonryNoise(seed + 2) * 6.283185
        func point(_ p: V2) -> V3 { origin + right * p.x + up * p.y }
        for branch in 0..<(3 + Int(stress * 3)) {
            let key = seed + 3 + branch * 7
            let theta = angle + Float(branch) * 2.4 + masonryNoise(key) * 0.35
            let dir = V2(cosf(theta), sinf(theta)), tangent = V2(-dir.y, dir.x)
            let reach = radius * (0.62 + 0.38 * masonryNoise(key + 1))
            var left = point(center + tangent * width), rightEdge = point(center - tangent * width)
            for n in 1...5 {
                let t = Float(n) * 0.2
                let jitter = (masonryNoise(key + 1 + n) - 0.5) * 0.24
                let p = center + (dir * t + tangent * jitter) * reach
                let w = tangent * (width * (1 - t * 0.9))
                let nextLeft = point(p + w), nextRight = point(p - w)
                patch(rightEdge, nextRight, nextLeft, left, u: normalized(right), v: -normalized(up))
                left = nextLeft
                rightEdge = nextRight
            }
        }
    }
}

private extension MeshBuilder {
    mutating func patch(_ a: V3, _ b: V3, _ c: V3, _ d: V3, u: V3, v: V3) {
        let normal = normalized(cross(b - a, d - a))
        guard normal != .zero else { return }
        let first = UInt32(vertices.count)
        func vertex(_ p: V3) -> Vertex {
            Vertex(position: p, normal: normal, uv: V2(0.5 + dot(p, u), 0.5 + dot(p, v)))
        }
        vertices.append(vertex(a))
        vertices.append(vertex(b))
        vertices.append(vertex(c))
        vertices.append(vertex(d))
        quad(first, first + 1, first + 2, first + 3)
    }
}
