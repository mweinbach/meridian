import Foundation

/// An entity seen by a camera: how much of the frame its bounds cover, by
/// frustum coverage of draw bounds. Occlusion is not tested.
public struct ShotVisibility: Codable, Sendable, Equatable {
    public let id: String
    /// Fraction of the frame covered by the entity's screen bounds, 0...1.
    public let coverage: Double
    /// Bounds centre in the frame, -1...1 from left to right and bottom to top.
    public let x, y: Double
    /// Meters along the view to the nearest bound.
    public let distance: Double
}

/// Depth of field at a subject for a thin lens with the camera's gate.
public struct FocusReport: Codable, Sendable, Equatable {
    public let subject: String
    public let distance: Double
    public let focusDistance: Double?
    public let focalLengthMM, circleOfConfusionMM, acceptableMM: Double
    public let near, far: Double?
    public let inFocus: Bool
}

extension Game {
    /// A fork posed at a sequence tick, with the shot pinned when named.
    public func posed(sequence name: String, at tick: Int, shot: String? = nil) throws -> Game {
        guard let sequence = cutscenes[name] else { throw TrackError("No sequence named \(name)") }
        guard (0..<sequence.duration).contains(tick) else { throw TrackError("tick must be 0..<\(sequence.duration)") }
        let game = try fork()
        try game.playCutscene(name)
        if let shot { try game.pinShot(shot) }
        game.step(ticks: tick)
        return game
    }

    /// The entities and their descendants, by Cryptomatte identity.
    func objects(_ ids: Set<String>) -> [UInt32: String] {
        var result = [UInt32: String]()
        for (id, entity) in entities.sorted(by: { $0.key < $1.key }) {
            var cursor: Entity? = entity, owner: String?
            while let current = cursor, owner == nil {
                if ids.contains(current.id) { owner = current.id }
                cursor = current.parent.flatMap { entities[$0] }
            }
            if let owner { result[ObjectMatte.id(id)] = owner }
        }
        return result
    }

    /// World-space bounds of the entities' draws as currently posed.
    public func bounds(of ids: [String], scene: RenderScene? = nil) -> (low: D3, high: D3)? {
        let scene = scene ?? self.scene(indirect: false)
        let owners = objects(Set(ids))
        var low = D3(repeating: .infinity), high = -low, found = false
        for draw in scene.allDraws where owners[draw.object] != nil {
            let box = draw.mesh.bounds
            for i in 0..<8 {
                let corner = V3(i & 1 == 0 ? box.low.x : box.high.x, i & 2 == 0 ? box.low.y : box.high.y,
                                i & 4 == 0 ? box.low.z : box.high.z)
                let p = scene.camera.position + D3(draw.transform(corner))
                low = D3(min(low.x, p.x), min(low.y, p.y), min(low.z, p.z))
                high = D3(max(high.x, p.x), max(high.y, p.y), max(high.z, p.z))
                found = true
            }
        }
        if !found {
            // Entities without geometry frame by their origin.
            for id in ids {
                guard let p = presentedEntity(id)?.position else { continue }
                low = D3(min(low.x, p.x), min(low.y, p.y), min(low.z, p.z))
                high = D3(max(high.x, p.x), max(high.y, p.y), max(high.z, p.z))
                found = true
            }
        }
        return found ? (low, high) : nil
    }

    /// Place `eye` so the entities' bounding sphere fills `fill` of the
    /// narrower frame axis, seen from `direction` (pointing from the subject
    /// toward the camera; default the current direction), aimed and focused on it.
    public func framing(_ ids: [String], fill: Double, direction: D3? = nil, from eye: Camera? = nil,
                        aspect: Double = 16.0 / 9.0) throws -> Camera {
        guard (0.01...1).contains(fill) else { throw TrackError("fill must be 0.01...1") }
        guard !ids.isEmpty, ids.allSatisfy({ entities[$0] != nil }) else { throw TrackError("Name existing entities to frame") }
        var eye = eye ?? viewCamera
        guard let box = bounds(of: ids, scene: scene(indirect: false, from: eye, aspect: Float(aspect))) else {
            throw TrackError("Nothing to frame")
        }
        let centre = (box.low + box.high) * 0.5, radius = max(0.05, (box.high - box.low).norm / 2)
        var toward = direction ?? (eye.position - centre)
        if toward.norm < 1e-6 { toward = -D3(eye.forward) }
        toward = toward * (1 / toward.norm)
        let vertical = Double(eye.fovY), horizontal = 2 * atan(tan(vertical / 2) * aspect)
        let distance: Double
        if eye.isOrthographic {
            let height = Float(2 * radius / (fill * min(1, aspect)))
            guard Camera.heightRange.contains(height), 2 * radius <= Double(eye.far - eye.near) else {
                throw TrackError("Subject does not fit the camera span or clipping range")
            }
            eye.orthographicHeight = height
            distance = min(Double(eye.far) - radius, max(Double(eye.near) + radius, (eye.position - centre).norm))
        } else {
            distance = radius / sin(fill * min(vertical, horizontal) / 2)
        }
        eye.position = centre + toward * distance
        eye.aim(at: centre, autofocus: true)
        return eye
    }

