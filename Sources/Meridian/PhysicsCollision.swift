import Foundation

/// Keep all contact geometry relative to A. In particular, never build world-space
/// vertices and subtract two astronomical coordinates to get a short moment arm.
struct PhysicsHit {
    let normal: D3
    let arm: D3
    let depth: Double
    var meanSupport = false
    /// Which features of the two shapes met. See `ContactFeature`.
    var feature: ContactFeature = 0
}

extension Basis {
    subscript(_ axis: Int) -> D3 { axis == 0 ? x : (axis == 1 ? y : z) }
}

private extension RigidBody {
    func support(_ direction: D3) -> Double {
        half.projected(on: basis.inverse(direction).absolute)
    }

    func edgeCenter(_ index: Int, toward direction: D3) -> D3 {
        var offset = D3.zero
        for i in 0..<3 where i != index {
            offset += basis[i] * copysign(half[i], direction.projected(on: basis[i]))
        }
        return offset
    }

    /// Two bits naming which of the four parallel edges `edgeCenter` chose.
    func edge(_ index: Int, toward direction: D3) -> ContactFeature {
        var bits: ContactFeature = 0
        for i in 0..<3 where i != index {
            bits = bits << 1 | (direction.projected(on: basis[i]) < 0 ? 1 : 0)
        }
        return bits
    }
}

/// The first six axes are face normals. The other nine come from edge pairs.
/// For a sweep, also intersect the time intervals on all fifteen axes.
private struct BoxTest {
    var normal = D3.zero
    var depth = Double.infinity
    var feature = 0
    var entry = -Double.infinity, exit = 1.0

    // A purely relative edge bias vanishes at rest when penetration is almost
    // zero. Keep a face patch coherent through submillimetre tilt and drift.
    var margin = 0.0

    mutating func overlaps(_ a: RigidBody, _ b: RigidBody, _ delta: D3, travel: D3 = .zero, paired: Bool = false) -> Bool {
        margin = min(0.001, 0.005 * min(a.half.min(), b.half.min()))
        let keep = paired ? min(ContactPatch.persistenceSkin, margin * 0.5) : 0
        for i in 0..<15 {
            let axis: D3
            if i < 6 {
                axis = i < 3 ? a.basis[i] : b.basis[i - 3]
            } else {
                let cross = a.basis[(i - 6) / 3].crossed(with: b.basis[i % 3])
                let length = cross.norm
                if length < 1e-8 { continue }
                axis = cross / length
            }
            let center = delta.projected(on: axis)
            let width = a.support(axis) + b.support(axis)
            let overlap = width - abs(center)
            if travel != .zero {
                let speed = travel.projected(on: axis)
                if speed != 0 {
                    let t = (-width - center) / speed, u = (width - center) / speed
                    entry = max(entry, min(t, u))
                    exit = min(exit, max(t, u))
                    if entry > exit || exit < 0 { return false }
                } else if overlap < 0 { return false }
            } else if overlap < -keep { return false }
            // Prefer a face manifold over an almost parallel edge contact.
            if overlap < (i < 6 ? depth : depth * 0.99 - margin) {
                depth = overlap
                normal = center < 0 ? -axis : axis
                feature = i
            }
        }
        return true
    }
}

private func closestPoint(_ point: D3, half: D3) -> D3 {
    var result = point
    for i in 0..<3 { result[i] = min(half[i], max(-half[i], point[i])) }
    return result
}

