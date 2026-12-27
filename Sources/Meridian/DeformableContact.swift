import Foundation

/// Consecutive mesh particles usually share a patch. Grouping 16 swept
/// boxes per leaf keeps the index small and refits it without another sort.
/// Restore particle order after traversal for the Gauss-Seidel solve.
struct DeformableParticleTree {
    private static let blockSize = 16
    private var tree = BoundsTree()
    private var lows = [D3](), highs = [D3]()
    private var count = 0

    mutating func update(_ old: [D3], _ current: [D3]) {
        count = current.count
        let blocks = (count + Self.blockSize - 1) / Self.blockSize
        if lows.count != blocks {
            lows = [D3](repeating: .zero, count: blocks)
            highs = [D3](repeating: .zero, count: blocks)
        }
        for block in 0..<blocks {
            let first = block * Self.blockSize
            var low = current[first], high = low
            for i in first..<min(count, first + Self.blockSize) {
                low = pointwiseMin(low, pointwiseMin(old[i], current[i]))
                high = pointwiseMax(high, pointwiseMax(old[i], current[i]))
            }
            lows[block] = low
            highs[block] = high
        }
        if tree.items.count == blocks { tree.refit(low: lows, high: highs) }
        else { tree = BoundsTree(low: lows, high: highs) }
    }

    func query(_ low: D3, _ high: D3, into indices: inout [Int]) {
        tree.overlapping(low, high) { block in
            let first = block * Self.blockSize
            indices.append(contentsOf: first..<min(count, first + Self.blockSize))
        }
        indices.sort()
    }
}

/// One collider near a deformable for one tick: its shape, and the path it
/// took to where the rigid step left it, so that each substep sees it where
/// it was at that moment.
struct DeformableCollider {
    let id: String
    var body: RigidBody
    let end: D3
    let endOrientation: Quaternion
    let linear, angular: D3
    let friction: Double
    /// The dynamic body that takes what the particles give this collider.
    let mass: Int?
    /// Particles that pass through it: those tied inside it and their neighbours.
    let exempt: [Bool]?
    /// Radius about the body's position that holds the whole shape.
    let reach: Double
    var appliedShift = D3.zero
    var sweepVelocity = D3.zero

    init(id: String, body: RigidBody, motion: RigidMotion, friction: Double, mass: Int?, exempt: [Bool]?) {
        self.id = id
        self.body = body
        end = body.position
        endOrientation = body.orientation
        linear = motion.linear
        angular = motion.angular
        self.friction = friction
        self.mass = mass
        self.exempt = exempt
        reach = body.radius > 0 ? body.radius : body.half.norm
    }

    /// Move to where the collider was `back` seconds before the tick ended.
    mutating func place(_ back: Double, masses: [DeformableMass]) {
        if let mass {
            appliedShift = masses[mass].sweepShift
            sweepVelocity = appliedShift == .zero ? .zero : masses[mass].kick
        }
        body.position = end - linear * back + appliedShift
        if angular != .zero { body.orient(endOrientation.turned(by: angular * -back)) }
    }

    func velocity(at point: D3) -> D3 { linear + angular.crossed(with: point - body.position) }
    var pathVelocity: D3 { linear + sweepVelocity }
}

extension RigidBody {
    /// The triangle surface of a mesh collider.
    var triangleSurface: TriangleMesh? {
        if case .mesh(let surface)? = shape?.form { return surface }
        return nil
    }
}

extension DeformableSolver {
    /// The terrain under each particle that could reach it this tick, as a
    /// plane. One height per particle a tick, not one per substep.
    mutating func sampleGround(_ frame: DeformableFrame) {
        floor.removeAll(keepingCapacity: true)
        guard let ground = frame.ground, settings.collisions != false else { return }
        let dt = Game.timeStep, fall = frame.gravity.norm * dt
        let skin = settings.resolvedThickness
        for i in 0..<x.count {
            let p = x[i], height = ground.height(x: p.x, z: p.z)
            let reach = skin + (v[i].norm + fall) * dt + 0.05
            guard p.y - height < reach else { floor.append(nil); continue }
            floor.append((D3(p.x, height, p.z), D3(ground.normal(x: p.x, z: p.z))))
        }
    }

    /// Where a particle that ended at `end` belongs against one convex
    /// collider. Its path is swept, and it is kept on the side of the face
    /// it first met, so it cannot step through a collider thinner than its
    /// step, nor be dragged through one it rests on.
    private func rest(_ body: RigidBody, from start: D3, to end: D3, moved: Double, skin: Double) -> (D3, D3)? {
        // Further from the surface than it travelled: it never came near.
        let ended = body.surface(at: end)
        if ended.distance > skin + moved { return nil }
        var p = end, kept: D3?
        if let touch = body.firstTouch(from: start, to: end, skin: skin) {
            let at = start + (end - start) * touch.fraction
            let below = ((end - at) * touch.normal).sum()
            if below < 0 {
                p = end - touch.normal * below
                kept = touch.normal
            }
        }
        let hit = kept == nil ? ended : body.surface(at: p)
        if hit.distance < skin { return (p + hit.normal * (skin - hit.distance), kept ?? hit.normal) }
        return kept.map { (p, $0) }
    }

