import Foundation

/// A closed, indexed free surface in the same local metres as the particles.
/// Position-only extraction uses local XZ metres for UVs. Simulated liquid
/// carries speed and air in UV unless an authored map needs that channel.
public enum LiquidSurface {
    public enum Quality: String, Codable, CaseIterable, Sendable {
        /// Two grid intervals per particle spacing.
        case live
        /// Three intervals for close views.
        case detail
        /// Up to four intervals per spacing, subject to the sampling budget.
        case bake

        fileprivate var samples: Int {
            switch self {
            case .live: 2
            case .detail: 3
            case .bake: 4
            }
        }

        /// Refine when the rest spacing covers over 2.4% of frame height.
        /// A view depends only on its camera, including after a cut or reload.
        public static func automatic(spacing: Float, distance: Float, fovY: Float) -> Self {
            let frameHeight = 2 * distance * tanf(0.5 * fovY)
            return spacing > frameHeight * 0.024 ? .detail : .live
        }
    }

    /// Supply the solver's tank size to contain the reconstructed shell at
    /// solid walls. Empty, non-finite or oversized domains return an empty mesh.
    public static func mesh(positions: [V3], spacing: Float, quality: Quality = .live,
                            tankSize: V3? = nil, refineSurface: Bool = false) -> Mesh {
        mesh(positions: positions, spacing: spacing, quality: quality, tankSize: tankSize,
             flow: nil, refineSurface: refineSurface)
    }

    static func mesh(state: LiquidState, settings: LiquidSettings, quality: Quality,
                     mapping: UVMapping? = nil) -> Mesh {
        let flow = LiquidSurfaceFlow(state, settings: settings, trackCurrent: mapping != nil)
        let shell = mesh(positions: state.positions, spacing: settings.spacing, quality: quality,
                         tankSize: settings.size, flow: flow, refineSurface: settings.refineSurface == true)
        guard let mapping else { return shell }
        return chart(shell, mapping: mapping, transport: flow.transport, velocity: flow.velocity(at:))
    }

    private static func mesh(positions: [V3], spacing: Float, quality: Quality,
                             tankSize: V3?, flow: LiquidSurfaceFlow?, refineSurface: Bool) -> Mesh {
        if let size = tankSize, !D3(size).inWorld || size.min() <= 0 {
            return Mesh(vertices: [], indices: [])
        }
        guard let grid = Grid(positions: positions, spacing: spacing, quality: quality) else {
            return Mesh(vertices: [], indices: [])
        }
        let (field, rows) = grid.field(positions, tankSize: tankSize)
        let budget = refineSurface ? 16_384 << (quality.samples - 2) : 0
        return grid.contour(field, rows: rows, flow: flow, tankSize: tankSize, refinementBudget: budget)
    }

    private struct Grid {
        static let edgeInset: Float = 0.001
        let origin: V3
        let cell: Float
        let samples, width, height, depth: Int
        var slice: Int { width * height }

        init?(positions: [V3], spacing: Float, quality: Quality) {
            guard let first = positions.first, spacing > 0, (spacing * spacing).isNormal else { return nil }
            var low = first, high = first
            for p in positions {
                guard D3(p).inWorld else { return nil }
                low = pointwiseMin(low, p)
                high = pointwiseMax(high, p)
            }
            for resolution in stride(from: quality.samples, through: 1, by: -1) {
                let step = spacing / Float(resolution)
                // Anchor to the tank's lattice. Pad by a full kernel plus the
                // two samples needed for an exterior crossing and its gradient.
                let pad = Float(2 * resolution + 2)
                let start = (low / step).rounded(.down) - pad
                let end = (high / step).rounded(.up) + pad
                let size = end - start + 1
                // Far from the local origin, Float can lose the entire halo.
                // Require enough precision for even the closest edge crossing.
                let extent = max(abs(start.min()), abs(end.max()))
                let paddedWidth = (size.x / 4).rounded(.up) * 4
                // Very wide offline fills can exceed the normal grid even
                // at live quality. Retain a bounded one-sample fallback.
                let budget: Float = resolution == 1 ? 2_097_152 : 1_048_576
                guard extent.ulp < Self.edgeInset, paddedWidth * size.y * size.z <= budget else { continue }
                origin = start
                cell = step
                samples = resolution
                width = Int(paddedWidth)
                height = Int(size.y)
                depth = Int(size.z)
                return
            }
            return nil
        }

