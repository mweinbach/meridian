import Foundation

extension USDImportPlan {
    func lightColor(_ prim: USDPrim, at time: Double? = nil) -> (V3, Float) {
        let color = source.value(prim, "inputs:color", at: time)?.v3.map {
            V3(Float(max(0, $0.x.isFinite ? $0.x : 0)),
               Float(max(0, $0.y.isFinite ? $0.y : 0)),
               Float(max(0, $0.z.isFinite ? $0.z : 0)))
        } ?? V3(repeating: 1)
        let rawExposure = source.value(prim, "inputs:exposure", at: time)?.number ?? 0
        let exposure = rawExposure.isFinite ? min(60, max(-60, rawExposure)) : 0
        let rawIntensity = source.value(prim, "inputs:intensity", at: time)?.number ?? 1
        let base = rawIntensity.isFinite ? max(0, rawIntensity) : 0
        let scaled = base * pow(2, exposure)
        let intensity = scaled.isFinite ? Float(min(1e9, scaled)) : 1e9
        return (color, intensity)
    }

    func areaLightSample(_ prim: USDPrim, shape: AreaLightShape, base: AreaLight, at time: Double) -> AreaLight {
        let mpu = source.metersPerUnit
        let (color, intensity) = lightColor(prim, at: time)
        let clampSize: (Double) -> Float = { v in
            let safe = v.isFinite ? v : 1.0
            return Float(min(1e4, max(0.001, safe * mpu)))
        }
        var sample = base
        sample.color = color
        sample.intensity = intensity
        switch shape {
        case .rectangle:
            if let w = source.value(prim, "inputs:width", at: time)?.number { sample.width = clampSize(w) }
            if let h = source.value(prim, "inputs:height", at: time)?.number { sample.height = clampSize(h) }
        case .disk, .sphere:
            if let r = source.value(prim, "inputs:radius", at: time)?.number { sample.radius = clampSize(r) }
        case .tube:
            if let l = source.value(prim, "inputs:length", at: time)?.number { sample.width = clampSize(l) }
            if let r = source.value(prim, "inputs:radius", at: time)?.number { sample.radius = clampSize(r) }
        }
        if (shape == .rectangle || shape == .disk),
           let angle = source.value(prim, "inputs:shaping:cone:angle", at: time)?.number, angle.isFinite {
            if angle >= 89.99 {
                sample.spread = Float.pi
            } else {
                sample.spread = Float(min(Double.pi, max(0.01, angle * 2.0 * .pi / 180.0)))
            }
        }
        if let enabled = source.value(prim, "meridian:enabled", at: time)?.number {
            sample.enabled = enabled == 0 ? false : nil
        }
        return sample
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
        if let casts = source.number(prim, "meridian:castsShadow") {
            light.castsShadow = casts != 0
        }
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

    mutating func importAreaLight(_ prim: USDPrim, world: USDAffine, owner: String?) throws {
        let mpu = source.metersPerUnit
        let (color, intensity) = lightColor(prim)
        let shape: AreaLightShape
        var width: Float = 1.0
        var height: Float = 1.0
        var radius: Float = 0.5
        switch prim.type {
        case "RectLight":
            shape = .rectangle
            width = Float((source.number(prim, "inputs:width") ?? 1.0) * mpu)
            height = Float((source.number(prim, "inputs:height") ?? 1.0) * mpu)
        case "DiskLight":
            shape = .disk
            radius = Float((source.number(prim, "inputs:radius") ?? 0.5) * mpu)
        case "SphereLight":
            shape = .sphere
            radius = Float((source.number(prim, "inputs:radius") ?? 0.5) * mpu)
        case "CylinderLight":
            shape = .tube
            width = Float((source.number(prim, "inputs:length") ?? 1.0) * mpu)
            radius = Float((source.number(prim, "inputs:radius") ?? 0.5) * mpu)
        default:
            return
        }
        let clampSize: (Float) -> Float = { min(1e4, max(0.001, $0)) }
        var area = AreaLight(
            shape: shape,
            color: color,
            intensity: intensity,
            width: clampSize(width),
            height: clampSize(height),
            radius: clampSize(radius)
        )
        if source.number(prim, "inputs:normalize").map({ $0 != 0 }) == true {
            area.normalize = true
        }
        if (shape == .rectangle || shape == .disk),
           let angle = source.number(prim, "inputs:shaping:cone:angle"), angle < 89.99 {
            let fullRad = Float(angle * 2.0 * .pi / 180.0)
            area.spread = min(Float.pi, max(0.01, fullRad))
        }
        if source.number(prim, "meridian:twoSided").map({ $0 != 0 }) == true { area.twoSided = true }
        if source.number(prim, "meridian:visibleInCamera").map({ $0 != 0 }) == true { area.visibleInCamera = true }
        if let range = source.number(prim, "meridian:range") {
            area.range = Float(min(1e6, max(0.01, range)))
        }
        if let casts = source.number(prim, "meridian:castsShadow") { area.castsShadow = casts != 0 }
        if let bias = source.number(prim, "meridian:shadowBias") {
            area.shadowBias = Float(min(0.1, max(0.0, bias)))
        }
        if source.number(prim, "meridian:enabled").map({ $0 == 0 }) == true { area.enabled = false }
        guard area.isValid else {
            report.warnings.append("\(prim.path): area light outside the supported range skipped")
            return
        }
        let hasAnimatedXform = prim.attributes.contains { $0.key.hasPrefix("xformOp:") && !$0.value.samples.isEmpty }
        if !hasAnimatedXform, let owner, let i = entities.firstIndex(where: { $0.id == owner && $0.areaLight == nil }),
           let p = placed[owner], (p.position - world.t).norm < 1e-4 {
            entities[i].areaLight = area
            areaLightPrims[entities[i].id] = prim.path
            return
        }
        guard let (position, basis, rawScale) = world.decomposed(), position.inWorld else {
            report.warnings.append("\(prim.path): area light transform outside the world limits skipped")
            return
        }
        let id = uniqueID(prim)
        var e = Entity(id: id, mesh: "cube", position: position, hidden: true)
        e.parent = owner
        e.areaLight = area
        frames[id] = prim.path
        areaLightPrims[id] = prim.path
        place(&e, position: position, basis: basis, scale: rawScale / mpu)
        entities.append(e)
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
