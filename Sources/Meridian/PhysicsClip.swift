import Foundation

/// The part of a shape's surface that faces a contact: one point of a ball,
/// the side line of a capsule or a cylinder, or a flat polygon. Points are on
/// the outer surface, relative to the first body's position.
struct ContactFace {
    var points = [D3]()
    /// Outward normal of a polygon's plane.
    var normal = D3.zero
    /// Which face of the shape this is; stable from one solve to the next.
    var face: ContactFeature = 0
    var polygon = false
}

/// Corners of the flat of a cylinder's cap, fixed in its own frame. Eight
/// are enough to stand on, and being fixed they name the same points every
/// tick.
private let rim: [(Double, Double)] = [
    (1, 0), (0.7071067811865476, 0.7071067811865476), (0, 1), (-0.7071067811865476, 0.7071067811865476),
    (-1, 0), (-0.7071067811865476, -0.7071067811865476), (0, -1), (0.7071067811865476, -0.7071067811865476)]

extension ConvexProxy {
    /// Surface facing the unit direction `d`.
    func feature(toward d: D3, into f: inout ContactFace) {
        f.points.removeAll(keepingCapacity: true)
        f.polygon = false
        f.face = 0
        f.normal = d
        switch core {
        case .point: f.points.append(origin + d * radius)
        case .segment(let h):
            f.points.append(origin - h + d * radius)
            f.points.append(origin + h + d * radius)
        case .box(let half):
            let l = basis.inverse(d), m = l.absolute
            let i = m.x >= max(m.y, m.z) ? 0 : (m.y >= m.z ? 1 : 2), j = (i + 1) % 3, k = (i + 2) % 3
            let s = l[i] < 0 ? -1.0 : 1.0
            // Counter-clockwise about the outward normal on either side.
            let c = origin + basis[i] * (s * half[i]), u = basis[j] * (s * half[j]), v = basis[k] * half[k]
            f.points.append(c - u - v)
            f.points.append(c + u - v)
            f.points.append(c + u + v)
            f.points.append(c - u + v)
            f.normal = basis[i] * s
            f.face = ContactFeature(i * 2 + (s < 0 ? 1 : 0))
            f.polygon = true
        case .cylinder(let axis, let half, let r):
            // The rim is rounded, so the flat of a cap is as wide as the
            // core and the straight of the side as long. A corner drawn
            // where a sharp rim would be lies outside the shape the
            // distance is measured to, and a can leaning on its rim would
            // be held off the surface by a point that is not there.
            var l = basis.inverse(d)
            if abs(l[axis]) >= 0.7 {
                let s = l[axis] < 0 ? -1.0 : 1.0
                let c = origin + basis[axis] * (s * (half + radius))
                let u = basis[(axis + 1) % 3] * (s * r), v = basis[(axis + 2) % 3] * r
                for (x, y) in rim { f.points.append(c + u * x + v * y) }
                f.normal = basis[axis] * s
                f.face = s < 0 ? 1 : 0
                f.polygon = true
            } else {
                l[axis] = 0
                let out = basis.rotate(l / l.norm)
                f.points.append(origin + out * (r + radius) - basis[axis] * half)
                f.points.append(origin + out * (r + radius) + basis[axis] * half)
                f.normal = out
                f.face = 2
            }
        case .hull(let hull):
            let index = hull.face(toward: basis.inverse(d)), face = hull.faces[index]
            for k in face.first..<(face.first + face.count) { f.points.append(origin + basis.rotate(hull.vertices[Int(hull.loops[k])])) }
            f.normal = basis.rotate(face.normal)
            f.face = ContactFeature(index)
            f.polygon = true
        case .triangle(let a, let b, let c):
            var n = (b - a).crossed(with: c - a)
            n /= n.norm
            let front = (n * d).sum() >= 0
            f.points.append(a)
            f.points.append(front ? b : c)
            f.points.append(front ? c : b)
            f.normal = front ? n : -n
            f.face = front ? 0 : 1
            f.polygon = true
        }
    }
}

/// Manifolds for every pair that the box and sphere routines do not cover.
/// The solver gives one axis and one pair of points. The faces of both
/// shapes along that axis are then clipped against one another, which gives
/// a broad contact all of its points in a single pass, enough to stack on.
struct ConvexContacts {
    var solver = ConvexSolver()
    /// Measurement only. False lets a point of a patch be deeper than its pair.
    var bounded = true
    /// Measurement only. False lets a point be a millimetre deeper than its
    /// pair, as the bound first allowed.
    var exact = true
    private var faceA = ContactFace(), faceB = ContactFace()
    private var outline = [D3](), clipped = [D3]()
    private var names = [UInt16](), clippedNames = [UInt16]()
    private var found = [PhysicsHit]()

