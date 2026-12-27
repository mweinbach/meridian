import Foundation

extension USDImportPlan {
    /// Millimetres per stored lens unit. The schema stores tenths of a stage
    /// unit; a gate that reads outside 1...70 mm that way was written in
    /// millimetres, as Meridian's default export and many DCCs do.
    func lensScale(_ prim: USDPrim) -> Double {
        let gate = source.number(prim, "verticalAperture") ?? 15.2908
        let k = 100 * source.metersPerUnit
        return (1...70).contains(gate * k) ? k : 1
    }

    /// The prim's lens as a camera component, at a time code or the default.
    func rig(_ prim: USDPrim, at time: Double? = nil) -> CameraRig {
        let k = lensScale(prim)
        let gate = (source.value(prim, "verticalAperture", at: time)?.number ?? 15.2908) * k
        let focal = (source.value(prim, "focalLength", at: time)?.number ?? 50) * k
        var rig = CameraRig(focalLength: Float(focal), sensorHeightMM: Float(gate))
        if source.value(prim, "projection")?.text == "orthographic" {
            // USD aperture is in tenths of a stage unit. It is the world span
            // for an orthographic camera, independent of the lens convention.
            let aperture = source.value(prim, "verticalAperture", at: time)?.number ?? 15.2908
            rig = CameraRig(orthographicHeight: Float(aperture * source.metersPerUnit * 0.1))
        } else if let stop = source.value(prim, "fStop", at: time)?.number, stop > 0 {
            rig.fStop = Float(stop)
            if let focus = source.value(prim, "focusDistance", at: time)?.number, focus > 0 {
                rig.focusDistance = Float(focus * source.metersPerUnit)
            }
        }
        if let range = source.value(prim, "clippingRange", at: time)?.numbers, range.count == 2 {
            rig.near = Float(range[0] * source.metersPerUnit)
            rig.far = Float(range[1] * source.metersPerUnit)
        }
        return rig
    }

    /// A camera entity at the prim, unscaled, with the prim's lens.
    mutating func cameraEntity(_ prim: USDPrim, world: USDAffine, parent: String?) throws -> String? {
        guard let (position, basis, rawScale) = world.decomposed(), position.inWorld else {
            report.warnings.append("\(prim.path): camera transform outside the world limits skipped")
            return nil
        }
        var rig = rig(prim)
        if let problem = rig.problem {
            // Keep the field of view; drop lens settings Meridian cannot hold.
            let fov = min(3.13, max(0.01, rig.verticalFieldOfView.isFinite ? rig.verticalFieldOfView : 1.05))
            rig = CameraRig(fovY: fov)
            report.warnings.append("\(prim.path): \(problem); imported with a \(USDNumber.text(fov)) rad field of view only")
        }
        let id = uniqueID(prim)
        var e = Entity(id: id, position: position)
        e.parent = parent
        e.camera = rig
        frames[id] = prim.path
        if hides(e) { e.hidden = true }
        place(&e, position: position, basis: basis, scale: rawScale / source.metersPerUnit)
        // A camera is never drawn, so its own scale only reaches its children.
        cameraIDs.append(id)
        entities.append(e)
        return id
    }

    /// The first lat-long dome with a readable EXR or Radiance map becomes the sky light.
    mutating func importDome(_ prim: USDPrim, world: USDAffine) throws {
        guard sky == nil else { report.warnings.append("\(prim.path): only the first dome light becomes the sky"); return }
        let format = source.value(prim, "inputs:texture:format")?.text ?? "automatic"
        guard ["latlong", "automatic"].contains(format) else {
            report.warnings.append("\(prim.path): \(format) dome maps are not imported; use latlong")
            return
        }
        guard let file = source.value(prim, "inputs:texture:file")?.text, !file.isEmpty else {
            report.warnings.append("\(prim.path): dome light has no inputs:texture:file; skipped")
            return
        }
        guard let data = source.asset(file), !data.isEmpty else {
            report.warnings.append("\(prim.path): dome light texture '\(file)' is missing or unreadable; skipped")
            return
        }
        let radiance: Data
        switch (file as NSString).pathExtension.lowercased() {
        case "hdr": radiance = data
        case "exr":
            let layers: ImageLayers
            do { layers = try ImageLayers(exr: data) } catch {
                report.warnings.append("\(prim.path): \(file) is not a readable OpenEXR (\(error))")
                return
            }
            let r = layers.channels["R"] ?? layers.channels["r"] ?? layers.channels["rgba.R"] ?? layers.channels["Y"]
            let g = layers.channels["G"] ?? layers.channels["g"] ?? layers.channels["rgba.G"] ?? layers.channels["Y"]
            let b = layers.channels["B"] ?? layers.channels["b"] ?? layers.channels["rgba.B"] ?? layers.channels["Y"]
            guard let r, let g, let b, layers.width > 0, layers.height > 0,
                  r.count == layers.width * layers.height, g.count == r.count, b.count == r.count else {
                report.warnings.append("\(prim.path): \(file) has no readable RGB or Y OpenEXR channels")
                return
            }
            let pixels = (0..<r.count).map { V3(r[$0], g[$0], b[$0]) }
            radiance = HDRFrame(width: layers.width, height: layers.height, pixels: pixels).radiance()
        default:
            report.warnings.append("\(prim.path): dome maps must be .exr or .hdr")
            return
        }
        do { _ = try EnvironmentProbe(radiance: radiance) } catch {
            report.warnings.append("\(prim.path): \(file): \(error)")
            return
        }
        let x = world.x / max(1e-12, (world.x * world.x).sum().squareRoot())
        let (color, intensity) = lightColor(prim)
        let peak = max(color.x, color.y, color.z)
        let totalIntensity = intensity * peak
        var light = SkyLight(map: options.name + "/sky", rotation: Float(atan2(-x.z, x.x)),
                             intensity: totalIntensity, tint: peak > 0 ? color / peak : V3(repeating: 1))
        if !light.rotation.isFinite { light.rotation = 0 }
        guard light.isValid else {
            report.warnings.append("\(prim.path): dome light intensity \(totalIntensity) or tint is outside the supported range (0...10000); skipped")
            return
        }
        let path = "\(options.textureFolder)/\(options.name)/sky.hdr"
        environments.append((light.map, path, radiance))
        sky = light
    }
}