        /// Combine compact poly6 density with the weighted mean kernel value.
        /// The latter reduces to a single radial kernel on an isolated drop,
        /// which would disappear at the bulk liquid's half-density contour.
        func field(_ positions: [V3], tankSize: V3?) -> ([Float], [SIMD2<Int>]) {
            let support = 2 * samples
            let squared = Float(support * support)
            // Each block spans four consecutive X samples. Reuse the X
            // distances on every row in a particle's compact support.
            struct Block {
                var density = V4.zero
                var squared = V4.zero
            }
            let lanes = V4(0, 1, 2, 3)
            var sums = [Block](repeating: Block(), count: slice * depth / 4)
            var distances = [V4](repeating: .zero, count: width / 4)
            for position in positions {
                let p = position / cell - origin
                let first = (Int(p.x) - support + 1) / 4, last = (Int(p.x) + support) / 4
                for x in first...last {
                    let dx = lanes + Float(x * 4) - p.x
                    distances[x] = dx * dx
                }
                for z in (Int(p.z) - support + 1)...(Int(p.z) + support) {
                    let dz = Float(z) - p.z
                    for y in (Int(p.y) - support + 1)...(Int(p.y) + support) {
                        let dy = Float(y) - p.y
                        let span = squared - dy * dy - dz * dz
                        if span <= 0 { continue }
                        let row = (z * slice + y * width) / 4
                        for x in first...last {
                            let q = pointwiseMax((span - distances[x]) / squared, .zero)
                            let w = q * q * q
                            sums[row + x].density += w
                            sums[row + x].squared += w * w
                        }
                    }
                }
            }
            // On the rest lattice, a plane half a spacing beyond the last row
            // has sum ≈ 2.54 and weighted mean ≈ 0.45. A cell² correction
            // compensates for contour interpolation shrinking small drops.
            let blend = 0.17 - 0.18 / Float(samples * samples)
            // Intersect the field with the tank before contouring. Clamping
            // finished vertices instead would collapse triangles at corners.
            let half = tankSize.map { $0 * (0.5 / cell) - 2 * Self.edgeInset } ?? V3(repeating: .infinity)
            var field = [Float](repeating: -1, count: sums.count * 4)
            // Inclusive X bounds per row let contouring skip the air above a pool.
            var rows = [SIMD2<Int>](repeating: SIMD2(width, 0), count: height * depth)
            for z in 0..<depth {
                let dz = half.z - abs(origin.z + Float(z))
                for y in 0..<height {
                    let yz = min(dz, half.y - abs(origin.y + Float(y)))
                    let row = z * slice + y * width
                    var first = width, last = 0
                    for x in stride(from: 0, to: width, by: 4) {
                        let s = sums[(row + x) / 4]
                        if s.density.max() <= 0 { continue }
                        let mean = s.squared / pointwiseMax(s.density, V4(repeating: Float.leastNormalMagnitude))
                        let density = mean - 0.44 + blend * (s.density - 2.54)
                        let dx = origin.x + Float(x) + lanes
                        let wall = pointwiseMin(V4(repeating: yz), half.x - pointwiseMax(dx, -dx))
                        var value = pointwiseMin(density, wall / Float(samples))
                        value.replace(with: -1, where: s.density .<= 0)
                        field[row + x] = value.x
                        field[row + x + 1] = value.y
                        field[row + x + 2] = value.z
                        field[row + x + 3] = value.w
                        if value.max() > 0 { first = min(first, x); last = x + 3 }
                    }
                    rows[z * height + y] = SIMD2(first, last)
                }
            }
            return (field, rows)
        }

