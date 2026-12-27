import Foundation

public struct DamageReport: Codable, Sendable, Equatable {
    /// Number of rigid bodies created, including blocks that lost their support.
    public var released: Int
    /// Changed walls and endpoints of bonds that received a damage pulse.
    public var affected: [String]

    public init(released: Int = 0, affected: [String] = []) {
        self.released = released
        self.affected = affected
    }

    public var isValid: Bool { released >= 0 && (released == 0 || !affected.isEmpty) }

    static func valid(radius: Double, energy: Float) -> Bool {
        radius > 0 && radius <= 1e9 && energy > 0 && energy <= 1e6
    }
}

/// Stable on all hosts, including after a save/load or with randomized Swift hashing.
func masonryNoise(_ key: Int) -> Float {
    var value = UInt32(truncatingIfNeeded: key) &+ 0x9e3779b9
    value = (value ^ (value >> 16)) &* 0x7feb352d
    value = (value ^ (value >> 15)) &* 0x846ca68b
    return Float((value ^ (value >> 16)) >> 8) / 16_777_216
}

private struct FractureHit {
    let point: D3
    let radius: Double
    let energy: Float
    /// For a physical strike use the contact normal and a fraction of the
    /// incident kinetic energy, not the much larger gameplay blast impulse.
    var direction: V3?

    func fragment(from wall: Entity, grid: MasonryGrid, release: Fracture.Release,
                  secondHalf: Bool?, basis: Basis, localPoint: D3, joules: Float) -> Entity {
        let i = release.index
        let chart = FractureFragment(columns: grid.columns, rows: grid.rows, index: i,
                                     wallScale: wall.scale, secondHalf: secondHalf)
        let block = chart.block
        let size = V3(block.size) * wall.scale
        let center = block.center * D3(wall.scale)
        let mass = min(1e6, max(0.001, size.x * size.y * size.z * wall.fracture!.density))
        let key = secondHalf.map { 1024 + i * 2 + ($0 ? 1 : 0) } ?? i
        let noise = V3(masonryNoise(key * 3), masonryNoise(key * 3 + 1), masonryNoise(key * 3 + 2)) * 2 - V3(repeating: 1)
        let radial = normalized(V3(center - localPoint))
        let normal = direction.map { V3(basis.inverse(D3($0))) } ?? .zero
        var push = normal + radial * 0.65 + noise * 0.27
        if direction == nil {
            // At the mid-plane, scatter to both sides; strikes on the skin
            // knock material through the wall rather than back at the viewer.
            push.z += abs(localPoint.z) < 0.001 ? (noise.z < 0 ? -0.75 : 0.75) : (localPoint.z > 0 ? -0.75 : 0.75)
            push.x += radial.x < 0 ? -0.48 : 0.48
            push.y = max(0.24, push.y)
        }
        let speed: Float = release.energy > 0 ? min(18, (2 * joules / mass).squareRoot()) : 0.24
        let velocity = normalized(push) * speed
        // An off-center impulse excites the three principal axes of a box.
        // Clamp the lever to its surface, with small deterministic chip scatter.
        var lever = V3(localPoint - center) / size
        for axis in 0..<3 { lever[axis] = min(0.5, max(-0.5, lever[axis])) }
        let turn = cross((lever + noise * 0.14) * size, velocity)
        let s = size * size
        let inertia = V3(s.y + s.z, s.x + s.z, s.x + s.y)
        var spin = turn * 12 / inertia + noise * min(3, speed)
        spin *= min(1, 22 / max(0.001, length(spin)))
        var body = Body(mass: mass, restitution: 0.12, friction: 0.78)
        body.angularVelocity = V3(basis.rotate(D3(spin)))
        var piece = wall
        piece.audio = nil
        piece.light = nil
        piece.reverb = nil
        piece.id = "\(wall.id)/rubble:\(i)"
        if let secondHalf { piece.id += secondHalf ? ".b" : ".a" }
        piece.fracture = nil
        piece.fragment = chart
        piece.position += basis.rotate(center)
        piece.scale = size * 0.985 // mortar is left behind; avoid initial contact penetration
        piece.velocity = basis.rotate(D3(velocity))
        piece.body = body
        return piece
    }
}

extension Game {
    /// Apply a spherical pulse in world space. Damage falls off smoothly with
    /// distance to each oriented brick, not to the center of its parent wall.
    @discardableResult public func damage(at point: D3, radius: Double, energy: Float) throws -> DamageReport {
        guard point.inWorld, DamageReport.valid(radius: radius, energy: energy) else {
            throw SceneError.invalidEntity("damage", reason: "needs a point within 1e13 m of the origin, radius above 0 and at most 1e9 m, and energy above 0 and at most 1e6 J")
        }
        let ids = entities.compactMap { $0.value.fracture == nil ? nil : $0.key }.sorted()
        var report = try apply(FractureHit(point: point, radius: radius, energy: energy), to: ids)
        let struck = strikeBonds(at: point, radius: radius, energy: Double(energy))
        if !struck.isEmpty { report.affected = struck.union(report.affected).sorted() }
        return report
    }

