import Foundation

/// A camera carried by an entity. The posed entity places it: local -Z looks
/// forward and +Y is up, so an unparented camera's yaw, pitch and roll are the view's.
public struct CameraRig: Codable, Equatable, Sendable {
    public static let defaultSensorHeightMM: Float = 24
    /// Vertical field of view in radians. Exclusive with `focalLength`.
    public var fovY: Float?
    /// Vertical span in world metres for a parallel projection.
    public var orthographicHeight: Float?
    /// Lens focal length in millimetres against `sensorHeightMM`.
    public var focalLength: Float?
    public var sensorHeightMM: Float?
    /// Aperture. Nil renders a pinhole with everything in focus.
    public var fStop: Float?
    /// Plane of focus in metres along the view axis, default 5.
    public var focusDistance: Float?
    /// Keep this entity in focus. Wins over `focusDistance`.
    public var focusTarget: String?
    /// World offset from the focus target's origin.
    public var focusOffset: D3?
    public var near, far: Float?

    public init(fovY: Float? = nil, focalLength: Float? = nil, sensorHeightMM: Float? = nil, fStop: Float? = nil,
                focusDistance: Float? = nil, focusTarget: String? = nil, focusOffset: D3? = nil,
                near: Float? = nil, far: Float? = nil, orthographicHeight: Float? = nil) {
        self.fovY = fovY
        self.orthographicHeight = orthographicHeight
        self.focalLength = focalLength
        self.sensorHeightMM = sensorHeightMM
        self.fStop = fStop
        self.focusDistance = focusDistance
        self.focusTarget = focusTarget
        self.focusOffset = focusOffset
        self.near = near
        self.far = far
    }

    public var gate: Float { sensorHeightMM ?? Self.defaultSensorHeightMM }

    public var verticalFieldOfView: Float {
        guard let focalLength else { return fovY ?? 1.05 }
        return 2 * atanf(gate * 0.5 / focalLength)
    }

    /// The focal length that gives a vertical field of view on a gate.
    public static func focalLength(fovY: Float, sensorHeightMM: Float = defaultSensorHeightMM) -> Float {
        sensorHeightMM * 0.5 / tanf(fovY * 0.5)
    }

    public var problem: String? {
        if let orthographicHeight {
            if !Camera.heightRange.contains(orthographicHeight) { return "orthographicHeight must be 0.00001...1e9 m" }
            if fovY != nil || focalLength != nil || fStop != nil {
                return "Choose orthographicHeight or the perspective lens controls"
            }
        }
        if fovY != nil && focalLength != nil { return "Give fovY or focalLength, not both" }
        if let fovY, !(0.01...3.13).contains(fovY) { return "fovY must be 0.01...3.13 radians" }
        if let focalLength, !(1...5000).contains(focalLength) { return "focalLength must be 1...5000 mm" }
        if !(1...70).contains(gate) { return "sensorHeightMM must be 1...70" }
        if !(0.01...3.13).contains(verticalFieldOfView) { return "The focal length and gate give a field of view outside 0.01...3.13" }
        if let fStop, !(0.7...64).contains(fStop) { return "fStop must be 0.7...64" }
        if let focusDistance, !(0.01...1e9).contains(focusDistance) { return "focusDistance must be 0.01...1e9 m" }
        if focusOffset != nil && focusTarget == nil { return "focusOffset needs a focusTarget" }
        if let focusOffset, !focusOffset.inWorld { return "focusOffset is out of range" }
        let near = near ?? 0.1, far = far ?? 50_000
        if !(near >= 0.0001 && near < far && far <= 1e9) { return "Use 0.0001 ≤ near < far ≤ 1e9" }
        return nil
    }

    func validate(on entity: Entity, in entities: [String: Entity]) throws {
        if let problem { throw TrackError("Camera \(entity.id): \(problem)") }
        if entity.collides { throw TrackError("Camera \(entity.id) cannot carry a collider") }
        if let target = focusTarget, entities[target] == nil { throw TrackError("Camera \(entity.id) focuses on unknown \(target)") }
    }