    /// Append the contact of two convex shapes, if they touch. `margin`
    /// keeps a corner hovering just above a face in the manifold, and
    /// `skin` admits a pair a hair apart, which a sweep leaves behind.
    mutating func collide(_ a: ConvexProxy, _ b: ConvexProxy, scale: Double, margin: Double, skin: Double,
                          mean: Bool, into hits: inout [PhysicsHit]) {
        switch solver.separation(a, b, scale: scale) {
        case .apart(let distance, let normal, let onA, _):
            let depth = a.radius + b.radius - distance
            if depth >= -skin { manifold(a, b, normal: normal, depth: depth, onA: onA, margin: margin, mean: mean, into: &hits) }
        case .overlapping(let simplex):
            if let p = solver.penetration(a, b, from: simplex, scale: scale) {
                manifold(a, b, normal: p.normal, depth: p.depth + a.radius + b.radius, onA: p.onA, margin: margin,
                         mean: mean, into: &hits)
            } else {
                // Two cores without volume passing through one another:
                // deeper than both radii, and no axis is better than another.
                var n = a.origin - b.origin
                let length = n.norm
                n = length > 0 ? n / length : D3(0, 1, 0)
                manifold(a, b, normal: n, depth: a.radius + b.radius, onA: a.origin, margin: margin, mean: mean, into: &hits)
            }
        }
    }

    /// `onA` is the witness on A's core; its surface lies a radius towards B.
    /// Without `witness`, a pair whose faces do not overlap adds nothing.
    mutating func manifold(_ a: ConvexProxy, _ b: ConvexProxy, normal n: D3, depth: Double, onA: D3,
                           margin: Double, mean: Bool, witness: Bool = true, into hits: inout [PhysicsHit]) {
        a.feature(toward: -n, into: &faceA)
        b.feature(toward: n, into: &faceB)
        let tag = a.tag | b.tag
        // Moving the pair apart by its depth along the axis separates the
        // two shapes, so no point of the patch can need to go further. A
        // point is measured along the axis to the plane of the reference
        // face, and where that face leans away from the axis the distance
        // grew without limit: a corner 20 cm under the plane of a cap that
        // leant 80° was reported a metre deep, and the position pass threw
        // the pair apart.
        //
        // Nothing is left over the pair's depth. A millimetre was, on the
        // grounds that no resting patch reaches it, but a resting patch has
        // no need to: the position pass takes out 0.85 of each point, so a
        // point reported more than a sixth deeper than its pair can be
        // moved out by more than the whole overlap. A shin lying over the
        // edge of a torso was 0.245 mm into it, its one point was reported
        // 0.313 mm deep against the plane of the torso's face, and the pass
        // left the two 0.014 mm apart. The next slice found no contact, the
        // shin fell for that slice, struck in the one after, and was parted
        // again: every other substep, for as long as it lay there.
        let most = bounded ? (exact ? depth : depth + 0.001) : .infinity
        found.removeAll(keepingCapacity: true)
        var patch = false
        if faceA.points.count > 1 && faceB.points.count > 1 {
            if faceA.polygon || faceB.polygon {
                // Clip against the face that lies flatter across the axis:
                // A's, unless B's is clearly flatter. Two faces resting on
                // one another are equally flat to within rounding, and a
                // choice that followed the rounding would rename every
                // point of the patch from tick to tick.
                let first = faceA.polygon && (!faceB.polygon
                    || abs((faceA.normal * n).sum()) >= abs((faceB.normal * n).sum()) - 0.01)
                clip(reference: first ? faceA : faceB, incident: first ? faceB : faceA, out: first ? -n : n, normal: n,
                     margin: margin, most: most, tag: tag | (first ? 1 << 29 : 0))
                patch = faceA.polygon && faceB.polygon
            } else {
                lines(n, margin: margin, most: most, tag: tag)
            }
        }
        if found.isEmpty {
            guard witness else { return }
            let arm = onA + n * (depth * 0.5 - a.radius)
            hits.append(PhysicsHit(normal: n, arm: arm, depth: depth, feature: tag | faceA.face << 8 | faceB.face))
            return
        }
        if mean && patch && found.count >= 3 {
            var arm = D3.zero, sum = 0.0
            for hit in found {
                arm += hit.arm
                sum += hit.depth
            }
            let count = Double(found.count)
            hits.append(PhysicsHit(normal: n, arm: arm / count, depth: sum / count, meanSupport: true,
                                   feature: found[0].feature | 0xfff))
        }
        hits.append(contentsOf: found)
    }

