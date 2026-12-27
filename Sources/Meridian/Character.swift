import Foundation

public enum ViewMode: String, Codable, Sendable {
    case fly, firstPerson, thirdPerson
}

/// A standing cylinder. World-space positions and collision tests stay in Double;
/// only the traveler's pose and the camera-relative draw offsets use Float.
public struct CharacterController: Codable, Sendable, Equatable {
    public private(set) var feet: D3
    public private(set) var grounded = false
    public private(set) var swimming = false
    /// The actual supporting collider. Nil in air, on terrain or while swimming.
    public private(set) var supportID: String?
    public var mode: ViewMode

    private static let radius = 0.31
    static let height = 1.86, step = 0.32
    private static let reach = 3.55
    private var verticalSpeed = 0.0
    private var grace = 0.0, bufferedJump = 0.0
    private var heldJump = false
    private var boom = CharacterController.reach
    private var heading: Float?
    private var cycle: Float = 0, stride: Float = 0, breath: Float = 0

    var gait: (heading: Float?, cycle: Float, stride: Float) { (heading, cycle, stride) }
    mutating func synchronizePlants(_ phase: Float) {
        // Footfalls consume the sign, including the exact half-cycle.
        cycle = (phase < 0.5 ? phase : phase - 1) * (2 * .pi)
    }
    var showsBody: Bool { mode == .thirdPerson && boom > 0.78 }
    mutating func face(_ yaw: Float) { heading = yaw.remainder(dividingBy: 2 * .pi) }
    var fallingSpeed: Double { max(0, -verticalSpeed) }

    public init(mode: ViewMode, feet: D3) {
        self.mode = mode
        self.feet = feet
    }

    public var isValid: Bool {
        feet.inWorld && (-55...7.2).contains(verticalSpeed) && (0...0.1).contains(grace)
            && (0...0.12).contains(bufferedJump) && (0...Self.reach).contains(boom)
            && (heading?.isFinite ?? true) && (0...1).contains(stride)
            && abs(cycle) <= .pi && abs(breath) <= .pi && !(swimming && grounded)
    }

    /// `camera` already includes this tick's look input. Obstacles are world-space
    /// oriented boxes or spheres matching the shapes used by rigid-body physics.
    /// A missing ground sample means open space, not an implicit floor at zero.
    /// A character gravity scale of one gives the same acceleration as a free body.
    public mutating func update(input: Input, camera: inout Camera, dt: Double,
                                ground: (Double, Double) -> Double?, obstacles: [Entity],
                                waterLevel: Double? = nil, carry: D3 = .zero, strideLengths: V2? = nil,
                                physics: WorldPhysics = .init(), current: V2 = .zero) {
        update(input: input, camera: &camera, dt: dt, ground: ground, obstacles: obstacles, colliders: nil,
               waterLevel: waterLevel, carry: carry, strideLengths: strideLengths, physics: physics, current: current)
    }