    /// Push every particle out of every collider and off the ground, with
    /// friction against the surface's own motion. A touch on a dynamic body
    /// is pushed out by the particles' share and noted: what the two do to
    /// each other's speed, friction included, is settled once the substep's
    /// speeds are known.
    mutating func collide(_ frame: inout DeformableFrame, h: Double) {
        contactWork.remaining = min(131_072, max(4096, 32 * x.count))
        let skin = settings.resolvedThickness, own = settings.resolvedFriction, n = x.count
        let trackFaces = (rig.kind == .rope || !triangles.isEmpty) && !frame.colliders.isEmpty
        if trackFaces && faceColliderStamp.count != n {
            faceColliderStamp = [UInt32](repeating: 0, count: n)
            faceColliderGen = 0
        }
        var baseGen = faceColliderGen
        if trackFaces {
            let need = UInt32(frame.colliders.count)
            if UInt32.max - faceColliderGen <= need + 1 {
                faceColliderStamp = [UInt32](repeating: 0, count: n)
                faceColliderGen = 0
            }
            baseGen = faceColliderGen
            faceColliderGen &+= need
        }
        let indexed = n >= 1024 && (frame.colliders.count >= 4 || n >= 4096)
        if indexed { particleTree.update(prior, x) }
        var candidates = [Int]()
        for c in frame.colliders.indices {
            let collider = frame.colliders[c], body = collider.body
            let mu = (own * collider.friction).squareRoot(), carried = collider.pathVelocity * h
            let near = collider.reach + skin, surface = body.triangleSurface
            let taker = collider.mass.map { frame.masses[$0] }
            let stamp = (baseGen &+ UInt32(c) &+ 1) == 0 ? 1 : (baseGen &+ UInt32(c) &+ 1)
            if indexed {
                candidates.removeAll(keepingCapacity: true)
                let pad = D3(repeating: skin + min(2, h * collider.angular.norm) * collider.reach)
                let extent = body.extent + pad
                let other = body.position - carried
                let low = pointwiseMin(body.position, other) - extent
                let high = pointwiseMax(body.position, other) + extent
                particleTree.query(low, high, into: &candidates)
            }
            let visits = indexed ? candidates.count : n
            particleVisits += visits
            for k in 0..<visits {
                let i = indexed ? candidates[k] : k
                guard weight[i] > 0 else { continue }
                if let exempt = collider.exempt, i < exempt.count, exempt[i] { continue }
                let p = x[i]
                // Rotation changes the surface but never carries it outside
                // the bounding sphere. Use the unrotated relative path here.
                let start = prior[i] + carried
                let move = p - start
                let moved = move.norm, offset = p - body.position, far = near + moved
                guard (offset * offset).sum() <= far * far else { continue }
                let found: (D3, D3)?
                var impactArm: D3?
                if collider.angular != .zero && body.radius == 0 && contactWork.allow(1) > 0 {
                    let sweep = DeformableRigidSweep(collider, h: h, start: (prior[i], prior[i], prior[i]), end: (p, p, p))
                    let hit: FaceHit?
                    if let surface {
                        var patch = [FaceHit]()
                        Self.meshHits(surface, collider: collider, h: h, skin: skin, start: sweep.start,
                                      end: sweep.end, rope: true, into: &patch, work: &contactWork)
                        hit = patch.max { $0.depth < $1.depth }
                    } else {
                        hit = sweep.hit(skin: skin, convex: false, work: &contactWork) { pose in
                            let distance = body.surface(at: pose.a)
                            return (D3(1, 0, 0), distance.distance, distance.normal)
                        }
                    }
                    found = hit.map { (p + $0.normal * $0.depth, $0.normal) }
                    impactArm = hit?.impactArm
                } else {
                    found = surface.map { body.meshTouch($0, from: start, to: p, skin: skin) }
                        ?? rest(body, from: start, to: p, moved: moved, skin: skin)
                }
                guard let (hitTarget, normal) = found else { continue }
                if trackFaces && i < faceColliderStamp.count { faceColliderStamp[i] = stamp }
                var target = hitTarget
                let before = collider.mass.map { frame.masses[$0].sweepShift - collider.appliedShift } ?? .zero
                target += normal * (before * normal).sum()
                let depth = ((target - p) * normal).sum()
                guard depth > 0 else { continue }
                let slot = collider.mass.map(Int32.init) ?? Self.world
                touched[i] = touched[i] == Self.untouched || touched[i] == slot ? slot : Self.world
                under += collider.velocity(at: target)
                contacts += 1
                if let m = collider.mass, let taker {
                    let yield = taker.yield(to: weight[i], slices: Game.timeStep / h)
                    x[i] = p + (target - p) * yield.step
                    let lift = normal * ((x[i] - p) * normal).sum()
                    let arm = impactArm ?? (target - body.position)
                    let left = frame.masses[m].reconcile(depth * (1 - yield.step), normal: normal,
                                                         motion: carried, skin: skin)
                    struck.append(DeformableStrike(particle: i, mass: m, normal: normal, lift: lift,
                                                   left: left, borne: 1 - yield.share,
                                                   arm: arm, surface: collider.linear + collider.angular.crossed(with: arm),
                                                   friction: mu))
                    continue
                }
                var slide = target - prior[i] - collider.velocity(at: target) * h
                slide -= normal * (slide * normal).sum()
                let slip = slide.norm
                if slip > 1e-12 { target -= slide * min(1, mu * depth / slip) }
                x[i] = target
            }
        }
        if trackFaces { collideFaces(&frame, h: h, stampBase: faceColliderGen &- UInt32(frame.colliders.count)) }
        guard !floor.isEmpty else { return }
        for i in 0..<n where weight[i] > 0 {
            guard let plane = floor[i] else { continue }
            let p = x[i], height = ((p - plane.point) * plane.normal).sum()
            guard height < skin else { continue }
            var target = p + plane.normal * (skin - height)
            var slide = target - prior[i]
            slide -= plane.normal * (slide * plane.normal).sum()
            let slip = slide.norm
            if slip > 1e-12 { target -= slide * min(1, own * (skin - height) / slip) }
            x[i] = target
            touched[i] = Self.world
            contacts += 1
        }
    }
}
