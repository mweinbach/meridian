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
        guard entity.joint == nil else { throw TrackError("\(id) follows a joint; move its parent") }
        var world = entity
        world.position = eye.position
        world.yaw = eye.yaw
        world.pitch = eye.pitch == 0 ? nil : eye.pitch
        world.roll = eye.roll == 0 ? nil : eye.roll
        guard let parent = entity.parent else { return world }
        guard let anchor = posed ?? presentedEntity(parent) else { throw TrackError("\(id) has no parent \(parent)") }
        world.scale = entity.scale * anchor.scale
        var local = world.relative(to: anchor)
        local.scale = entity.scale
        guard local.position.inWorld else { throw TrackError("The view is out of range in \(parent)'s frame") }
        return local
    }
}
