import Foundation

/// The basin is a height field, so only the free surface is reconstructed.
/// The high-resolution path rounds features within the connected fluid.
/// Positions and texture projections are in metres relative to the basin.
public enum BasinSurface {
    public static func mesh(state: BasinState, settings: BasinSettings, physics: WorldPhysics = .init(),
                            mapping: UVMapping? = nil) -> Mesh? {
        guard state.compatible(settings), physics.isValid, mapping?.isValid != false else { return nil }
        let grid = Lattice(state: state, settings: settings)
        guard let mesh = grid.surface(physics: physics, detail: settings.highResolution) else { return nil }
        guard let mapping else { return mesh }
        return LiquidSurface.chart(mesh, mapping: mapping, velocity: grid.velocity)
    }

    /// Duplicate the edge cells at the physical walls. This closes the last
    /// half-cell without extrapolating water into the adjoining scene.
    private struct Lattice {
        let width, height: Int
        let cell: Float
        let halfSize: V2
        /// Elevation, velocity in XZ, depth. Dry samples retain the bed.
        let field: [V4]
        let air: [Float]?

        init(state: BasinState, settings: BasinSettings) {
            let nx = settings.columns, nz = settings.rows
            air = state.airDepth
            width = nx + 2
            height = nz + 2
            cell = settings.cellSize
            halfSize = settings.size * 0.5
            var values = [V4]()
            values.reserveCapacity(width * height)
            for z in 0..<height {
                let row = min(nz - 1, max(0, z - 1)) * nx
                for x in 0..<width {
                    let i = row + min(nx - 1, max(0, x - 1))
                    let q = state.cells[i]
                    if q.x > BasinState.dryDepth {
                        values.append(V4(state.bed[i] + q.x, q.y / q.x, q.z / q.x, q.x))
                    } else {
                        values.append(V4(state.bed[i], 0, 0, 0))
                    }
                }
            }
            field = values
        }

        private func point(_ i: Int) -> V2 {
            let p = V2(Float(i % width), Float(i / width))
            return ((p - 0.5) * cell - halfSize).clamped(lowerBound: -halfSize, upperBound: halfSize)
        }

        /// Bilinear advection on the same grid as the rendered water. Dry
        /// weights are removed so a moving contact line keeps its current.
        func velocity(at p: V3) -> V3 {
            let f = (V2(p.x, p.z) + halfSize) / cell + 0.5
            let x = Int(f.x), z = Int(f.y), dx = f.x - Float(x), dz = f.y - Float(z)
            let i = z * width + x
            // At an overfall two separate water vertices can share XZ.
            // Choose the layer containing this point before interpolating.
            func floor(_ j: Int) -> Float {
                let q = field[j], bed = q.x - q.w
                return q.w > 0 && bed <= p.y ? bed : -.infinity
            }
            let sill = max(floor(i), floor(i + 1), floor(i + width), floor(i + width + 1))
            func current(_ j: Int) -> V3 {
                let q = field[j]
                return q.w > 0 && q.x > sill && q.x - q.w <= p.y ? V3(q.y, q.z, 1) : .zero
            }
            let a = current(i), b = current(i + 1), c = current(i + width), d = current(i + width + 1)
            let v: V3
            if a.z > 0 && d.z > 0 && b.z == 0 && c.z == 0 {
                v = dx + dz <= 1 ? a : d
            } else if b.z > 0 && c.z > 0 && a.z == 0 && d.z == 0 {
                v = dx > dz ? b : c
            } else {
                v = mix(mix(a, b, dx), mix(c, d, dx), dz)
            }
            return v.z > 0 ? V3(v.x, 0, v.y) / v.z : .zero
        }