    /// With `colliders`, a capsule, cylinder, hull, decomposition or mesh is
    /// met as its own geometry, not as the box of its scale.
    mutating func update(input: Input, camera: inout Camera, dt: Double,
                         ground: (Double, Double) -> Double?, obstacles: [Entity], colliders: ColliderSource?,
                         waterLevel: Double? = nil, carry: D3 = .zero, strideLengths: V2? = nil,
                         physics: WorldPhysics = .init(), current: V2 = .zero) {
        guard mode != .fly, dt >= 0, dt.isFinite, input.move.x.isFinite, input.move.z.isFinite,
              current.x.isFinite, current.y.isFinite, physics.isValid else { return }
        let right = D3(camera.right)
        let forward = D3(right.z, 0, -right.x)
        var motion = right * Double(input.move.x) + forward * Double(input.move.z)
        var speed = hypot(motion.x, motion.z)
        // Bound the displacement per solve below the body radius, even for
        // sprinting diagonally or for a host submitting a longer frame.
        if speed > 40 { motion *= 40 / speed; speed = 40 }
        let riding = dt > 0 && grounded && carry != .zero && carry.norm <= min(2, 120 * dt)
        if riding {
            feet.y += carry.y
            motion += D3(carry.x, 0, carry.z) / dt
            speed = hypot(motion.x, motion.z)
        }
        // Only prepare rotation bases for boxes reachable by the body or
        // camera during this update. Include the terminal fall speed.
        let range = Self.reach + 2 + min(dt, 1) * 55
        var boxes = [CharacterObstacle]()
        for entity in obstacles {
            if let shape = colliders?.collider(of: entity) {
                // Of a mesh, only the triangles this update can reach, and
                // those the third-person camera's arm passes.
                let far = Self.radius + 1 + min(dt, 1) * 55
                let arm = D3(camera.right) * 0.46 - D3(camera.forward) * Self.reach
                CharacterObstacle.gather(entity, shape, near: feet, range: range,
                                         reach: (D3(-far, -far, -far), D3(far, Self.height + far, far)),
                                         sight: mode == .firstPerson ? nil : (feet + D3(0, 1.55, 0), arm), into: &boxes)
                continue
            }
            let relative = entity.position - feet
            let radius = 0.5 * D3(entity.scale).norm
            if relative.absolute.max() <= range + radius {
                boxes.append(CharacterObstacle(entity))
            }
        }
        let floatHeight = waterLevel.map { $0 - 1.25 } ?? -.infinity
        let start = feet
        if heading == nil { heading = camera.yaw }
        if dt > 0 {
            if input.move.y > 0 && !heldJump { bufferedJump = 0.12 }
            heldJump = input.move.y > 0
        }
        let duration = min(dt, 1)
        let velocity = D3(Double(current.x), 0, Double(current.y))
        let drift = velocity * min(1, 40 / max(1, velocity.norm))
        let count = max(1, Int(ceil(duration * max(60, (speed + drift.norm) / 0.18))))
        let stepTime = duration / Double(count)
        let gravity = physics.gravity * physics.characterGravityScale
        for _ in 0..<count {
            move(motion, stepTime, ground, boxes, floatHeight, gravity, drift)
        }
        if dt > 0 {
            let displacement = feet - start - (riding ? carry : .zero)
            let distance = input.move.x == 0 && input.move.z == 0 ? 0 : hypot(displacement.x, displacement.z)
            let t = Float(duration)
            if distance > 0.0001 {
                let yaw = atan2f(Float(displacement.x), Float(-displacement.z))
                let current = heading ?? camera.yaw
                let turn = (yaw - current).remainder(dividingBy: 2 * .pi)
                heading = (current + turn * (1 - expf(-15 * t))).remainder(dividingBy: 2 * .pi)
            }
            let rate = Float(distance / duration)
            let effort = saturate(rate / (swimming ? 2.4 : 5))
            let change = (effort - stride) * (1 - expf(-16 * t))
            // A full sprint request can otherwise skip almost the entire
            // idle-to-walk fade in one tick. Limit only the avatar's wind-up,
            // leaving braking, world travel and jump timing unchanged.
            stride += strideLengths != nil && !swimming ? min(change, 5 * t) : change
            let frequency = swimming ? 0.48 + effort * 0.46 : min(2.65, 0.7 + rate * 0.24)
            if let strideLengths, !swimming, strideLengths.x > 0, strideLengths.y > 0 {
                let blend = softwareSmooth(0.36, 0.83, stride)
                let meters = strideLengths.x + (strideLengths.y - strideLengths.x) * blend
                if grounded { cycle = (cycle + 2 * .pi * Float(distance) / meters).remainder(dividingBy: 2 * .pi) }
            } else if swimming || stride > 0.01 {
                cycle = (cycle + 2 * .pi * t * frequency).remainder(dividingBy: 2 * .pi)
            }
            breath = (breath + 1.85 * t).remainder(dividingBy: 2 * .pi)
        }
        positionCamera(&camera, duration, boxes, ground, waterLevel)
    }

