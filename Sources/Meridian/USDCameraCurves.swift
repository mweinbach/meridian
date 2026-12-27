import Foundation

/// Time-sampled `UsdGeomCamera` lens attributes. With `units` the lens is in
/// tenths of a stage unit, as the schema defines it (a 50 mm lens on a metre
/// stage is 0.5); without, focal length and a 24 mm gate are written in
/// millimetres as the original exporter did. Either way the ratio gives the
/// same field of view. `fStop` 0 means a pinhole.
struct USDCameraCurves {
    var clipping, focal, horizontal, vertical, fStop, focus, transform: USDCurve
    var lens = false
    private var orthographic = false
    let units: Bool
    let aspect: Float

    init(tolerance: Double?, units: Bool, aspect: Float) {
        clipping = USDCurve(tolerance: tolerance)
        focal = clipping; horizontal = clipping; vertical = clipping; fStop = clipping; focus = clipping; transform = clipping
        self.units = units
        self.aspect = aspect
    }

    /// Millimetres to the stage's tenths of a metre.
    static let tenthsOfAMetre: Float = 0.01

    mutating func add(_ eye: Camera, time: Int, placement: Bool) {
        let gate = units ? (eye.lens?.sensorHeightMM ?? CameraRig.defaultSensorHeightMM) : 24
        let scale = units ? Self.tenthsOfAMetre : 1
        clipping.add(time, [Double(eye.near), Double(eye.far)])
        focal.add(time, [Double(gate * 0.5 / tanf(eye.fovY * 0.5) * scale)])
        let aperture = eye.orthographicHeight.map { $0 * 10 } ?? (gate * scale)
        orthographic = eye.isOrthographic
        horizontal.add(time, [Double(aperture * aspect)])
        vertical.add(time, [Double(aperture)])
        lens = lens || eye.lens != nil
        fStop.add(time, [Double(eye.lens?.fStop ?? 0)])
        focus.add(time, [Double(eye.lens?.focusDistance ?? 0)])
        if placement {
            let f = D3(eye.forward), r = D3(eye.right), u = D3(eye.up)
            transform.add(time, USDAffine(x: r, y: u, z: -f, t: eye.position).values)
        }
    }

    /// Lens attributes in the original exporter's order, then the placement.
    func write(_ out: inout USDText) {
        out.curve("float2 clippingRange", clipping, format: USDFormat.float2)
        out.curve("float focalLength", focal, format: USDFormat.float)
        out.curve("float horizontalAperture", horizontal, format: USDFormat.float)
        out.curve("float verticalAperture", vertical, format: USDFormat.float)
        if lens || units {
            out.curve("float fStop", fStop, format: USDFormat.float)
            out.curve("float focusDistance", focus, format: USDFormat.float)
        }
        out.line(orthographic ? "token projection = \"orthographic\"" : "token projection = \"perspective\"")
        if !transform.isEmpty {
            out.curve("matrix4d xformOp:transform", transform, format: USDFormat.matrix)
            out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        }
    }
}

/// Time-sampled UsdLux attributes of a point or spot light, as `USDLights.point` writes them.
struct USDLightCurves {
    var color, intensity, range, angle, softness, inner, transform: USDCurve
    let cone: Bool

    init(tolerance: Double?, cone: Bool) {
        color = USDCurve(tolerance: tolerance)
        intensity = color; range = color; angle = color; softness = color; inner = color; transform = color
        self.cone = cone
    }