/// Continuous translation test for broad-phase pairs that could cross a contact
/// in one substep. Return a fraction of `duration`, or 1 for an unobstructed sweep.
func physicsSweep(_ a: RigidBody, _ b: RigidBody, duration: Double, claims: Bool = true) -> Double {
    if a.shape != nil || b.shape != nil {
        var sweep = ShapeSweep(a, b, duration: duration, claims: claims)
        return sweep.fraction(a, b)
    }
    let delta = a.position - b.position
    let travel = (a.motion.linear - b.motion.linear) * duration
    let feature = min(a.half.min(), b.half.min())
    if travel.projected(on: travel) < feature * feature * 0.25 { return 1 }
    // Advance very slightly into the surface so exact grazing doesn't jitter
    // between two sides of a separating plane due to rounding.
    let epsilon = min(1e-5, feature * 1e-4 / travel.norm)
    if a.radius == 0 && b.radius == 0 {
        var test = BoxTest()
        guard test.overlaps(a, b, delta, travel: travel) else { return 1 }
        if test.entry <= 0 && travel.projected(on: test.normal) >= -feature * 1e-4 { return 1 }
        return min(1, max(0, test.entry) + epsilon)
    }
    if a.radius > 0 && b.radius > 0 {
        let approach = -delta.projected(on: travel)
        guard approach > 0 else { return 1 }
        let radius = a.radius + b.radius
        let gap = delta.projected(on: delta) - radius * radius
        if gap <= 0 && approach < feature * radius * 1e-4 { return 1 }
        let determinant = approach * approach - travel.projected(on: travel) * gap
        guard determinant >= 0 else { return 1 }
        return min(1, max(0, gap / (approach + determinant.squareRoot())) + epsilon)
    }
    // Cast the sphere against the rounded box, advancing to its closest tangent
    // plane. A slab test against the enlarged box would snag on empty corners.
    let box = a.radius == 0 ? a : b
    let point = box.basis.inverse(a.radius == 0 ? -delta : delta)
    let direction = box.basis.inverse(a.radius == 0 ? -travel : travel)
    let radius = a.radius + b.radius
    var t = 0.0
    for _ in 0..<16 {
        let p = point + direction * t
        let diff = p - closestPoint(p, half: box.half)
        let distance = diff.norm
        if distance == 0 { return epsilon }
        let closing = -diff.projected(on: direction) / distance
        guard closing > 0 else { return 1 }
        let gap = distance - radius
        if t == 0 && gap <= 0 && closing < feature * 1e-4 { return 1 }
        if gap <= radius * 1e-9 { break }
        t += gap / closing
        if t >= 1 { return 1 }
    }
    return min(1, t + epsilon)
}

struct ContactPatch {
    var hits = [PhysicsHit]()
    private var polygon = [D3](), clipped = [D3]()
    /// Each polygon vertex is where two lines cross: the edge arriving and the
    /// edge leaving, three bits each. 0...3 are the incident face's own edges
    /// and 4...7 the reference side planes. The pair survives small motion,
    /// where a position or an array index would not.
    private var corners = [UInt8](), clippedCorners = [UInt8]()
    /// Scratch for every shape but boxes and spheres.
    var convex = ConvexContacts()
    var candidates = [Int32]()
    /// Maximum persistence skin (m) retained for an awake dynamic-dynamic
    /// box-box or non-mesh convex pair that already holds a kept contact load
    /// (`PhysicsChange.paired`). Also capped at half the pair's `margin` so
    /// clipped manifolds keep the closest vertices even on thin shapes.
    static let persistenceSkin = 0.0001
    /// With `claimed`: a contact at a ridge or a peak of a mesh that no
    /// triangle claims is kept. See `TriangleMesh.unclaimed`.
    var claims = true

    /// If `feature` is the centroid `meanSupport` row (`0x7f`) of a box-box
    /// face patch (not an edge-edge contact, bit 20), return its encoded
    /// reference-face index (`0...2` on A, `3...5` on B).
    static func boxReferenceFace(of feature: ContactFeature) -> Int? {
        guard (feature & (1 << 20)) == 0, (feature & 0x7f) == 0x7f else { return nil }
        let face = Int(feature >> 11) & 7
        return face < 6 ? face : nil
    }