    private mutating func move(_ requested: D3, _ dt: Double, _ ground: (Double, Double) -> Double?,
                               _ boxes: [CharacterObstacle], _ floatHeight: Double, _ gravity: Double, _ drift: D3) {
        // Recompute support even on a zero-time spawn, and when an authored
        // platform is moved or removed. Don't re-capture a departing jump.
        let terrain = ground(feet.x, feet.z) ?? -.infinity
        var support = terrain
        var supportBox: CharacterObstacle?
        for box in boxes {
            if let span = box.span(feet, Self.radius), span.top <= feet.y + Self.step, span.top >= support {
                support = span.top
                supportBox = box
            }
        }
        swimming = support < floatHeight && feet.y <= floatHeight
        // Centers use Double but collider dimensions originate as Float.
        // Allow their rounding error at spawn without snapping real gaps,
        // even when the authored top is the cancellation point at Y = 0.
        let extentError = supportBox.map { min(1e-6, Double(Float($0.half.y).ulp)) } ?? 0
        grounded = !swimming && feet.y <= support + max(1e-9, feet.y.ulp, extentError) && verticalSpeed <= 0
        if swimming || grounded {
            feet.y = max(support, floatHeight)
            verticalSpeed = 0
        }
        if grounded { grace = 0.1 }
        if swimming { grace = 0 }
        if dt > 0 && bufferedJump > 0 && grace > 0 {
            verticalSpeed = 7.2
            grounded = false
            grace = 0
            bufferedJump = 0
        }
        grace = max(0, grace - dt)
        bufferedJump = max(0, bufferedJump - dt)

        let walking = grounded || swimming
        var delta = requested * dt
        if swimming {
            let speed = hypot(requested.x, requested.z)
            if speed > 2.4 { delta *= 2.4 / speed }
        }
        // Swim speed is relative to the water. A current can carry a
        // stationary swimmer even with no movement input.
        delta += drift * dt
        var next = feet + delta
        let stepUp = walking ? Self.step : 0
        // Compare in feet space, exactly as on the vertical sweep below.
        // Adding the body height back after a ceiling hit can lose an ulp.
        // Resolve rounded corners in each obstacle's own frame. Several
        // contacts can be active simultaneously, e.g. in an inside corner.
        for _ in 0..<4 {
            var changed = false
            for box in boxes {
                guard let span = box.span(next, Self.radius), span.clearance < feet.y,
                      span.top > feet.y else { continue }
                if span.top <= feet.y + stepUp {
                    let blocked = boxes.contains {
                        guard let other = $0.span(next, Self.radius) else { return false }
                        return other.clearance >= feet.y && other.clearance < span.top
                    }
                    if !blocked { continue }
                }
                next += box.separation(next, Self.radius)
                changed = true
            }
            if !changed { break }
        }

        var floor = next == feet ? terrain : (ground(next.x, next.z) ?? -.infinity)
        let travel = hypot(next.x - feet.x, next.z - feet.z)
        // Limit the grade, not the per-frame rise (which would admit vertical
        // cliffs at low speed). Preserve the along-contour part of the input.
        if floor > feet.y + travel * 1.12 && travel > 0 {
            let dx = (ground(feet.x + 0.12, feet.z) ?? terrain) - (ground(feet.x - 0.12, feet.z) ?? terrain)
            let dz = (ground(feet.x, feet.z + 0.12) ?? terrain) - (ground(feet.x, feet.z - 0.12) ?? terrain)
            let slope = hypot(dx, dz)
            next = feet
            if slope.isFinite && slope > 1e-6 {
                let tangent = D3(dz / slope, 0, -dx / slope)
                next += tangent * (tangent * delta).sum()
            }
            floor = ground(next.x, next.z) ?? -.infinity
            if floor > feet.y + 0.002 || boxes.contains(where: {
                guard let span = $0.span(next, Self.radius) else { return false }
                return span.clearance < feet.y && span.top > feet.y
            }) {
                next = feet
                floor = terrain
            }
        }
        var ceiling = Double.infinity
        var floorBox: CharacterObstacle?
        for box in boxes {
            guard let span = box.span(next, Self.radius) else { continue }
            if span.top <= feet.y + stepUp && span.top >= floor {
                floor = span.top
                floorBox = box
            }
            if span.clearance >= feet.y { ceiling = min(ceiling, span.clearance) }
        }
        if floor > ceiling {
            // A closing gap can't be entered by riding a rising slope.
            next = feet
            floor = support
            floorBox = supportBox
            ceiling = .infinity
            for box in boxes {
                if let span = box.span(feet, Self.radius), span.clearance >= feet.y {
                    ceiling = min(ceiling, span.clearance)
                }
            }
        }
        verticalSpeed = max(-55, verticalSpeed - gravity * dt)
        next.y = min(ceiling, feet.y + verticalSpeed * dt)
        if next.y >= ceiling { verticalSpeed = 0 }
        // A continuous staircase can descend by the same height as it can
        // ascend. The cylinder can also straddle a gap, so check the actual
        // edge before relaxing the grade limit. Jumps and ledges stay ballistic.
        // Without weight, leaving a descending surface preserves momentum.
        var snap = walking && gravity > 0 ? min(Self.step, travel * 1.12 + 0.015) : 0
        let drop = feet.y - floor
        if grounded, gravity > 0, travel > 0, drop > snap, drop <= Self.step, let supportBox, let floorBox,
           floorBox.meetsEdge(of: supportBox, near: next) {
            snap = Self.step
        }
        swimming = floor < floatHeight && next.y <= floatHeight
        grounded = !swimming && next.y <= floor + snap && verticalSpeed <= 0
        supportID = grounded ? floorBox?.id : nil
        if swimming || grounded {
            next.y = max(floor, floatHeight)
            verticalSpeed = 0
        }
        feet = next.clampedToWorld
    }

