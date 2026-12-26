import Foundation
import Meridian

extension Catalog {
    static let viewpoint = Operation("Preview from an independent camera. Omit lens for pinhole. A lens can focus on lookAt.", required: ["position", "lookAt"], [
        "position": "world-space eye", "lookAt": "world-space aim and optional autofocus point",
        "orthographicHeight": "parallel projection vertical span in metres, omit fovY and lens",
        "fovY": "vertical field of view in radians", "near": "near plane", "far": "far plane", "lens": "thin-lens settings"
    ])
    static let reach = Operation("Bend a named limb using a model-space goal and optional pole.", required: ["root", "joint", "end", "target"], [
        "root": "shoulder or hip", "joint": "elbow or knee", "end": "hand or foot",
        "target": "end joint goal [x,y,z]", "pole": "bend toward this model-space point"
    ])
}

extension Arguments {
    func reach() throws -> LimbTarget? {
        guard let target = fields["reach"] else { return nil }
        return try Catalog.reach.decode(target, at: "reach") { a in
            try LimbTarget(root: a.string("root"), joint: a.string("joint"), end: a.string("end"),
                           target: a.vector("target", default: .zero), pole: a.fields["pole"]?.vector("pole"))
        }
    }

    func viewpoint(default original: Camera) throws -> Camera? {
        guard let value = fields["viewpoint"] else { return nil }
        return try Catalog.viewpoint.decode(value, at: "viewpoint") { a in
            let eye: D3 = try a.vector("position", default: .zero)
            let target: D3 = try a.vector("lookAt", default: .zero)
            let aim = target - eye
            let radial = hypot(aim.x, aim.z), range = hypot(aim.y, radial)
            guard range > 1e-8, range.isFinite else { throw Fault("Choose distinct eye and aim positions") }
            var lens: CameraLens? = try a.patch("lens", nil, schema: Catalog.lens)
            if lens?.focusDistance == nil { lens?.focusDistance = Float(range) }
            let height = try a.fields["orthographicHeight"].map { _ in try a.float("orthographicHeight", default: 1) }
            if height != nil && (a.fields["fovY"] != nil || lens != nil) {
                throw Fault("Give orthographicHeight alone for a parallel preview")
            }
            let camera = try Camera(position: eye, yaw: Float(atan2(aim.x, -aim.z)), pitch: Float(atan2(aim.y, radial)),
                                    fovY: a.float("fovY", default: original.fovY), near: a.float("near", default: original.near),
                                    far: a.float("far", default: original.far), lens: lens,
                                    orthographicHeight: height)
            guard camera.isValid else { throw Fault("Invalid preview camera") }
            return camera
        }
    }
}