    mutating func intersect(_ a: RigidBody, _ b: RigidBody, paired: Bool = false, previousFace: Int? = nil) {
        hits.removeAll(keepingCapacity: true)
        if a.shape != nil || b.shape != nil { return general(a, b, paired: paired) }
        let delta = a.position - b.position
        if a.radius > 0 && b.radius > 0 {
            let distance = delta.norm
            let depth = a.radius + b.radius - distance
            guard depth >= 0 else { return }
            let normal = distance > 0 ? delta / distance : D3(0, 1, 0)
            hits.append(PhysicsHit(normal: normal, arm: normal * (depth * 0.5 - a.radius), depth: depth))
        } else if a.radius > 0 || b.radius > 0 {
            let box = a.radius == 0 ? a : b
            let radius = a.radius + b.radius
            let center = box.basis.inverse(a.radius == 0 ? -delta : delta)
            let diff = center - closestPoint(center, half: box.half)
            let distance = diff.norm
            guard distance <= radius else { return }
            let normal: D3, depth: Double
            if distance > 0 {
                normal = box.basis.rotate(diff / distance)
                depth = radius - distance
            } else {
                let gap = box.half - center.absolute
                let i = gap.x <= min(gap.y, gap.z) ? 0 : (gap.y <= gap.z ? 1 : 2)
                normal = box.basis[i] * copysign(1, center[i])
                depth = radius + gap[i]
            }
            let arm = normal * (depth * 0.5 - radius)
            hits.append(PhysicsHit(normal: a.radius == 0 ? -normal : normal,
                                   arm: a.radius == 0 ? arm - delta : arm, depth: depth))
        } else {
            var test = BoxTest()
            guard test.overlaps(a, b, delta, paired: paired) else { return }
            if test.feature < 6 {
                faceContacts(a, b, delta, test, previousFace: previousFace)
            } else {
                let i = (test.feature - 6) / 3, j = test.feature % 3
                let x = a.basis[i], y = b.basis[j]
                let p = a.edgeCenter(i, toward: -test.normal)
                let q = b.edgeCenter(j, toward: test.normal) - delta
                let u = (q - p).projected(on: x), v = (q - p).projected(on: y)
                let d = x.projected(on: y)
                let s = (u - d * v) / max(1e-16, 1 - d * d)
                let t = min(b.half[j], max(-b.half[j], d * min(a.half[i], max(-a.half[i], s)) - v))
                let one = p + x * min(a.half[i], max(-a.half[i], d * t + u))
                let two = q + y * t
                let feature = 1 << 20 | ContactFeature(test.feature) << 4
                    | a.edge(i, toward: -test.normal) << 2 | b.edge(j, toward: test.normal)
                hits.append(PhysicsHit(normal: test.normal, arm: (one + two) * 0.5, depth: test.depth, feature: feature))
            }
        }
    }

    /// Clip the incident face against the four sides of the reference face.
    /// A broad flat contact needs a polygon to resist tipping, not one support point.
    /// With `previousFace` (`PhysicsChange.stacked`), retain the prior slice's
    /// reference face (`0...5`) when its axis stays within `0.01` cosine of the
    /// SAT normal (matching `PhysicsClip.swift`'s hysteresis) and the clipped
    /// patch still keeps at least three corners plus its centroid row (`>= 4`
    /// hits). This stops sub-millimetre tilt differences from swapping A and B
    /// as the reference face and renaming every cached feature.
    private mutating func faceContacts(_ a: RigidBody, _ b: RigidBody, _ delta: D3, _ test: BoxTest,
                                       previousFace: Int? = nil) {
        let satFirst = test.feature < 3, satAxis = test.feature % 3
        var first = satFirst, face = satAxis, refFeature = test.feature
        if let prior = previousFace, prior >= 0, prior < 6, prior != test.feature {
            let priorFirst = prior < 3, priorAxis = prior % 3
            let priorBody = priorFirst ? a : b
            if abs(priorBody.basis[priorAxis].projected(on: test.normal)) >= 0.99 {
                first = priorFirst
                face = priorAxis
                refFeature = prior
            }
        }
        let projected = refFeature != test.feature
        emitFace(a, b, delta, test, first: first, face: face, refFeature: refFeature, projected: projected)
        if projected && hits.count < 4 {
            hits.removeAll(keepingCapacity: true)
            emitFace(a, b, delta, test, first: satFirst, face: satAxis, refFeature: test.feature, projected: false)
        }
    }