    private mutating func positionCamera(_ camera: inout Camera, _ dt: Double, _ boxes: [CharacterObstacle],
                                         _ ground: (Double, Double) -> Double?, _ waterLevel: Double?) {
        if mode == .firstPerson {
            let bob = swimming ? 0.035 * sinf(cycle) : (grounded ? -0.013 * stride * cosf(2 * cycle) : 0)
            camera.position = (feet + D3(0, 1.7 + Double(bob), 0)).clampedToWorld
            return
        }
        let pivot = feet + D3(0, swimming ? 1.66 : 1.44, 0)
        let arm = D3(camera.right) * 0.46 - D3(camera.forward) * Self.reach
        let clearance = max(0.17, Double(camera.near) * 1.6)
        var limit = 1.0
        var grazes = [(start: Double, end: Double)]()
        for box in boxes {
            let start = box.entry(from: pivot, along: arm, margin: clearance)
            guard start < limit else { continue }
            if box.entry(from: pivot, along: arm, margin: 0) < 1 {
                // A real occluder demands immediate retraction, with enough
                // space left on this side for the camera's near plane.
                limit = start
            } else {
                // Only the eye needs clearance. A clear sightline passing
                // above a railing must not drop the camera to the railing.
                let end = 1 - box.entry(from: pivot + arm, along: -arm, margin: clearance)
                grazes.append((start * Self.reach, end * Self.reach))
            }
        }
        // Sample the whole sightline, not just the desired camera position:
        // a ridge can lie between two perfectly clear endpoints.
        func blocked(_ t: Double) -> Bool {
            let point = pivot + arm * t
            let surface = max(waterLevel ?? -.infinity, ground(point.x, point.z) ?? -.infinity)
            return point.y < surface + clearance
        }
        var t = 0.0
        while t < limit {
            let end = min(t + 0.05, limit)
            if blocked(end) {
                limit = end
                for _ in 0..<6 {
                    let mid = (t + limit) * 0.5
                    if blocked(mid) { limit = mid } else { t = mid }
                }
                limit = t
                break
            }
            t = end
        }
        let target = limit * Self.reach
        // Pull in immediately; damp only the return so a wall never clips.
        var next = dt == 0 ? target : min(target, boom + (target - boom) * (1 - exp(-9 * dt)))
        // The eye may end inside a second obstacle's padding after hitting
        // the first. Walk inwards so overlapping intervals resolve in one
        // pass. A returning eye cannot jump over a whole interval either.
        grazes.sort { $0.start > $1.start }
        for interval in grazes where next > interval.start {
            if next <= interval.end || (dt > 0 && boom <= interval.end) {
                next = interval.start
            }
        }
        boom = next
        camera.position = (pivot + arm * (boom / Self.reach)).clampedToWorld
    }

