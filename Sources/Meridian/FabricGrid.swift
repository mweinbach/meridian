import Foundation

/// Material-space geometry shared by all ticks of a physical sheet. Every
/// triangle contributes one third of its rest mass to each of its vertices.
struct FabricGrid {
    typealias Points = UnsafeMutableBufferPointer<ClothMotion.Particle>

    struct Triangle {
        // The right angle is at a. The two legs follow U and V.
        let a, b, c: Int
    }

    private struct Yarn {
        let start, stride: Int
        let length, compliance: Float
    }

    private struct TensionRow {
        var direction = V3.zero
        var factor: Float = 0
        var rhs: Float = 0
    }

    private struct Bend {
        let a, b, c: Int
        let compliance: Float
    }

    let material: FabricSettings
    let side: Int
    let spacing: V2
    let triangles: [Triangle]
    let pins: [Int]
    /// Inverse mass in units of one third of a triangle. Factoring out the
    /// common mass lets a change in retained water affect every constraint.
    let weight: [Float]
    private let yarns: [Yarn]
    private let bends: [Bend]
    private let folds: [FabricFold]
    var hasRestProfile: Bool { !folds.isEmpty }

    init(material: FabricSettings, recipe: ShapeRecipe, scale: V3, fixed: [Bool], seam: ClothSettings.Pins) {
        self.material = material
        let n = recipe.segments, width = n + 1
        side = width
        let dx = 2 * recipe.radius * scale.x / Float(n), dz = recipe.height * scale.z / Float(n)
        spacing = V2(dx, dz)
        pins = fixed.indices.filter { fixed[$0] }
        var yarns = [Yarn](), bends = [Bend](), triangles = [Triangle]()
        var folds = [FabricFold]()
        let crosswise = FabricFold.turns(material.foldProfile, segments: n)
        let lengthwise = FabricFold.turns(material.dropProfile, segments: n)
        let transverse = seam == .left ? width : 1
        var count = [Float](repeating: 0, count: fixed.count)
        bends.reserveCapacity(2 * (n - 1) * width)
        triangles.reserveCapacity(2 * n * n)

        func strip(_ start: Int, stride: Int, across: Int, length: Float, compliance: Float) {
            guard !(0...n).allSatisfy({ fixed[start + $0 * stride] }) else { return }
            // Compliance grows with length and shrinks with strip width.
            // The cell area in the common mass cancels that width. An outer
            // strip represents just half the width of an interior one.
            let area = length * length * (across == 0 || across == n ? 2 : 1)
            yarns.append(Yarn(start: start, stride: stride, length: length, compliance: compliance * area))
            let bend = material.bendCompliance * area * (100 * length * length)
            let turns = stride == transverse ? crosswise : lengthwise
            if !turns.isEmpty && (stride != transverse || across > 0) {
                // Ease the crosswise turn in below a straight sewn edge.
                // The first strip uses its next neighbor as the hinge, so
                // reverse the axis to keep front-facing bends consistent.
                let t = stride == transverse ? saturate(3 * Float(across) / Float(n)) : 1
                let direction = stride == 1 ? Float(1) : -1
                let amount = t * t * (3 - 2 * t) * (across == 0 ? -direction : direction)
                let hinge = (stride == 1 ? width : 1) * (across == 0 ? 1 : -1)
                for j in 1..<n {
                    let i = start + j * stride
                    folds.append(FabricFold(a: i - stride, b: i, c: i + stride, hinge: i + hinge,
                                            length: length, turn: turns[j - 1] * amount, compliance: bend))
                }
                return
            }
            for j in 2...n {
                let i = start + j * stride
                bends.append(Bend(a: i - 2 * stride, b: i - stride, c: i, compliance: bend))
            }
        }
        func face(_ a: Int, _ b: Int, _ c: Int) {
            triangles.append(Triangle(a: a, b: b, c: c))
            count[a] += 1
            count[b] += 1
            count[c] += 1
        }
        for i in 0...n {
            strip(i * width, stride: 1, across: i, length: dx, compliance: material.weftCompliance)
            strip(i, stride: width, across: i, length: dz, compliance: material.warpCompliance)
        }
        for row in 1...n {
            for column in 1...n {
                let i = row * width + column
                // Match ShapeRecipe.plane's diagonal and winding.
                face(i - 1, i, i - width - 1)
                face(i - width, i - width - 1, i)
            }
        }
        self.yarns = yarns
        self.bends = bends
        self.folds = folds
        self.triangles = triangles
        weight = count.indices.map { fixed[$0] ? 0 : 1 / count[$0] }
    }

