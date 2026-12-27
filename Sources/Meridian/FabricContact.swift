import Foundation

/// Coulomb slip measured in the moving surface's frame. Limit the tangential
/// displacement by the normal correction, including static friction at rest.
func fabricSlip(_ travel: V3, normal: V3, limit: Float) -> V3 {
    let tangent = travel - normal * dot(travel, normal)
    let distance = length(tangent)
    return distance > limit ? tangent * (limit / distance) : tangent
}

extension ClothMotion.Particle {
    mutating func contact(_ projected: V3, surfaceStep: V3, friction: Float) {
        let push = projected - point
        let depth = length(push)
        guard depth > 0 else { return }
        let normal = push / depth
        let travel = point - prior - surfaceStep
        point = projected - fabricSlip(travel, normal: normal, limit: friction * depth)
        // Inelastic contact. Depenetrating a sheet that starts inside a
        // collider must not launch it on the following Verlet prediction.
        prior += normal * (dot(travel, normal) + depth)
    }
}

/// Per-substep collision geometry. Attached capsules interpolate both ends
/// independently so that turning a shoulder also carries the cloth along it.
struct FabricContacts {
    struct Capsule {
        let shape: CollisionCapsule
        let startStep, endStep: V3

        init(from previous: CollisionCapsule, to current: CollisionCapsule, steps: Int, remaining: Int) {
            startStep = (current.start - previous.start) / Float(steps)
            endStep = (current.end - previous.end) / Float(steps)
            shape = CollisionCapsule(start: current.start - startStep * Float(remaining),
                                     end: current.end - endStep * Float(remaining), radius: current.radius)
        }

        func travel(at point: V3) -> V3 {
            let line = shape.end - shape.start
            let t = saturate(dot(point - shape.start, line) / max(1e-20, dot(line, line)))
            return mix(startStep, endStep, t)
        }
    }

    let obstacles: [ClothObstacle]
    let capsules: [Capsule]
    let ground: TerrainStream?
    let origin: D3
    let dt, remainingTime: Float

    func project(_ points: FabricGrid.Points, fabric: FabricGrid, final: Bool) {
        let padding = fabric.material.thickness * 0.5, friction = fabric.material.friction
        let terrain = final ? ground : nil
        guard !obstacles.isEmpty || !capsules.isEmpty || terrain != nil else { return }
        for i in points.indices where fabric.weight[i] > 0 {
            var p = points[i]
            for body in obstacles {
                // Colliders have already reached their end-of-tick pose.
                let lead = remainingTime * body.velocity
                let sample = p.point + lead
                let projected = body.project(sample, padding: padding)
                if projected != sample {
                    let arm = projected - body.center
                    let travel = (body.velocity + cross(body.angular, arm)) * dt
                    p.contact(projected - lead, surfaceStep: travel, friction: friction * body.friction)
                }
            }
            for capsule in capsules {
                let projected = capsule.shape.project(p.point, padding: padding)
                if projected != p.point {
                    p.contact(projected, surfaceStep: capsule.travel(at: projected), friction: friction)
                }
            }
            if let terrain {
                let x = origin.x + Double(p.point.x), z = origin.z + Double(p.point.z)
                let height = Float(terrain.height(x: x, z: z) - origin.y) + padding
                if p.point.y < height {
                    let normal = terrain.normal(x: x, z: z)
                    let depth = (height - p.point.y) * normal.y
                    p.contact(p.point + normal * depth, surfaceStep: .zero, friction: friction)
                    let surface = terrain.height(x: origin.x + Double(p.point.x), z: origin.z + Double(p.point.z))
                    p.point.y = max(p.point.y, Float(surface - origin.y) + padding)
                }
            }
            points[i] = p
        }
    }
}

extension FabricGrid {
    private static let neighbors: [V3] = {
        let offsets: [Float] = [0, 1, -1]
        return offsets.flatMap { z in offsets.flatMap { y in offsets.map { x in V3(x, y, z) } } }
    }()

    /// A bounded vertex/triangle pass catches folds between widely spaced
    /// vertices. Hash triangle centers, visit the nearest bucket first, and
    /// cap work even when a crumpled sheet occupies a single bucket.
    func separateFolds(_ points: Points) {
        let cell = 1.25 * spacing.max() + 2 * material.thickness
        var heads = [V3: Int](minimumCapacity: points.count)
        var next = [Int](repeating: -1, count: triangles.count)
        for k in triangles.indices.reversed() {
            let t = triangles[k]
            let center = (points[t.a].point + points[t.b].point + points[t.c].point) / 3
            let key = (center / cell).rounded(.down)
            next[k] = heads.updateValue(k, forKey: key) ?? -1
        }
        // A fixed traversal order keeps replay independent of dictionary seeds.
        for i in points.indices {
            let key = (points[i].point / cell).rounded(.down)
            var budget = 48
            for offset in Self.neighbors {
                var k = heads[key + offset] ?? -1
                while k >= 0 && budget > 0 {
                    let face = triangles[k]
                    k = next[k]
                    budget -= 1
                    // Do not collide a vertex with its own one-ring.
                    if abs(i / side - face.a / side) <= 1 && abs(i % side - face.a % side) <= 1 { continue }
                    separate(i, from: face, points: points)
                }
                if budget == 0 { break }
            }
        }
    }

    private func separate(_ i: Int, from face: Triangle, points: Points) {
        let a = face.a, b = face.b, c = face.c
        let u = points[b].point - points[a].point, v = points[c].point - points[a].point
        let area = cross(u, v), size = length(area)
        guard size > 1e-16 else { return }
        let normal = area / size, delta = points[i].point - points[a].point
        let distance = dot(delta, normal)
        guard abs(distance) <= material.thickness + 0.5 * spacing.max() else { return }
        let wb = dot(cross(delta, v), normal) / size
        let wc = dot(cross(u, delta), normal) / size
        let wa = 1 - wb - wc
        guard wa >= 0, wb >= 0, wc >= 0 else { return }
        let previous = points[a].prior * wa + points[b].prior * wb + points[c].prior * wc
        let oldDelta = points[i].prior - previous
        // Preserve the side of the surface occupied before prediction. This
        // also catches a vertex that crossed a thin sheet during this substep.
        let before = dot(oldDelta, normal)
        let sign = copysignf(1, before == 0 ? distance : before)
        let depth = material.thickness - sign * distance
        guard depth > 0 else { return }
        let sum = weight[i] + weight[a] * wa * wa + weight[b] * wb * wb + weight[c] * wc * wc
        guard sum > 0 else { return }
        let travel = normal * distance - oldDelta
        let slide = fabricSlip(travel, normal: normal, limit: material.friction * depth)
        let change = (normal * (depth * sign) - slide) / sum
        points[i].point += change * weight[i]
        points[a].point -= change * (weight[a] * wa)
        points[b].point -= change * (weight[b] * wb)
        points[c].point -= change * (weight[c] * wc)
    }
}