    public func draws(camera: Camera, cinematic: Bool = false) -> [Draw] {
        draws(camera: camera, cinematic: cinematic, ground: nil)
    }

    func draws(camera: Camera, cinematic: Bool, ground: Game?) -> [Draw] {
        guard cinematic || showsBody else { return [] }
        let placement = grounded ? ground.map { game in
            (left: game.sole(for: self, side: -1).pose, right: game.sole(for: self, side: 1).pose)
        } : nil
        return Traveler.draws(offset: V3(feet - camera.position), yaw: heading ?? camera.yaw,
                              cycle: cycle, stride: stride, breath: breath, swimming: swimming,
                              airborne: !grounded && !swimming, placement: placement)
    }
}

private extension CharacterObstacle {
    func meetsEdge(of upper: CharacterObstacle, near point: D3) -> Bool {
        guard upright, upper.upright, sphere == 0, upper.sphere == 0 else { return false }
        let p = upper.basis.inverse(point - upper.center)
        let edge = D3(min(upper.half.x, max(-upper.half.x, p.x)), 0,
                      min(upper.half.z, max(-upper.half.z, p.z)))
        let local = basis.inverse(upper.center - center + upper.basis.rotate(edge))
        return abs(local.x) <= half.x + 1e-6 && abs(local.z) <= half.z + 1e-6
    }
}

private extension D3 {
    var clampedToWorld: D3 {
        if inWorld { return self }
        return D3(Swift.min(1e13, Swift.max(-1e13, x)), Swift.min(1e13, Swift.max(-1e13, y)),
                  Swift.min(1e13, Swift.max(-1e13, z)))
    }
}

extension CharacterController {
    static func spawnHeight(under eye: D3, obstacles: [Entity], colliders: ColliderSource? = nil) -> Double? {
        var highest: Double?
        var shapes = [CharacterObstacle]()
        for entity in obstacles {
            shapes.removeAll(keepingCapacity: true)
            if let shape = colliders?.collider(of: entity) {
                CharacterObstacle.gather(entity, shape, near: eye, range: radius, into: &shapes)
            } else { shapes.append(CharacterObstacle(entity)) }
            for shape in shapes {
                if let span = shape.span(eye, radius), span.top <= eye.y && span.top > (highest ?? -.infinity) {
                    highest = span.top
                }
            }
        }
        return highest
    }

    func overlapsTrigger(_ box: Entity, colliders: ColliderSource? = nil) -> Bool {
        var shapes = [CharacterObstacle]()
        if let shape = colliders?.collider(of: box) {
            CharacterObstacle.gather(box, shape, near: feet, range: Self.radius + Self.height, into: &shapes)
        } else { shapes.append(CharacterObstacle(box)) }
        return shapes.contains {
            guard let span = $0.span(feet, Self.radius) else { return false }
            return feet.y < span.top && feet.y > span.clearance
        }
    }
}