        /// Compare energy in converging flow, cross-stream shear and fast
        /// downhill motion with the local gravity and capillary wave speed.
        /// A motionless lake stays clear even over a steeply stepped bed.
        private func optics(_ i: Int, gravity: Float, capillary: Float) -> V2 {
            let q = field[i]
            func neighbor(_ j: Int) -> V4 {
                let r = field[j]
                return min(q.x, r.x) > max(q.x - q.w, r.x - r.w) ? r : V4(r.x, 0, 0, 0)
            }
            let left = neighbor(i - 1), right = neighbor(i + 1)
            let back = neighbor(i - width), front = neighbor(i + width)
            let closing = max(0, left.y - q.y, q.y - right.y, back.z - q.z, q.z - front.z)
            let shear = V2(left.z - right.z, back.y - front.y)
            let fall = saturate((q.x - min(left.x, right.x, back.x, front.x)) / cell)
            let speed2 = q.y * q.y + q.z * q.z
            let restoring = gravity * max(q.w, 0.1 * cell) + capillary
            let breaking = max(0, speed2 - restoring) * fall * fall
            let energy = closing * closing + 0.04 * (shear * shear).sum() + breaking
            let fresh = energy > 0 ? energy / (energy + restoring) : 0
            let index = (i / width - 1) * (width - 2) + (i % width - 1)
            let persistent = BasinFoam.coverage(air?[index] ?? 0)
            return V2(speed2.squareRoot(), fresh + (1 - fresh) * persistent)
        }

        // The solver stores cell averages. Use the cubic B-spline sampling
        // mask [1,4,1]/6 as equal and opposite face exchanges. This preserves
        // a constant lake as well as the total head in an isolated pool.
        // Throttle at a step to the water actually shared by both columns.
        private func reconstructedLevels() -> [Float] {
            var levels = field.map(\.x)
            for step in [1, width] {
                var next = levels
                let endX = width - (step == 1 ? 2 : 1)
                let endZ = height - (step == 1 ? 1 : 2)
                for z in 1..<endZ {
                    let row = z * width
                    for i in (row + 1)..<(row + endX) {
                        let j = i + step
                        let a = field[i], b = field[j]
                        let sill = max(a.x - a.w, b.x - b.w)
                        let opening = min(a.x, b.x, levels[i], levels[j]) - sill
                        if opening <= 0 { continue }
                        let limit = 0.375 * min(cell, opening)
                        let transfer = min(limit, max(-limit, (levels[j] - levels[i]) / 6))
                        next[i] += transfer
                        next[j] -= transfer
                    }
                }
                levels = next
            }
            for z in 1..<(height - 1) {
                let row = z * width
                levels[row] = levels[row + 1]
                levels[row + width - 1] = levels[row + width - 2]
            }
            for x in 0..<width {
                levels[x] = levels[x + width]
                levels[x + (height - 1) * width] = levels[x + (height - 2) * width]
            }
            return levels
        }

