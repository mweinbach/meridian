import Foundation

extension Camera {
    /// The roll that turns this camera's level up vector onto a basis' +Y,
    /// for a basis whose -Z is the camera's forward. Nil when level.
    static func roll(of basis: Basis, level eye: Camera) -> Float? {
        var flat = eye
        flat.roll = nil
        let r = Float(atan2(-(basis.y * D3(flat.right)).sum(), (basis.y * D3(flat.up)).sum()))
        return abs(r) < 1e-6 ? nil : r
    }
}

extension Game {
    /// The stored camera entity whose view is `eye`: world position, yaw,
    /// pitch and roll expressed in its parent's frame. `parent` is the parent
    /// as posed (default: as presented now), so a camera under an animated
    /// rig lands where the author sees it. Scale and other fields are kept.
    public func placingCamera(_ id: String, at eye: Camera, parent posed: Entity? = nil) throws -> Entity {
        guard let entity = entities[id], entity.camera != nil else { throw TrackError("\(id) is not a camera entity") }
        guard eye.isValid else { throw TrackError("The view is not a valid camera") }
        var world = entity
        world.orientation = nil
        world.position = eye.position
        world.yaw = eye.yaw
        world.pitch = eye.pitch == 0 ? nil : eye.pitch
        world.roll = eye.roll == 0 ? nil : eye.roll
        guard let parent = entity.parent else { return world }
        guard let anchor = posed ?? presentedEntity(parent) else { throw TrackError("\(id) has no parent \(parent)") }
        world.scale = entity.scale * anchor.scale
        var local = world.relative(to: anchor)
        local.scale = entity.scale
        if let joint = entity.joint {
            let clock = poseClock
            let source = anchor.retarget.flatMap { assets.models[$0.source] }
            guard let model = assets.models[anchor.mesh],
                  let delta = model.jointDelta(joint, animation: anchor.animation, retarget: anchor.retarget,
                                               source: source, time: Float(clock.worldTick) / 60,
                                               sample: clock.sample(anchor)) else {
                throw TrackError("Cannot sample \(parent)'s joint \(joint) for \(id)")
            }
            try local.removeCameraJoint(delta)
        }
        guard local.position.inWorld else { throw TrackError("The view is out of range in \(parent)'s frame") }
        return local
    }
}

extension Entity {
    /// Invert the skin delta used by SceneGraph.applyJoint. That attachment
    /// orthogonalizes X, then Y, so do the same after applying the inverse
    /// linear map. This also undoes nonuniform animated joint stretch.
    mutating func removeCameraJoint(_ delta: GLTFAffine) throws {
        guard delta != .identity else { return }
        let a = D3(delta.x), b = D3(delta.y), c = D3(delta.z)
        let x = b.crossed(with: c), y = c.crossed(with: a), z = a.crossed(with: b)
        let determinant = (a * x).sum()
        guard determinant.isFinite, determinant > 0 else { throw TrackError("Cannot place \(id) on a collapsed or mirrored joint") }
        func inverse(_ p: D3) -> D3 {
            D3((x * p).sum(), (y * p).sum(), (z * p).sum()) / determinant
        }
        position = inverse(position - D3(delta.t))
        let axes = Basis(self)
        let u = inverse(axes.x), w = u.crossed(with: inverse(axes.y))
        guard u.norm > 0, w.norm > 0 else { throw TrackError("Cannot recover \(id)'s joint frame") }
        let right = u / u.norm, back = w / w.norm
        orientation = nil
        Basis(x: right, y: back.crossed(with: right), z: back).apply(to: &self)
    }
}
