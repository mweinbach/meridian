import Foundation

/// Broad phase over both poses. A single tree per nearby sheet is shared
/// across all controls, edge samples and guide knots of the wearer.
struct WearableSweep {
    let sheet: WearableSurface
    let tree: RayBVH

    init(_ sheet: WearableSurface) {
        self.sheet = sheet
        if sheet.maxTravel == 0 {
            tree = sheet.tree.tree
            return
        }
        var items = [RayPrimitive]()
        items.reserveCapacity(sheet.tree.triangles.count)
        for (i, face) in sheet.tree.triangles.enumerated() {
            var box = RayBounds()
            for j in 0..<3 {
                let k = Int(face[j]), p = sheet.tree.positions[k]
                box.include(p)
                box.include(p - sheet.travel[k])
            }
            items.append(RayPrimitive(box: box, index: i))
        }
        tree = RayBVH(&items, leafSize: 4)
    }

    /// Conservative advancement against a *moving* triangle. The maximum
    /// relative vertex speed bounds how quickly any point can close the gap.
    /// Preserve the entered side and carry that material point to tick end.
    func touch(from a: V3, to b: V3, skin: Float, solve: WearableSolve,
               excluding: ((SIMD3<Int32>) -> Bool)? = nil) -> WearableHit? {
        let gap = skin + sheet.padding, delta = b - a
        let radius = 0.5 * length(delta) + gap
        var limit = radius * radius, best: WearableHit?
        var earliest: Float = 2, winner = Int.max, remaining = 48
        tree.visit(near: (a + b) * 0.5, limit: &limit) { index, budget in
            guard remaining > 0 else {
                if budget >= 0 { solve.report.truncated += 1 }
                budget = -1
                return
            }
            remaining -= 1
            solve.report.faceTests += 1
            let face = sheet.tree.triangles[index]
            if excluding?(face) == true { return }
            let (x, y, z) = sheet.tree.corners(index)
            let u = sheet.travel[Int(face.x)], v = sheet.travel[Int(face.y)], w = sheet.travel[Int(face.z)]
            let speed = max(length(delta - u), length(delta - v), length(delta - w))
            var t: Float = 0
            for attempt in 0...12 {
                // Keep a discrete endpoint test if conservative advancement
                // exhausts its iterations on a very shallow approach.
                if attempt == 12 {
                    solve.report.truncated += 1
                    if earliest < 1 { return }
                    t = 1
                }
                let p = a + delta * t, left = 1 - t
                let l = x - u * left, m = y - v * left, r = z - w * left
                let (weights, distance) = TriangleGrid.closest(p, l, m, r)
                let separation = distance - gap
                if separation > 1e-6 {
                    guard speed > 0 else { return }
                    t += separation / speed
                    if t > min(1, earliest) { return }
                    continue
                }
                let step = u * weights.x + v * weights.y + w * weights.z
                let end = x * weights.x + y * weights.y + z * weights.z
                // Interior hits need the exact face normal. Subtracting two nearly
                // coincident world points here produces false tangential impulses.
                let faceNormal = normalized(cross(m - l, r - l))
                var n = faceNormal
                if distance > 1e-6 {
                    let offset = p - (end - step * left)
                    if weights.min() > 0 && faceNormal != .zero {
                        if dot(offset, faceNormal) < 0 { n = -n }
                    } else {
                        n = normalized(offset)
                    }
                }
                if t == 0, excluding == nil, let band = solve.band {
                    // Two fitted bands can start on the very same skinned
                    // surface. Resolve this ambiguity towards the exterior,
                    // independent of winding and the order of the entities.
                    let anchor = band.center + V3(solve.origin - sheet.origin)
                    let arm = p - anchor
                    let radial = arm - band.up * dot(arm, band.up)
                    if dot(radial, n) < 0 { n = -n }
                } else if distance <= 1e-6 && dot(delta - step, n) > 0 { n = -n }
                let depth = gap - dot(b - end, n)
                guard n != .zero, depth > 0, t <= earliest else { return }
                if t == earliest, let best {
                    if best.depth > depth || (best.depth == depth && index >= winner) { return }
                }
                earliest = t
                winner = index
                best = WearableHit(normal: n, step: step, depth: depth, friction: solve.friction * sheet.friction,
                                   triangle: index, weights: weights)
                return
            }
        }
        if best != nil && earliest > 0 && earliest < 1 { solve.report.sweeps += 1 }
        return best
    }
}

extension RigidBody {
    /// Transform both ends of the particle path into the prop's final frame.
    /// Translation is exact even when neither endpoint overlaps. Subdivide
    /// the arc of a spinning fixture, never the rigid integration itself.
    func wearableTouch(from a: D3, to b: D3, skin: Double, origin: D3, solve: WearableSolve) -> WearableHit? {
        let slide = motion.linear * Game.timeStep
        let reach = radius > 0 ? radius : half.norm
        let arm = a - position + slide
        let span = (b - position - arm).norm
        guard (b - position).norm <= reach + skin + span else { return nil }
        let turn = motion.angular * Game.timeStep
        let arc = turn.norm * (reach / max(skin * 2, 0.0001)).squareRoot()
        // Long translations already use a full segment sweep. A few shorter
        // intervals also resolve a grazing hit on a narrow side or corner.
        let width = max(skin, half.min())
        let sections = min(4, span / (width * 2))
        let steps = Int(min(8, max(1, arc, sections).rounded(.up)))
        if arc > 8 { solve.report.truncated += 1 }
        func relative(_ t: Double) -> D3 {
            let v = arm + (b - position - arm) * t
            if turn == .zero { return position + v }
            return position + Quaternion(rotationVector: turn * (1 - t)).rotate(v)
        }
        var start = relative(0)
        let mesh = triangleSurface
        for j in 1...steps {
            let end = j == steps ? b : relative(Double(j) / Double(steps))
            var normal = D3.zero, depth = 0.0
            if let mesh {
                if let hit = meshTouch(mesh, from: start, to: end, skin: skin) {
                    normal = hit.normal
                    depth = (hit.point - b).projected(on: normal)
                }
            } else {
                let sample = surface(at: end)
                if sample.distance <= skin + (end - start).norm {
                    if let touch = firstTouch(from: start, to: end, skin: skin) {
                        let p = start + (end - start) * touch.fraction
                        let nearest = surface(at: p)
                        if nearest.distance <= skin + 1e-6 {
                            normal = touch.normal
                            depth = skin - nearest.distance + (p - b).projected(on: normal)
                        }
                    }
                    if depth <= 0 && sample.distance < skin {
                        normal = sample.normal
                        depth = skin - sample.distance + (end - b).projected(on: normal)
                    }
                }
            }
            if depth > 0 {
                let at = b + normal * (depth - skin)
                let travel = motion.velocity(at: at - position) * Game.timeStep
                if span > skin || steps > 1 { solve.report.sweeps += 1 }
                var hit = WearableHit(normal: V3(normal), step: V3(travel), depth: Float(depth),
                                      friction: solve.friction * material.friction)
                if let prop = solve.owners[id] {
                    hit.prop = prop
                    hit.arm = at - (prop.body.position - origin)
                }
                return hit
            }
            start = end
        }
        return nil
    }
}
