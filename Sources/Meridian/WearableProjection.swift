import Foundation

/// Posed body capsules, in model space. Endpoints are carried independently
/// so a rotating joint can drag a fold without dragging the whole character.
struct WearableVolume {
    let current: CollisionCapsule
    let a, b: V3

    init(_ capsule: CollisionCapsule, from prior: CollisionCapsule) {
        current = capsule
        a = capsule.start - prior.start
        b = capsule.end - prior.end
    }

    func touch(from start: V3, to point: V3, gap: Float, contacts: WearableContacts,
               solve: WearableSolve) -> WearableHit? {
        let delta = point - start, radius = current.radius + gap
        let speed = max(length(delta - a), length(delta - b))
        var t: Float = 0
        for attempt in 0...12 {
            if attempt == 12 {
                solve.report.truncated += 1
                t = 1
            }
            let x = current.start - a * (1 - t), y = current.end - b * (1 - t)
            let axis = y - x, p = start + delta * t
            let f = saturate(dot(p - x, axis) / max(1e-20, dot(axis, axis)))
            let d = p - mix(x, y, f), size = length(d)
            if size > radius + 1e-6 {
                guard speed > 0 else { return nil }
                t += (size - radius) / speed
                if t > 1 { return nil }
                continue
            }
            let n = size > 1e-8 ? d / size : V3(1, 0, 0)
            let depth = radius - dot(point - mix(current.start, current.end, f), n)
            guard depth > 0 else { return nil }
            let gradient = n / contacts.scale
            let width = length(gradient)
            guard width > 0 else { return nil }
            let normal = V3(contacts.basis.rotate(D3(gradient / width)))
            if t > 0 { solve.report.sweeps += 1 }
            return WearableHit(normal: normal, step: contacts.world(mix(a, b, f)),
                               depth: depth / width, friction: solve.friction)
        }
        return nil
    }
}

extension WearableContacts {
    func world(_ vector: V3) -> V3 { V3(basis.rotate(D3(vector * scale))) }
    func local(_ vector: V3) -> V3 { V3(basis.inverse(D3(vector))) / scale }

    /// Free samples only. Lower layers act as moving supports, followed by
    /// solids, then anatomical volumes. Project position as often as needed,
    /// but save the approach before the first repair for the velocity pass.
    func resolve(_ point: V3, from old: V3, padding: Float, hit: inout WearableHit?) -> V3 {
        guard let solve else { return project(point, from: old, padding: padding) }
        let skin = max(0.0001, padding * scale.max()) + solve.settings.clearance
        let start = basis.rotate(D3(old * scale)), target = basis.rotate(D3(point * scale))
        var p = target
        func push(_ contact: WearableHit) {
            var next = contact
            next.incoming = hit?.incoming ?? V3(target - start)
            solve.report.maxCorrection = max(solve.report.maxCorrection, next.depth)
            // A corner can have several normals. Keep a stable representative
            // for the velocity pass instead of paying friction per iteration.
            if hit == nil {
                let travel = next.incoming - next.step
                let slip = fabricSlip(travel, normal: next.normal, limit: next.friction * next.depth)
                p -= D3(slip)
            }
            if next.depth > (hit?.depth ?? 0) { hit = next }
            p += D3(next.normal) * Double(next.depth)
        }
        for surface in solve.sheets {
            let offset = origin - surface.sheet.origin
            if let contact = surface.touch(from: V3(offset + start), to: V3(offset + p), skin: skin, solve: solve) {
                solve.report.fabric += 1
                push(contact)
            }
        }
        for prop in props {
            if let contact = prop.wearableTouch(from: start, to: p, skin: Double(skin), origin: origin, solve: solve) {
                solve.report.solids += 1
                push(contact)
            }
        }
        if let ground {
            let q = origin + p
            let height = ground.height(x: q.x, z: q.z) - origin.y + Double(skin)
            if p.y < height {
                solve.report.solids += 1
                let normal = ground.normal(x: q.x, z: q.z)
                let depth = Float(height - p.y) * normal.y
                push(WearableHit(normal: normal, step: .zero, depth: depth, friction: solve.friction))
                p.y = max(p.y, ground.height(x: origin.x + p.x, z: origin.z + p.z) - origin.y + Double(skin))
            }
        }
        for volume in solve.volumes {
            let gap = padding + solve.settings.clearance / scale.max()
            if let contact = volume.touch(from: old, to: V3(basis.inverse(p)) / scale, gap: gap,
                                          contacts: self, solve: solve) {
                solve.report.body += 1
                push(contact)
            }
        }
        return p == target ? point : V3(basis.inverse(p)) / scale
    }

    /// Add interior samples only when a span or a moving feature could skip
    /// the skin. Probe counts stay independent of render tessellation and LOD.
    func probes(along edge: V3, motion: V3, padding: Float) -> Int {
        let distance = length(edge * scale), travel = length(motion * scale)
        let skin = max(0.001, padding * scale.max() + (solve?.settings.clearance ?? 0))
        if distance < 2 * skin { return 0 }
        if travel > max(distance * 0.5, 2 * skin) { return 3 }
        for body in props {
            let width = max(Double(skin), body.half.min())
            if Double(distance) > 4 * width { return 3 }
            if Double(distance) > 2 * width || body.motion.linear.norm * Game.timeStep > width { return 1 }
        }
        return surfaces.isEmpty ? 0 : 1
    }

    /// Use the same free endpoint for all probes along an edge. A pinned
    /// endpoint contributes motion to the sweep, never an impulse of its own.
    func probeEdge(_ p: V3, attachedTo base: V3, from old: V3, priorBase: V3, pinned: Bool,
                   padding: Float, hit: inout WearableHit?) -> V3 {
        let count = probes(along: p - base, motion: p - old, padding: padding)
        guard count > 0 else { return .zero }
        var best = V3.zero
        var bestSize: Float = 0
        for j in 1...count {
            let t = Float(j) / Float(count + 1)
            let sample = mix(base, p, t), previous = mix(priorBase, old, t)
            let delta = resolve(sample, from: previous, padding: padding, hit: &hit) - sample
            let size = dot(delta, delta)
            if size > bestSize {
                bestSize = size
                best = delta * (pinned ? min(2, 1 / t) : 1)
            }
        }
        return best
    }
}