    /// Ignore support forces and low-speed bounces. Work in the contact frame
    /// so a high-speed tangential slide does not shatter a load-bearing wall.
    func resolveImpacts(_ contacts: [Contact]) {
        for hit in contacts where !hit.trigger && hit.impulse > 0 {
            let first = entities[hit.a]?.fracture != nil
            let wall = first ? hit.a : hit.b, other = first ? hit.b : hit.a
            guard first || entities[wall]?.fracture != nil, let body = entities[other]?.body,
                  body.kind == .dynamic, hit.point.inWorld else { continue }
            // Only energy above the material's elastic range drives cracks.
            // Loose fragments dissipate more of it by crushing at the contact.
            let excess = hit.impulse / body.mass - 2.5
            guard excess > 0 else { continue }
            let transfer: Float = entities[other]?.fragment == nil ? 1 : 0.24
            let energy = min(1e6, (0.5 * body.mass * excess * excess) * (transfer / 75))
            guard energy > 0 else { continue }
            let radius = min(3, 0.22 + Double(energy).squareRoot() * 0.26)
            let pulse = FractureHit(point: hit.point, radius: radius, energy: energy,
                                    direction: first ? hit.normal : -hit.normal)
            do {
                _ = try apply(pulse, to: [wall])
            } catch SceneError.invalidEntity {
                // At the world boundary a detached center can be outside the
                // representable domain. Leave that wall intact, not half-broken.
                continue
            } catch {
                assertionFailure("Invalid fracture asset: \(error)")
            }
        }
    }

    private func apply(_ hit: FractureHit, to ids: [String]) throws -> DamageReport {
        var edits: [(before: Entity, after: Entity)] = []
        var pieces: [Entity] = []
        var color = V3.zero
        for id in ids {
            guard let entity = entities[id], var wall = entity.fracture else { continue }
            let basis = Basis(entity)
            let point = basis.inverse(hit.point - entity.position), scale = D3(entity.scale)
            guard MasonryGrid.whole.distanceSquared(to: point, scale: scale) <= hit.radius * hit.radius,
                  let releases = wall.strike(point: point, scale: scale, radius: hit.radius, energy: hit.energy)
            else { continue }
            var next = entity
            next.fracture = wall
            edits.append((entity, next))
            color += appearance(of: entity).color
            let grid = MasonryGrid(wall.columns, wall.rows)
            let budget = hit.direction == nil ? hit.energy * 720 : hit.energy * 12
            let total = releases.reduce(Float(0)) { $0 + $1.energy }
            for release in releases {
                let share = release.energy > 0 ? release.energy / total : 0
                // Overdriven bricks cleave. On high-resolution walls the smaller
                // material is pulverized into dust, keeping the body count at
                // most one per cell. Unsupported blocks always fall intact.
                let crushed = release.energy > wall.strength * 2
                let count = crushed && grid.columns * grid.rows <= 96 ? 2 : 1
                for n in 0..<count {
                    let half = crushed ? (count == 1 ? release.index.isMultiple(of: 2) : n == 1) : nil
                    var piece = hit.fragment(from: entity, grid: grid, release: release, secondHalf: half,
                                             basis: basis, localPoint: point, joules: budget * share / Float(count))
                    let base = piece.id
                    var suffix = 0
                    while entities[piece.id] != nil {
                        suffix += 1
                        piece.id = base + ":\(suffix)"
                    }
                    pieces.append(piece)
                }
            }
        }
        guard !edits.isEmpty else { return DamageReport() }
        // Upsert can reject an out-of-world fragment or an unrepresentable
        // sub-cell scale. Never leave an opening without its associated bodies.
        var inserted = 0, updated = 0
        do {
            for piece in pieces {
                try upsert(piece)
                inserted += 1
            }
            for edit in edits {
                try upsert(edit.after)
                updated += 1
            }
        } catch {
            for piece in pieces.prefix(inserted) { remove(piece.id) }
            for edit in edits.prefix(updated) { try upsert(edit.before) }
            throw error
        }
        recordFracture(at: hit.point, released: pieces.count, energy: hit.energy, color: color / Float(edits.count))
        return DamageReport(released: pieces.count, affected: edits.map { $0.after.id })
    }
}