    private mutating func emitFace(_ a: RigidBody, _ b: RigidBody, _ delta: D3, _ test: BoxTest,
                                   first: Bool, face: Int, refFeature: Int, projected: Bool) {
        let reference = first ? a : b, incident = first ? b : a
        let out = first ? -test.normal : test.normal
        let alignment = incident.basis.inverse(out)
        let mag = alignment.absolute
        let i = mag.x >= max(mag.y, mag.z) ? 0 : (mag.y >= mag.z ? 1 : 2)
        let j = (i + 1) % 3, k = (i + 2) % 3
        let center = (first ? -delta : delta) - incident.basis[i] * copysign(incident.half[i], alignment[i])
        let side = incident.basis[j] * incident.half[j], up = incident.basis[k] * incident.half[k]
        polygon.removeAll(keepingCapacity: true)
        polygon.append(center - side - up)
        polygon.append(center + side - up)
        polygon.append(center + side + up)
        polygon.append(center - side + up)
        corners.removeAll(keepingCapacity: true)
        for k: UInt8 in 0..<4 { corners.append(((k + 3) % 4) << 3 | k) }
        var plane: UInt8 = 4
        for axis in 0..<3 where axis != face {
            clip(reference.basis[axis], reference.half[axis], plane: plane)
            clip(-reference.basis[axis], reference.half[axis], plane: plane + 1)
            plane += 2
        }
        // The reference face and its side, then the incident face and its side.
        let refAxis = reference.basis[face]
        let refDot = out.projected(on: refAxis)
        let faces = ContactFeature(refFeature) << 1 | (refDot < 0 ? 1 : 0)
        let pair = (faces << 3 | ContactFeature(i) << 1 | (alignment[i] < 0 ? 1 : 0)) << 7
        // When keeping a slightly tilted prior reference face, measure depth
        // along `out` to that plane and cap at `test.depth` (as `PhysicsClip`
        // does) so a projected corner never exceeds the pair's overlap or turns
        // a negative `paired` skin gap positive.
        let planeNormal = projected ? refAxis * (refDot < 0 ? -1.0 : 1.0) : out
        let facing = projected ? planeNormal.projected(on: out) : 1.0
        for (vertex, corner) in zip(polygon, corners) {
            let depth = projected ? min(test.depth, (reference.half[face] - vertex.projected(on: planeNormal)) / facing)
                                  : reference.half[face] - vertex.projected(on: out)
            if depth < -test.margin { continue }
            let arm = vertex + out * (depth * 0.5) - (first ? .zero : delta)
            hits.append(PhysicsHit(normal: test.normal, arm: arm, depth: depth, feature: pair | ContactFeature(corner)))
        }
        // Solve the patch's mean pressure before its corners. On a flat stack
        // this transfers the load through the centres without first introducing
        // a torque that the finite number of friction iterations must undo.
        if hits.count >= 3 {
            var arm = D3.zero, depth = 0.0
            for hit in hits {
                arm += hit.arm
                depth += hit.depth
            }
            let count = Double(hits.count)
            hits.append(PhysicsHit(normal: test.normal, arm: arm / count, depth: depth / count, meanSupport: true,
                                   feature: pair | 0x7f))
            hits.swapAt(0, hits.count - 1)
        }
    }

    private mutating func clip(_ normal: D3, _ bound: Double, plane: UInt8) {
        guard var previous = polygon.last, var edge = corners.last.map({ $0 & 7 }) else { return }
        var distance = previous.projected(on: normal) - bound
        clipped.removeAll(keepingCapacity: true)
        clippedCorners.removeAll(keepingCapacity: true)
        for (point, corner) in zip(polygon, corners) {
            let next = point.projected(on: normal) - bound
            if (distance > 0) != (next > 0) {
                // `edge` runs from the previous vertex to this one. Leaving
                // the half-space the outline continues along the plane;
                // returning, it arrives along the plane.
                clipped.append(previous + (point - previous) * (distance / (distance - next)))
                clippedCorners.append(distance > 0 ? plane << 3 | edge : edge << 3 | plane)
            }
            if next <= 0 {
                clipped.append(point)
                clippedCorners.append(corner)
            }
            previous = point
            edge = corner & 7
            distance = next
        }
        swap(&polygon, &clipped)
        swap(&corners, &clippedCorners)
    }
}