    /// A track may only write the field of view the rig is authored with.
    static func trackProblem(_ path: String, on entity: Entity) -> String? {
        guard let rig = entity.camera else { return "\(path) needs a camera on \(entity.id)" }
        if path == "camera.orthographicHeight" && rig.orthographicHeight == nil { return "Set orthographicHeight before animating it" }
        if rig.orthographicHeight != nil && ["camera.fovY", "camera.focalLength", "camera.fStop"].contains(path) {
            return "Animate camera.orthographicHeight on an orthographic camera"
        }
        if path == "camera.fovY" && rig.focalLength != nil { return "\(entity.id) uses focalLength; animate camera.focalLength" }
        if path == "camera.focalLength" && rig.focalLength == nil { return "\(entity.id) uses fovY; set focalLength to animate it" }
        return nil
    }
}

extension Game {
    /// A shot or `camera.*` track keeps its camera component.
    func validateCamera(_ entity: Entity) throws {
        try entity.camera?.validate(on: entity, in: entities)
        guard entities[entity.id]?.camera != nil, entity.camera == nil else { return }
        for (name, sequence) in cutscenes {
            if sequence.shots?.contains(where: { $0.camera == entity.id }) == true {
                throw TrackError("Sequence \(name) has a shot through \(entity.id); unbind it before removing the camera")
            }
            if sequence.tracks?.contains(where: { $0.target == .entity(entity.id) && $0.path.hasPrefix("camera.") }) == true {
                throw TrackError("Sequence \(name) animates the camera of \(entity.id)")
            }
        }
        for (name, loop) in animations where loop.tracks.contains(where: { $0.target == .entity(entity.id) && $0.path.hasPrefix("camera.") }) {
            throw TrackError("Loop \(name) animates the camera of \(entity.id)")
        }
    }

    /// Point focus targets at a renamed entity. Studio renames call this
    /// alongside `renameLoopTargets` and `Cutscene.renamingActor`.
    public func renameCameraTargets(_ old: String, to name: String) {
        for id in entities.keys.sorted() where entities[id]?.camera?.focusTarget == old {
            guard var entity = entities[id] else { continue }
            entity.camera?.focusTarget = name
            try? upsert(entity)
        }
    }

    /// Entities with a camera component, by ID.
    public var cameraIDs: [String] { entities.values.filter { $0.camera != nil }.map(\.id).sorted() }

    /// The view through a camera entity at its presented pose, or nil.
    public func cameraView(_ id: String) -> Camera? {
        // The posed entity carries camera.* tracks as well as its transform.
        guard entities[id]?.camera != nil, let posed = presentedEntity(id), let rig = posed.camera else { return nil }
        let basis = Basis(posed), forward = basis.rotate(D3(0, 0, -1))
        var eye = Camera(position: posed.position, yaw: Float(atan2(forward.x, -forward.z)),
                         pitch: Float(asin(min(1, max(-1, forward.y)))), fovY: rig.verticalFieldOfView,
                         near: rig.near ?? camera.near, far: rig.far ?? camera.far, orthographicHeight: rig.orthographicHeight)
        eye.roll = Camera.roll(of: basis, level: eye)
        if rig.fStop == nil && !eye.isOrthographic { eye.pinholeSensorHeightMM = rig.sensorHeightMM }
        if let fStop = rig.fStop {
            var focus = rig.focusDistance ?? 5
            if let id = rig.focusTarget, let subject = presentedEntity(id) {
                focus = Self.focusDistance(from: eye, to: subject.position + (rig.focusOffset ?? .zero))
            }
            eye.lens = CameraLens(fStop: fStop, focusDistance: focus, sensorHeightMM: rig.sensorHeightMM)
        }
        return eye.isValid ? eye : nil
    }

    /// Distance to the plane of focus through a point, along the view axis.
    static func focusDistance(from eye: Camera, to point: D3) -> Float {
        let delta = point - eye.position
        let axial = (delta * D3(eye.forward)).sum()
        return min(1e9, max(0.01, Float(axial > 0.01 ? axial : delta.norm)))
    }
}