        func contour(_ field: [Float], rows: [SIMD2<Int>], flow: LiquidSurfaceFlow?,
                     tankSize: V3?, refinementBudget: Int) -> Mesh {
            let corners = [0, 1, width, width + 1, slice, slice + 1, slice + width, slice + width + 1]
            let strides = [1, width, slice]
            let table = LiquidSurface.triangles
            var cache = [UInt32](repeating: .max, count: field.count * 3)
            var mesh = MeshBuilder(vertices: slice * 2, triangles: slice * 4)
            var edgeNormals = [V3]()
            func outward(_ i: Int) -> V3 {
                V3(field[i - 1] - field[i + 1], field[i - width] - field[i + width],
                   field[i - slice] - field[i + slice])
            }
            func maskAt(_ i: Int) -> Int {
                let a = (field[i] > 0 ? 1 : 0) | (field[i + width] > 0 ? 4 : 0)
                let b = (field[i + slice] > 0 ? 16 : 0) | (field[i + slice + width] > 0 ? 64 : 0)
                return a | b
            }
            for z in 1..<(depth - 2) {
                for y in 1..<(height - 2) {
                    let row = z * slice + y * width
                    let r = z * height + y
                    let a = rows[r], b = rows[r + 1], c = rows[r + height], d = rows[r + height + 1]
                    let start = max(1, min(a.x, b.x, c.x, d.x) - 1)
                    let end = min(width - 3, max(a.y, b.y, c.y, d.y))
                    guard start <= end else { continue }
                    // Start just outside the first occupied block. Neighbours
                    // share the four field signs on their common YZ face.
                    var right = 0
                    for x in start...end {
                        let i = row + x
                        let left = right
                        right = maskAt(i + 1)
                        let mask = left | (right << 1)
                        if mask == 0 || mask == 255 { continue }
                        for edge in table[mask] {
                            let c = edge / 3, axis = edge % 3
                            let a = i + corners[c], slot = a * 3 + axis
                            if cache[slot] == .max {
                                let b = a + strides[axis]
                                // Keep distinct crossing edges distinct at exact lattice hits.
                                let delta = field[a] - field[b]
                                let t = min(1 - Self.edgeInset, max(Self.edgeInset, field[a] / delta))
                                var p = V3(Float(x + (c & 1)), Float(y + ((c >> 1) & 1)), Float(z + (c >> 2)))
                                p[axis] += t
                                p = (origin + p) * cell
                                var gradient = mix(outward(a), outward(b), t)
                                // A centred stencil can span both sides of a thin sheet.
                                if gradient[axis] * delta <= 0 { gradient[axis] = 2 * delta }
                                let n = normalized(gradient)
                                var edgeNormal = V3.zero
                                edgeNormal[axis] = delta > 0 ? 1 : -1
                                edgeNormals.append(edgeNormal)
                                cache[slot] = UInt32(mesh.vertices.count)
                                let uv = flow?.sample(p) ?? V2(p.x, p.z)
                                mesh.vertices.append(Vertex(position: p, normal: n, uv: uv))
                            }
                            mesh.indices.append(cache[slot])
                        }
                    }
                }
            }
            orientThinSheets(&mesh, edgeNormals: edgeNormals)
            if refinementBudget > 0 {
                LiquidSurface.refine(&mesh, cell: cell, tankSize: tankSize, flow: flow, budget: refinementBudget)
            }
            return mesh.build()
        }

        /// Near a pinch-off the opposite sheet can dominate the gradient.
        /// The crossed edge itself always points from liquid to air. Use
        /// that one-sided derivative only on reversed faces, then check the
        /// shared neighbours. Each vertex can switch at most once.
        private func orientThinSheets(_ mesh: inout MeshBuilder, edgeNormals: [V3]) {
            var changed = true
            while changed {
                changed = false
                for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                    let a = mesh.vertices[Int(mesh.indices[i])]
                    let b = mesh.vertices[Int(mesh.indices[i + 1])]
                    let c = mesh.vertices[Int(mesh.indices[i + 2])]
                    let face = cross(b.position - a.position, c.position - a.position)
                    if dot(face, a.normal + b.normal + c.normal) > 0 { continue }
                    for j in i..<(i + 3) {
                        let k = Int(mesh.indices[j])
                        if mesh.vertices[k].normal != edgeNormals[k] {
                            mesh.vertices[k].normal = edgeNormals[k]
                            changed = true
                        }
                    }
                }
            }
        }
    }

    /// Build the marching-cubes cases once from outward-oriented cube faces.
    /// Corner bits are XYZ. Each edge is keyed by its lower corner and axis,
    /// shared by all four cells around it. On alternating faces, connect
    /// crossings around each positive corner so both adjacent cubes agree.
    private static let triangles: [[Int]] = {
        let faces = [[0, 4, 6, 2], [1, 3, 7, 5], [0, 1, 5, 4],
                     [2, 6, 7, 3], [0, 2, 3, 1], [4, 5, 7, 6]]
        func edge(_ a: Int, _ b: Int) -> Int { 3 * min(a, b) + (a ^ b).trailingZeroBitCount }
        return (0..<256).map { mask in
            func inside(_ i: Int) -> Bool { mask & (1 << i) != 0 }
            var next = [Int](repeating: -1, count: 24)
            var ambiguous = Set<Int>()
            for face in faces {
                var crossings = [Int]()
                for i in 0..<4 {
                    let j = (i + 1) % 4
                    guard !inside(face[i]), inside(face[j]) else { continue }
                    var k = j
                    while inside(face[(k + 1) % 4]) { k = (k + 1) % 4 }
                    let a = edge(face[i], face[j]), b = edge(face[k], face[(k + 1) % 4])
                    next[a] = b
                    crossings.append(contentsOf: [a, b])
                }
                if crossings.count == 4 { ambiguous.formUnion(crossings) }
            }
            var result = [Int]()
            for start in next.indices where next[start] != -1 {
                var loop = [Int](), e = start
                repeat {
                    loop.append(e)
                    e = next[e]
                } while e != start
                for item in loop { next[item] = -1 }
                // Keep triangulation diagonals off a shared checkerboard face.
                let root = loop.firstIndex { !ambiguous.contains($0) } ?? 0
                for i in 1..<(loop.count - 1) {
                    result.append(loop[root])
                    result.append(loop[(root + i) % loop.count])
                    result.append(loop[(root + i + 1) % loop.count])
                }
            }
            return result
        }
    }()
}