    /// Consecutive stretch constraints share just one particle. Their XPBD
    /// system is tridiagonal, so a forward elimination and back substitution
    /// carry tension all the way to the seam in linear time. This prevents
    /// long, finely tessellated flags stretching like springs in a gust.
    private func tension(_ k: Int, _ points: Points, massScale: Float,
                         rows: inout [TensionRow], lambda: inout [Float]) {
        let yarn = yarns[k], n = side - 1, base = k * n
        let alpha = yarn.compliance * massScale
        var previous = TensionRow(), inverse: Float = 0
        for j in 0..<n {
            let a = yarn.start + j * yarn.stride, b = a + yarn.stride
            let delta = points[b].point - points[a].point
            let size = length(delta)
            let direction = size > 1e-12 ? delta / size : normalized(points[b].prior - points[a].prior)
            let coupling = -weight[a] * dot(previous.direction, direction)
            let factor = coupling * inverse
            let diagonal = weight[a] + weight[b] + alpha - coupling * factor
            // A perfectly straight, inextensible yarn pinned at both ends
            // has a redundant last equation. Leave that multiplier alone.
            inverse = diagonal > 1e-6 ? 1 / diagonal : 0
            let rhs = yarn.length - size - alpha * lambda[base + j] - coupling * previous.rhs
            previous = TensionRow(direction: direction, factor: factor, rhs: rhs * inverse)
            rows[j] = previous
        }
        var remainder: Float = 0
        for j in (0..<n).reversed() {
            let row = rows[j], change = row.rhs - remainder
            remainder = row.factor * change
            lambda[base + j] += change
            let a = yarn.start + j * yarn.stride, b = a + yarn.stride
            points[a].point -= row.direction * (change * weight[a])
            points[b].point += row.direction * (change * weight[b])
        }
    }

    /// XPBD accumulates one multiplier per constraint *within* a substep.
    /// Lambda' = (sum(w |grad C|²) lambda - C) / (sum(w |grad C|²) + alpha / h²).
    /// Position updates use only the change in lambda, so extra iterations
    /// improve convergence without repeatedly reapplying elastic stiffness.
    func solve(_ points: Points, density: Float, dt: Float, projectContacts: (Bool) -> Void) {
        let massScale = density / (6 * dt * dt)
        let cellArea = spacing.x * spacing.y
        let shearScale = 1 / cellArea.squareRoot()
        let shearAlpha = 2 * material.shearCompliance * cellArea * massScale
        var rows = [TensionRow](repeating: TensionRow(), count: side - 1)
        var stretch = [Float](repeating: 0, count: yarns.count * (side - 1))
        var shear = [Float](repeating: 0, count: triangles.count)
        var bend = [V3](repeating: .zero, count: bends.count)
        var fold = [Float](repeating: 0, count: folds.count)

        func solveTension(forward: Bool) {
            for index in yarns.indices {
                let k = forward ? index : yarns.count - 1 - index
                tension(k, points, massScale: massScale, rows: &rows, lambda: &stretch)
            }
        }
        for pass in 0..<6 {
            let forward = pass.isMultiple(of: 2)
            let finishWithTension = hasRestProfile && pass == 5
            if !finishWithTension { solveTension(forward: forward) }

            // Orthogonal yarns resist angular change. Unlike two diagonal
            // springs, this does not penalize a pure warp or weft extension.
            for index in triangles.indices {
                let k = forward ? index : triangles.count - 1 - index
                let face = triangles[k], a = face.a, b = face.b, c = face.c
                let u = points[b].point - points[a].point
                let v = points[c].point - points[a].point
                let gb = v * shearScale, gc = u * shearScale, ga = -(gb + gc)
                let sum = weight[a] * dot(ga, ga) + weight[b] * dot(gb, gb) + weight[c] * dot(gc, gc)
                guard sum > 0 else { continue }
                let next = (sum * shear[k] - dot(u, gb)) / (sum + shearAlpha)
                let change = next - shear[k]
                points[a].point += ga * (change * weight[a])
                points[b].point += gb * (change * weight[b])
                points[c].point += gc * (change * weight[c])
                shear[k] = next
            }

            // A second difference along the yarn measures curvature even
            // close to flat, where a two-cell distance has almost no gradient.
            for index in bends.indices {
                let k = forward ? index : bends.count - 1 - index
                let strip = bends[k], a = strip.a, b = strip.b, c = strip.c
                let curvature = (points[a].point - points[b].point) + (points[c].point - points[b].point)
                let sum = weight[a] + 4 * weight[b] + weight[c]
                let next = (bend[k] * sum - curvature) / (sum + strip.compliance * massScale)
                let change = next - bend[k]
                points[a].point += change * weight[a]
                points[b].point -= change * (2 * weight[b])
                points[c].point += change * weight[c]
                bend[k] = next
            }
            for index in folds.indices {
                let k = forward ? index : folds.count - 1 - index
                folds[k].solve(points, weight: weight, massScale: massScale, lambda: &fold[k])
            }
            // A fold can sweep through several neighboring cells on a sharp
            // turn. Give its separation impulse two passes to travel down the
            // yarns. Finish with tension before the final rigid-body contacts.
            if material.selfCollision && pass == (hasRestProfile ? 3 : 5) { separateFolds(points) }
            if finishWithTension { solveTension(forward: forward) }
            projectContacts(pass == 5)
        }
    }
}