        func surface(physics: WorldPhysics, detail: Bool) -> Mesh? {
            let gravity = Float(physics.gravity), capillary = Float(physics.interfaceTension) / (Float(physics.waterDensity) * cell)
            let levels = detail ? reconstructedLevels() : []
            var mesh = MeshBuilder(vertices: field.count * (detail ? 2 : 1), triangles: field.count * (detail ? 4 : 2))
            var indices = [UInt32](repeating: .max, count: field.count)
            func vertex(_ p: V3, _ uv: V2) -> UInt32 {
                let id = UInt32(mesh.vertices.count)
                mesh.vertices.append(Vertex(position: p, normal: .zero, uv: uv))
                return id
            }
            for z in 0..<height {
                let row = min(height - 2, max(1, z)) * width
                for x in 0..<width {
                    let i = z * width + x
                    guard field[i].w > 0 else { continue }
                    let p = point(i)
                    let source = row + min(width - 2, max(1, x))
                    let uv = optics(source, gravity: gravity, capillary: capillary)
                    indices[i] = vertex(V3(p.x, detail ? levels[source] : field[i].x, p.y), uv)
                }
            }
            guard !mesh.vertices.isEmpty else { return nil }
            var cuts = [SIMD4<UInt32>](repeating: .init(repeating: .max), count: field.count)
            // A film on top of a pier can have a completely different
            // elevation from the pool below. Each side owns its crossing.
            func cut(_ wet: Int, _ dry: Int) -> UInt32 {
                let axis = (abs(wet - dry) == 1 ? 0 : 2) + (wet < dry ? 0 : 1)
                if cuts[wet][axis] != .max { return cuts[wet][axis] }
                let q = field[wet], r = field[dry]
                let a = mesh.vertices[Int(indices[wet])]
                // A third, lower cell can split an otherwise connected
                // pair into different sections on just one side of an edge.
                // Match the chord on the continuous side at its midpoint.
                if min(q.x, r.x) > max(q.x - q.w, r.x - r.w) {
                    let b = mesh.vertices[Int(indices[dry])]
                    let mid = vertex((a.position + b.position) * 0.5, (a.uv + b.uv) * 0.5)
                    cuts[wet][axis] = mid
                    cuts[dry][axis ^ 1] = mid
                    return mid
                }
                let start = point(wet), end = point(dry)
                var p = (start + end) * 0.5
                // A rotated step sampled at cell centers produces a stair.
                // Fit its crossing from the two parallel edges. Both layers
                // use the same XZ line, with distinct elevations and flow.
                if detail && r.w > 0 {
                    let lo = q.x - q.w, hi = r.x - r.w
                    let side = axis < 2 ? width : 1
                    let crossIndex = axis < 2 ? wet / width : wet % width
                    if crossIndex > 0 && crossIndex + 1 < (axis < 2 ? height : width) {
                        func upper(_ i: Int) -> Int { field[i].x - field[i].w > (lo + hi) * 0.5 ? 1 : 0 }
                        let count = upper(wet - side) + upper(dry - side) + upper(wet + side) + upper(dry + side)
                        if count == 1 || count == 3 {
                            let shift = Float(count - 2) / 6
                            p += (end - start) * (lo > hi ? shift : -shift)
                        }
                    }
                }
                let y = min(a.position.y, max(q.x - q.w, r.x))
                let id = vertex(V3(p.x, y, p.y), a.uv)
                cuts[wet][axis] = id
                return id
            }
            // A lone wet corner has a rounded nose on open ground, but
            // reaches the square inside corner of a levee. Two diagonal
            // islands never share an edge or a vertex through dry ground.
            func tip(_ wet: Int, _ next: Int, _ prev: Int, separated: Bool) {
                let a = indices[wet], b = cut(wet, next), d = cut(wet, prev)
                let p = mesh.vertices[Int(a)]
                let s = mesh.vertices[Int(b)].position, t = mesh.vertices[Int(d)].position
                let wall = max(field[next].x, field[prev].x) >= p.position.y
                let reach: Float = wall && !separated ? 1 : 0.70710677
                var m = p.position + ((s - p.position) + (t - p.position)) * reach
                m.y = (s.y + t.y) * 0.5
                let c = vertex(m, p.uv)
                mesh.quad(a, b, c, d)
            }
            func shore(_ corners: SIMD4<Int>, mask: Int) {
                let count = mask.nonzeroBitCount
                if count == 1 || mask == 5 || mask == 10 {
                    for k in 0..<4 where mask & (1 << k) != 0 {
                        tip(corners[k], corners[(k + 1) & 3], corners[(k + 3) & 3], separated: count == 2)
                    }
                } else if count == 2 {
                    // Two wet neighbors, ordered from their first dry edge.
                    let k = (mask & ((mask << 1) | (mask >> 3))).trailingZeroBitCount
                    let a = corners[(k + 3) & 3], b = corners[k]
                    let c = cut(b, corners[(k + 1) & 3]), d = cut(a, corners[(k + 2) & 3])
                    mesh.quad(indices[a], indices[b], c, d)
                } else {
                    // Preserve a dry corner as a full quarter tile. A single
                    // diagonal between the two cuts would wet half its area.
                    let k = (15 ^ mask).trailingZeroBitCount
                    let dry = corners[k], a = corners[(k + 1) & 3], b = corners[(k + 2) & 3], c = corners[(k + 3) & 3]
                    let s = cut(c, dry), t = cut(a, dry)
                    let u = mesh.vertices[Int(s)], v = mesh.vertices[Int(t)]
                    let mid = (point(a) + point(c)) * 0.5
                    let center = vertex(V3(mid.x, (u.position.y + v.position.y) * 0.5, mid.y), (u.uv + v.uv) * 0.5)
                    mesh.quad(indices[b], indices[c], s, center)
                    mesh.quad(indices[b], center, t, indices[a])
                }
            }
            // Reconstruct only columns which share a vertical interval.
            // A residual film above a step must never pull a deep section
            // of water up the solid's side. Dry or disjoint portions simply
            // terminate at the cell boundary. This does not move any mass.
            func sections(_ corners: SIMD4<Int>) {
                var mask = 0
                for k in 0..<4 where indices[corners[k]] != .max { mask |= 1 << k }
                while mask != 0 {
                    var low = mask.trailingZeroBitCount
                    for k in 0..<4 where mask & (1 << k) != 0 && field[corners[k]].x < field[corners[low]].x {
                        low = k
                    }
                    let surface = field[corners[low]].x
                    var group = 1 << low
                    for k in 0..<4 where mask & (1 << k) != 0 {
                        let q = field[corners[k]]
                        if q.x - q.w < surface { group |= 1 << k }
                    }
                    // In a two-layer corner the visible step runs between
                    // its crossings, rather than along a square cell notch.
                    // Never take this shortcut across dry land or a saddle.
                    if detail && mask == 15 && (group.nonzeroBitCount == 1 || group.nonzeroBitCount == 3) {
                        let k = (group.nonzeroBitCount == 1 ? group : 15 ^ group).trailingZeroBitCount
                        let d = corners[k], a = corners[(k + 1) & 3], b = corners[(k + 2) & 3], c = corners[(k + 3) & 3]
                        let va = field[a], vb = field[b], vc = field[c]
                        if max(va.x - va.w, vb.x - vb.w, vc.x - vc.w) < min(va.x, vb.x, vc.x) {
                            let u = cut(a, d), v = cut(c, d)
                            let s = cut(d, a), t = cut(d, c)
                            mesh.triangle(indices[d], s, t)
                            mesh.triangle(indices[b], indices[c], v)
                            mesh.triangle(indices[b], v, u)
                            mesh.triangle(indices[b], u, indices[a])
                            return
                        }
                    }
                    if group == 15 {
                        let a = corners.x, b = corners.y, c = corners.z, d = corners.w
                        if abs(field[a].x - field[c].x) <= abs(field[b].x - field[d].x) {
                            mesh.quad(indices[a], indices[b], indices[c], indices[d])
                        } else { mesh.quad(indices[b], indices[c], indices[d], indices[a]) }
                    } else { shore(corners, mask: group) }
                    mask &= ~group
                }
            }
            // Split an interior edge only if both adjoining quads contain
            // one connected layer. Both faces use the very same midpoint,
            // leaving clipped coastlines and disjoint films untouched.
            var splits = [SIMD2<UInt32>](repeating: .init(repeating: .max), count: detail ? field.count : 0)
            func halfEdge(_ i: Int, _ step: Int) -> UInt32 {
                let j = i + step, slot = step == 1 ? 0 : 1
                if splits[i][slot] != .max { return splits[i][slot] }
                let delta = levels[j] - levels[i]
                if abs(delta) <= cell * 0.115 { return .max }
                let border = step == 1 ? i / width : i % width
                guard border > 1 && border < (step == 1 ? height : width) - 2 else { return .max }
                let across = step == 1 ? width : 1
                let a = field[i], b = field[j]
                let sill = max(a.x - a.w, b.x - b.w), low = min(a.x, b.x)
                func connected(_ offset: Int) -> Bool {
                    let c = field[i + offset], d = field[j + offset]
                    return max(sill, c.x - c.w, d.x - d.w) < min(low, c.x, d.x)
                }
                guard connected(-across) && connected(across) else { return .max }
                // Monotone Hermite interpolation. A change in slope sign
                // gives a horizontal tangent at the crest, with no overshoot.
                func tangent(_ k: Int, _ side: Int) -> Float {
                    let p = field[k], q = field[k + side]
                    if min(p.x, q.x) <= max(p.x - p.w, q.x - q.w) { return 0 }
                    let slope = side > 0 ? levels[k + side] - levels[k] : levels[k] - levels[k + side]
                    return delta * slope > 0 ? 2 * delta * slope / (delta + slope) : 0
                }
                let u = mesh.vertices[Int(indices[i])], v = mesh.vertices[Int(indices[j])]
                var p = 0.5 * (u.position + v.position)
                p.y += 0.125 * (tangent(i, -step) - tangent(j, step))
                let mid = vertex(p, (u.uv + v.uv) * 0.5)
                splits[i][slot] = mid
                return mid
            }
            func refine(_ i: Int, _ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> Bool {
                let h = V4(levels[i], levels[i + width], levels[i + width + 1], levels[i + 1])
                guard h.max() - h.min() > cell * 0.115 else { return false }
                let corners = SIMD4(a, b, c, d)
                let halves = SIMD4(halfEdge(i, width), halfEdge(i + width, 1), halfEdge(i + 1, width), halfEdge(i, 1))
                guard halves.min() != .max else { return false }
                let u = mesh.vertices[Int(a)], v = mesh.vertices[Int(b)], w = mesh.vertices[Int(c)], t = mesh.vertices[Int(d)]
                var p = 0.5 * (u.position + w.position)
                var sum: Float = 0
                for k in 0..<4 {
                    let h = halves[k]
                    sum += h == .max ? (mesh.vertices[Int(corners[k])].position.y +
                        mesh.vertices[Int(corners[(k + 1) & 3])].position.y) * 0.5 : mesh.vertices[Int(h)].position.y
                }
                p.y = sum * 0.25
                let center = vertex(p, (u.uv + v.uv + w.uv + t.uv) * 0.25)
                for k in 0..<4 {
                    let from = corners[k], to = corners[(k + 1) & 3], mid = halves[k]
                    if mid == .max { mesh.triangle(from, to, center) }
                    else {
                        mesh.triangle(from, mid, center)
                        mesh.triangle(mid, to, center)
                    }
                }
                return true
            }
            for z in 0..<(height - 1) {
                for i in (z * width)..<(z * width + width - 1) {
                    let a = indices[i], b = indices[i + width], c = indices[i + width + 1], d = indices[i + 1]
                    let va = field[i], vb = field[i + width], vc = field[i + width + 1], vd = field[i + 1]
                    let bed = max(va.x - va.w, vb.x - vb.w, vc.x - vc.w, vd.x - vd.w)
                    if max(a, b, c, d) == .max || bed >= min(va.x, vb.x, vc.x, vd.x) {
                        if min(a, b, c, d) != .max { sections(SIMD4(i, i + width, i + width + 1, i + 1)) }
                    } else if detail && z > 0 && z < height - 2 && i % width > 0 && i % width < width - 2 &&
                                refine(i, a, b, c, d) {
                        continue
                    } else if abs(field[i].x - field[i + width + 1].x) <= abs(field[i + width].x - field[i + 1].x) {
                        mesh.quad(a, b, c, d)
                    } else {
                        mesh.quad(b, c, d, a)
                    }
                }
            }
            // Accumulate area normals after clipping so steep shore edges do
            // not introduce a seam and dry elevations cannot bend the water.
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = Int(mesh.indices[i]), b = Int(mesh.indices[i + 1]), c = Int(mesh.indices[i + 2])
                let p = mesh.vertices[a].position
                let n = cross(mesh.vertices[b].position - p, mesh.vertices[c].position - p)
                mesh.vertices[a].normal += n
                mesh.vertices[b].normal += n
                mesh.vertices[c].normal += n
            }
            for i in mesh.vertices.indices { mesh.vertices[i].normal = normalized(mesh.vertices[i].normal) }
            return mesh.build()
        }
    }
}