    /// Cut the incident face down to the prism over the reference face and
    /// keep what lies at or below its plane. Each surviving point is named by
    /// the two lines that cross there: edges of the incident face are 0...31
    /// and sides of the reference face 32...63.
    private mutating func clip(reference: ContactFace, incident: ContactFace, out: D3, normal: D3,
                               margin: Double, most: Double, tag: ContactFeature) {
        let m = reference.normal, facing = (out * m).sum()
        guard facing > 0.2 else { return }
        let ring = reference.points, count = incident.points.count
        outline.removeAll(keepingCapacity: true)
        names.removeAll(keepingCapacity: true)
        outline.append(contentsOf: incident.points)
        if incident.polygon {
            for k in 0..<count { names.append(UInt16(((k + count - 1) % count) & 31) << 6 | UInt16(k & 31)) }
        } else {
            // Ends of a line: both sides of each name are the end itself.
            names.append(0)
            names.append(1 << 6 | 1)
        }
        for k in ring.indices {
            let side = (ring[(k + 1) % ring.count] - ring[k]).crossed(with: m), plane = UInt16(32 + (k & 31))
            clipped.removeAll(keepingCapacity: true)
            clippedNames.removeAll(keepingCapacity: true)
            guard var previous = outline.last, var edge = names.last.map({ $0 & 63 }) else { return }
            var distance = ((previous - ring[k]) * side).sum()
            if !incident.polygon {
                // An open line has no edge returning from its last point.
                previous = outline[0]
                edge = names[0] & 63
                distance = ((previous - ring[k]) * side).sum()
                if distance <= 0 { clipped.append(previous); clippedNames.append(names[0]) }
                for i in 1..<outline.count {
                    let next = ((outline[i] - ring[k]) * side).sum()
                    if (distance > 0) != (next > 0) {
                        clipped.append(previous + (outline[i] - previous) * (distance / (distance - next)))
                        clippedNames.append(distance > 0 ? plane << 6 | (names[i] & 63) : edge << 6 | plane)
                    }
                    if next <= 0 { clipped.append(outline[i]); clippedNames.append(names[i]) }
                    previous = outline[i]
                    edge = names[i] & 63
                    distance = next
                }
            } else {
                for (point, name) in zip(outline, names) {
                    let next = ((point - ring[k]) * side).sum()
                    if (distance > 0) != (next > 0) {
                        clipped.append(previous + (point - previous) * (distance / (distance - next)))
                        clippedNames.append(distance > 0 ? plane << 6 | edge : edge << 6 | plane)
                    }
                    if next <= 0 { clipped.append(point); clippedNames.append(name) }
                    previous = point
                    edge = name & 63
                    distance = next
                }
            }
            swap(&outline, &clipped)
            swap(&names, &clippedNames)
        }
        let kind: ContactFeature = incident.polygon ? 1 : 2
        let pair = tag | kind << 30 | (reference.face & 0xff) << 20 | (incident.face & 0xff) << 12
        for (point, name) in zip(outline, names) {
            // Distance to travel along the axis to reach the reference plane.
            let depth = min(most, ((ring[0] - point) * m).sum() / facing)
            if depth < -margin { continue }
            found.append(PhysicsHit(normal: normal, arm: point + out * (depth * 0.5), depth: depth,
                                    feature: pair | ContactFeature(name)))
        }
        guard found.count > 8 else { return }
        let chosen = ContactPatch.spread(found, normal: m).map { found[$0] }
        found.removeAll(keepingCapacity: true)
        found.append(contentsOf: chosen)
    }

    /// Two side lines. Crossed, they meet at one point and the witness
    /// stands. Parallel, they share a stretch and both its ends carry load.
    private mutating func lines(_ n: D3, margin: Double, most: Double, tag: ContactFeature) {
        let a = faceA.points[0], da = faceA.points[1] - a, b = faceB.points[0], db = faceB.points[1] - b
        let la = (da * da).sum(), lb = (db * db).sum()
        guard la > 0, lb > 0, da.crossed(with: db).norm <= 0.05 * (la * lb).squareRoot() else { return }
        let s0 = ((b - a) * da).sum() / la, s1 = ((b + db - a) * da).sum() / la
        let low = max(0, min(s0, s1)), high = min(1, max(s0, s1))
        guard high - low > 1e-9 else { return }
        let pair = tag | 3 << 30 | (faceA.face & 0xff) << 20 | (faceB.face & 0xff) << 12
        // An end of A, or the end of B that cut the stretch short.
        let ends: [(Double, ContactFeature)] = [(low, low > 0 ? (s0 < s1 ? 2 : 3) : 0), (high, high < 1 ? (s0 < s1 ? 3 : 2) : 1)]
        for (s, name) in ends {
            let p = a + da * s
            let q = b + db * min(1, max(0, ((p - b) * db).sum() / lb))
            let depth = min(most, ((q - p) * n).sum())
            if depth < -margin { continue }
            found.append(PhysicsHit(normal: n, arm: p + n * (depth * 0.5), depth: depth, feature: pair | name))
        }
    }
}