    /// The first collider on the line from a camera position to the centre of
    /// the framed entities, unless it is one of them: the camera is inside or behind it.
    public func obstruction(of ids: [String], from position: D3) -> ColliderHit? {
        guard let box = bounds(of: ids), let hit = castSegment(from: position, to: (box.low + box.high) * 0.5),
              !ids.contains(hit.id) else { return nil }
        return hit
    }

    /// Entities whose bounds fall in the frame, largest first.
    public func visibleEntities(from eye: Camera? = nil, aspect: Double = 16.0 / 9.0, minimum: Double = 0.0001) -> [ShotVisibility] {
        let scene = self.scene(indirect: false, from: eye, aspect: Float(aspect))
        let camera = scene.camera, forward = camera.forward, right = camera.right, up = camera.up
        let ty = Double(camera.verticalExtent), tx = ty * aspect
        let owners = objects(Set(entities.keys))
        var boxes = [String: (low: SIMD2<Double>, high: SIMD2<Double>, near: Double, area: Double)]()
        for draw in scene.allDraws {
            guard let id = owners[draw.object] else { continue }
            let box = draw.mesh.bounds
            // Project the box's corners in front of the near plane and the
            // points where its edges cross it: the hull of a clipped box.
            let corners = (0..<8).map { i in
                draw.transform(V3(i & 1 == 0 ? box.low.x : box.high.x, i & 2 == 0 ? box.low.y : box.high.y,
                                  i & 4 == 0 ? box.low.z : box.high.z))
            }
            let depth = corners.map { Double(dot($0, forward)) }, plane = Double(camera.near)
            var points = (0..<8).filter { depth[$0] >= plane }.map { corners[$0] }
            for a in 0..<8 { for bit in [1, 2, 4] where a & bit == 0 {
                let b = a | bit
                guard (depth[a] < plane) != (depth[b] < plane) else { continue }
                let t = Float((plane - depth[a]) / (depth[b] - depth[a]))
                points.append(corners[a] + (corners[b] - corners[a]) * t)
            } }
            guard !points.isEmpty, let near = depth.min(), near <= Double(camera.far) else { continue }
            var low = SIMD2<Double>(repeating: .infinity), high = -low
            for p in points {
                let z = camera.isOrthographic ? 1 : max(plane, Double(dot(p, forward)))
                let q = SIMD2(Double(dot(p, right)) / z / tx, Double(dot(p, up)) / z / ty)
                low = pointwiseMin(low, q)
                high = pointwiseMax(high, q)
            }
            let a = pointwiseMax(low, [-1, -1]), b = pointwiseMin(high, [1, 1])
            guard b.x > a.x, b.y > a.y else { continue }
            let area = (b.x - a.x) * (b.y - a.y) / 4
            if let old = boxes[id] {
                boxes[id] = (pointwiseMin(old.low, a), pointwiseMax(old.high, b), min(old.near, max(0, near)), min(1, old.area + area))
            } else { boxes[id] = (a, b, max(0, near), area) }
        }
        return boxes.compactMap { id, box in
            box.area < minimum ? nil : ShotVisibility(id: id, coverage: box.area, x: (box.low.x + box.high.x) / 2,
                                                       y: (box.low.y + box.high.y) / 2, distance: box.near)
        }.sorted { ($0.coverage, $1.id) > ($1.coverage, $0.id) }
    }

    /// Whether a subject is inside the camera's depth of field. The acceptable
    /// circle of confusion defaults to the gate height over 800 (0.03 mm full frame).
    public func focus(on id: String, from eye: Camera? = nil, acceptableMM: Double? = nil) throws -> FocusReport {
        guard entities[id] != nil else { throw TrackError("No entity named \(id)") }
        let eye = eye ?? viewCamera
        let box = bounds(of: [id], scene: scene(indirect: false, from: eye))
        let centre = box.map { ($0.low + $0.high) * 0.5 } ?? presentedEntity(id)!.position
        let distance = max(0.01, ((centre - eye.position) * D3(eye.forward)).sum())
        let gate = Double(eye.lens?.sensorHeightMM ?? 24)
        let f = gate / (2 * tan(Double(eye.fovY) / 2)), limit = acceptableMM ?? gate / 800
        guard !eye.isOrthographic, let lens = eye.lens else {
            return FocusReport(subject: id, distance: distance, focusDistance: nil, focalLengthMM: f, circleOfConfusionMM: 0,
                               acceptableMM: limit, near: nil, far: nil, inFocus: true)
        }
        let n = Double(lens.fStop), s1 = Double(lens.focusDistance ?? 5) * 1000, s2 = distance * 1000
        let coc = s1 > f ? f * f / n * abs(s2 - s1) / (s2 * (s1 - f)) : .infinity
        let hyperfocal = f * f / (n * limit) + f
        let near = s1 * (hyperfocal - f) / (hyperfocal + s1 - 2 * f) / 1000
        let far = s1 < hyperfocal ? s1 * (hyperfocal - f) / (hyperfocal - s1) / 1000 : nil
        return FocusReport(subject: id, distance: distance, focusDistance: s1 / 1000, focalLengthMM: f, circleOfConfusionMM: coc,
                           acceptableMM: limit, near: near, far: far, inFocus: coc <= limit)
    }
}
