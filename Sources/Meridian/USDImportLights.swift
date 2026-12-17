import Foundation

extension USDImportPlan {
    func lightColor(_ prim: USDPrim) -> (V3, Float) {
        let color = source.value(prim, "inputs:color")?.v3.map { V3(pointwiseMax($0, .zero)) } ?? V3(repeating: 1)
        let exposure = source.number(prim, "inputs:exposure") ?? 0
        let intensity = Float((source.number(prim, "inputs:intensity") ?? 1) * pow(2, exposure))
        return (color, max(0, intensity))
    }

    mutating func importLight(_ prim: USDPrim, world: USDAffine, owner: String?) throws {
        let (color, intensity) = lightColor(prim)
        var frame = world
        let attach = owner.flatMap { id in entities.firstIndex { $0.id == id && $0.light == nil } }
        if let i = attach, let p = placed[entities[i].id] {
            let entityFrame = USDAffine(x: p.basis.x * p.scale.x, y: p.basis.y * p.scale.y, z: p.basis.z * p.scale.z, t: p.position)
            guard let inverse = entityFrame.inverse else { return }
            frame = world.then(inverse)
        }
        var light = PointLight(position: frame.t, color: color, intensity: intensity,
                               radius: Float(source.number(prim, "meridian:range") ?? 10))
        if let angle = source.number(prim, "inputs:shaping:cone:angle"), angle < 90 {
            let outer = Float(min(angle, 89.9) * .pi / 180)
            let softness = Float(source.number(prim, "inputs:shaping:cone:softness") ?? 0)
            let inner = Float(source.number(prim, "meridian:innerAngle") ?? Double(outer * (1 - min(1, max(0, softness)))))
            let axis = -frame.z
            let length = (axis * axis).sum().squareRoot()
            if length > 0 { light.cone = SpotCone(direction: V3(axis / length), inner: min(inner, outer - 0.001), outer: outer) }
        }
        guard light.isValid else { report.warnings.append("\(prim.path): light outside the supported range skipped"); return }
        if let i = attach { entities[i].light = light } else { worldLights.append(light) }
    }

    mutating func importCamera(_ prim: USDPrim, world: USDAffine) throws {
        guard options.camera else { return }
        guard camera == nil else { report.warnings.append("\(prim.path): only the first camera is imported"); return }
        if source.value(prim, "projection")?.text == "orthographic" { report.warnings.append("\(prim.path): orthographic projection imported as perspective") }
        let back = world.z / max(1e-12, (world.z * world.z).sum().squareRoot())
        let forward = -back
        let focal = source.number(prim, "focalLength") ?? 50
        let aperture = source.number(prim, "verticalAperture") ?? 15.2908
        var eye = Camera(position: world.t, yaw: Float(atan2(forward.x, -forward.z)),
                         pitch: Float(asin(max(-1, min(1, forward.y)))), fovY: Float(2 * atan(aperture * 0.5 / max(focal, 1e-6))))
        if let range = source.value(prim, "clippingRange")?.numbers, range.count == 2 {
            eye.near = Float(max(0.0001, range[0] * source.metersPerUnit))
            eye.far = Float(min(1e9, range[1] * source.metersPerUnit))
        }
        if let stop = source.number(prim, "fStop"), stop > 0 {
            eye.lens = CameraLens(fStop: Float(stop), focusDistance: source.number(prim, "focusDistance").map { Float($0 * source.metersPerUnit) })
        }
        eye.fovY = min(3.13, max(0.01, eye.fovY))
        if let basis = world.decomposed()?.basis { eye.roll = Camera.roll(of: basis, level: eye) }
        guard eye.isValid else { report.warnings.append("\(prim.path): camera outside the supported range skipped"); return }
        camera = eye
    }
}