    /// A missing light is written dark at its last placement.
    mutating func add(_ light: PointLight?, time: Int) {
        guard let light else {
            if !intensity.isEmpty { intensity.add(time, [0]) }
            return
        }
        let (c, i) = USDLights.split(light.color * light.intensity)
        color.add(time, [Double(c.x), Double(c.y), Double(c.z)])
        intensity.add(time, [Double(i)])
        range.add(time, [Double(light.radius)])
        if let shape = light.cone {
            angle.add(time, [Double(shape.outer * 180 / .pi)])
            softness.add(time, [Double((shape.outer - shape.inner) / max(shape.outer, 0.001))])
            inner.add(time, [Double(shape.inner)])
            transform.add(time, USDLights.aim(shape.direction, at: light.position).values)
        } else {
            if cone { angle.add(time, [90]); softness.add(time, [0]) }
            transform.add(time, USDAffine(x: D3(1, 0, 0), y: D3(0, 1, 0), z: D3(0, 0, 1), t: light.position).values)
        }
    }

    func write(name: String, out: inout USDText) {
        guard !color.isEmpty else { return }
        let schemas = cone ? " (\n    prepend apiSchemas = [\"ShapingAPI\"]\n)" : ""
        out.open("def SphereLight \(USDNumber.quoted(name))\(schemas)")
        out.curve("color3f inputs:color", color, format: USDFormat.float3)
        out.curve("float inputs:intensity", intensity, format: USDFormat.float)
        out.line("float inputs:radius = 0.05")
        out.line("bool treatAsPoint = 1")
        out.curve("custom float meridian:range", range, format: USDFormat.float)
        if cone {
            out.curve("float inputs:shaping:cone:angle", angle, format: USDFormat.float)
            out.curve("float inputs:shaping:cone:softness", softness, format: USDFormat.float)
            out.curve("custom float meridian:innerAngle", inner, format: USDFormat.float)
        }
        out.curve("matrix4d xformOp:transform", transform, format: USDFormat.matrix)
        out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        out.close()
    }
}

/// Sun and sky dome channels for exports that sample every channel.
struct USDSkyCurves {
    var sunColor, sunIntensity, sunTransform, domeColor, domeIntensity, domeTransform: USDCurve

    init(tolerance: Double?) {
        sunColor = USDCurve(tolerance: tolerance)
        sunIntensity = sunColor; sunTransform = sunColor; domeColor = sunColor; domeIntensity = sunColor; domeTransform = sunColor
    }

    mutating func add(_ environment: SceneEnvironment, time: Int) {
        let (c, i) = USDLights.split(environment.sunColor)
        sunColor.add(time, [Double(c.x), Double(c.y), Double(c.z)])
        sunIntensity.add(time, [Double(i)])
        sunTransform.add(time, USDLights.aim(-environment.sunDirection, at: .zero).values)
        guard let sky = environment.skyLight else { return }
        domeColor.add(time, [Double(sky.tint.x), Double(sky.tint.y), Double(sky.tint.z)])
        domeIntensity.add(time, [Double(sky.intensity)])
        let c2 = Double(cosf(sky.rotation)), s = Double(sinf(sky.rotation))
        domeTransform.add(time, USDAffine(x: D3(c2, 0, -s), y: D3(0, 1, 0), z: D3(s, 0, c2), t: .zero).values)
    }

    func writeSun(_ out: inout USDText) {
        guard !sunColor.isEmpty else { return }
        out.open("def DistantLight \"Sun\"")
        out.line("float inputs:angle = 0.53")
        out.curve("color3f inputs:color", sunColor, format: USDFormat.float3)
        out.curve("float inputs:intensity", sunIntensity, format: USDFormat.float)
        out.curve("matrix4d xformOp:transform", sunTransform, format: USDFormat.matrix)
        out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        out.close()
    }

    func writeDome(file: String, _ out: inout USDText) {
        out.open("def DomeLight \"Sky\"")
        out.curve("color3f inputs:color", domeColor, format: USDFormat.float3)
        out.curve("float inputs:intensity", domeIntensity, format: USDFormat.float)
        out.line("asset inputs:texture:file = @./\(file)@")
        out.line("token inputs:texture:format = \"latlong\"")
        out.curve("matrix4d xformOp:transform", domeTransform, format: USDFormat.matrix)
        out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        out.close()
    }
}
