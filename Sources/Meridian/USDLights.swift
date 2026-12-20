import Foundation

/// UsdLux prims. Meridian colors carry radiance, so the brightest channel
/// becomes `inputs:intensity` and the normalized color stays in 0...1.
enum USDLights {
    static func split(_ c: V3) -> (color: V3, intensity: Float) {
        let peak = c.max()
        return peak > 0 ? (c / peak, peak) : (V3(repeating: 1), 0)
    }

    /// An orthonormal frame whose -Z axis points along `direction`.
    static func aim(_ direction: V3, at position: D3) -> USDAffine {
        let z = -D3(normalized(direction))
        let helper = abs(z.y) < 0.99 ? D3(0, 1, 0) : D3(1, 0, 0)
        var x = D3(helper.y * z.z - helper.z * z.y, helper.z * z.x - helper.x * z.z, helper.x * z.y - helper.y * z.x)
        x /= (x * x).sum().squareRoot()
        let y = D3(z.y * x.z - z.z * x.y, z.z * x.x - z.x * x.z, z.x * x.y - z.y * x.x)
        return USDAffine(x: x, y: y, z: z, t: position)
    }

    static func sun(_ samples: [(Int, V3, V3)], out: inout USDText) {
        guard !samples.isEmpty else { return }
        out.open("def DistantLight \"Sun\"")
        out.line("float inputs:angle = 0.53")
        out.samples("color3f inputs:color", samples.map { ($0.0, USDNumber.tuple(split($0.2).color)) })
        out.samples("float inputs:intensity", samples.map { ($0.0, USDNumber.text(split($0.2).intensity)) })
        // The sun direction points toward the sun; the light travels the other way.
        out.samples("matrix4d xformOp:transform", samples.map { ($0.0, aim(-$0.1, at: .zero).text) })
        out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        out.close()
    }

    static func point(_ light: PointLight, name: String, out: inout USDText) {
        let schemas = light.cone == nil ? "" : " (\n    prepend apiSchemas = [\"ShapingAPI\"]\n)"
        out.open("def SphereLight \(USDNumber.quoted(name))\(schemas)")
        let (color, intensity) = split(light.color * light.intensity)
        out.line("color3f inputs:color = \(USDNumber.tuple(color))")
        out.line("float inputs:intensity = \(USDNumber.text(intensity))")
        out.line("float inputs:radius = 0.05")
        out.line("bool treatAsPoint = 1")
        out.line("custom float meridian:range = \(USDNumber.text(light.radius))")
        if let casts = light.castsShadow {
            out.line("custom bool meridian:castsShadow = \(casts ? 1 : 0)")
        }
        if let cone = light.cone {
            out.line("float inputs:shaping:cone:angle = \(USDNumber.text(cone.outer * 180 / .pi))")
            out.line("float inputs:shaping:cone:softness = \(USDNumber.text((cone.outer - cone.inner) / max(cone.outer, 0.001)))")
            out.line("custom float meridian:innerAngle = \(USDNumber.text(cone.inner))")
            out.line("matrix4d xformOp:transform = \(aim(cone.direction, at: light.position).text)")
        } else {
            out.line("matrix4d xformOp:transform = \(USDAffine(x: D3(1, 0, 0), y: D3(0, 1, 0), z: D3(0, 0, 1), t: light.position).text)")
        }
        out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        out.close()
    }

    static func areaPrimType(_ shape: AreaLightShape) -> String {
        switch shape {
        case .rectangle: return "RectLight"
        case .disk: return "DiskLight"
        case .sphere: return "SphereLight"
        case .tube: return "CylinderLight"
        }
    }

    static func area(_ light: AreaLight, name: String, meridianId: String? = nil,
                     transform: USDAffine? = nil, out: inout USDText) {
        let primType = areaPrimType(light.shape)
        let hasSpread = (light.shape == .rectangle || light.shape == .disk)
            && light.spread != nil && (light.spread ?? Float.pi) < Float.pi - 1e-4
        var meta: [String] = []
        if let meridianId {
            meta.append("    customData = {\n        string meridianId = \(USDNumber.quoted(meridianId))\n    }")
        }
        if hasSpread {
            meta.append("    prepend apiSchemas = [\"ShapingAPI\"]")
        }
        let header = meta.isEmpty ? "" : " (\n" + meta.joined(separator: "\n") + "\n)"
        out.open("def \(primType) \(USDNumber.quoted(name))\(header)")
        let (color, intensity) = split(light.color * light.intensity)
        out.line("color3f inputs:color = \(USDNumber.tuple(color))")
        out.line("float inputs:intensity = \(USDNumber.text(intensity))")
        if light.isNormalized {
            out.line("bool inputs:normalize = 1")
        }
        switch light.shape {
        case .rectangle:
            out.line("float inputs:width = \(USDNumber.text(light.width))")
            out.line("float inputs:height = \(USDNumber.text(light.height))")
        case .disk:
            out.line("float inputs:radius = \(USDNumber.text(light.radius))")
        case .sphere:
            out.line("float inputs:radius = \(USDNumber.text(light.radius))")
            out.line("bool treatAsPoint = 0")
        case .tube:
            out.line("float inputs:length = \(USDNumber.text(light.width))")
            out.line("float inputs:radius = \(USDNumber.text(light.radius))")
        }
        if hasSpread, let spread = light.spread {
            let halfDeg = min(90, max(0.01, spread * 0.5 * 180 / .pi))
            out.line("float inputs:shaping:cone:angle = \(USDNumber.text(halfDeg))")
            out.line("float inputs:shaping:cone:softness = 1")
        }
        if light.isTwoSided {
            out.line("custom bool meridian:twoSided = 1")
        }
        if light.isVisibleInCamera {
            out.line("custom bool meridian:visibleInCamera = 1")
        }
        if let range = light.range {
            out.line("custom float meridian:range = \(USDNumber.text(range))")
        }
        if let casts = light.castsShadow {
            out.line("custom bool meridian:castsShadow = \(casts ? 1 : 0)")
        }
        if let bias = light.shadowBias {
            out.line("custom float meridian:shadowBias = \(USDNumber.text(bias))")
        }
        if light.enabled == false {
            out.line("custom bool meridian:enabled = 0")
        }
        if let transform {
            out.line("matrix4d xformOp:transform = \(transform.text)")
            out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        }
        out.close()
    }

    static func dome(_ sky: SkyLight, file: String, out: inout USDText) {
        out.open("def DomeLight \"Sky\"")
        out.line("color3f inputs:color = \(USDNumber.tuple(sky.tint))")
        out.line("float inputs:intensity = \(USDNumber.text(sky.intensity))")
        out.line("asset inputs:texture:file = @./\(file)@")
        out.line("token inputs:texture:format = \"latlong\"")
        let c = Double(cosf(sky.rotation)), s = Double(sinf(sky.rotation))
        out.line("matrix4d xformOp:transform = \(USDAffine(x: D3(c, 0, -s), y: D3(0, 1, 0), z: D3(s, 0, c), t: .zero).text)")
        out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        out.close()
    }

    /// Uncompressed scanline OpenEXR, 32-bit linear RGB, from the finest level.
    static func exr(_ map: Texture2D) -> Data {
        let level = map.levels[0], pixels = level.pixels
        let width = level.width, height = level.height
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func string(_ s: String) { d.append(contentsOf: s.utf8); d.append(0) }
        func attribute(_ name: String, _ type: String, _ size: UInt32) { string(name); string(type); u32(size) }
        u32(20_000_630); u32(2)
        attribute("channels", "chlist", 55)
        for channel in ["B", "G", "R"] { string(channel); u32(2); u32(0); u32(1); u32(1) }
        d.append(0)
        attribute("compression", "compression", 1); d.append(0)
        for window in ["dataWindow", "displayWindow"] {
            attribute(window, "box2i", 16); u32(0); u32(0); u32(UInt32(width - 1)); u32(UInt32(height - 1))
        }
        attribute("lineOrder", "lineOrder", 1); d.append(0)
        attribute("pixelAspectRatio", "float", 4); u32(Float(1).bitPattern)
        attribute("screenWindowCenter", "v2f", 8); u32(0); u32(0)
        attribute("screenWindowWidth", "float", 4); u32(Float(1).bitPattern)
        d.append(0)
        let bytes = width * 12, first = d.count + height * 8
        for y in 0..<height { withUnsafeBytes(of: UInt64(first + y * (bytes + 8)).littleEndian) { d.append(contentsOf: $0) } }
        for y in 0..<height {
            u32(UInt32(y)); u32(UInt32(bytes))
            for channel in [2, 1, 0] {
                for x in 0..<width { u32(pixels[y * width + x][channel].bitPattern) }
            }
        }
        return d
    }
}

/// Time-sampled UsdLux attributes for an animated `AreaLight` (`RectLight`,
/// `DiskLight`, `SphereLight`, or `CylinderLight`), mirroring `USDLights.area`.
struct USDAreaLightCurves {
    let base: AreaLight
    var color, intensity, width, height, radius, spread, enabled: USDCurve
    private var lastColor = [Double]()
    private var hasSpread = false
    private var hasDisabled = false

    init(base: AreaLight, tolerance: Double?) {
        self.base = base
        color = USDCurve(tolerance: tolerance)
        intensity = color; width = color; height = color; radius = color; spread = color; enabled = color
    }

    var isAnimated: Bool {
        func varies(_ c: USDCurve) -> Bool {
            let f = c.finished
            return f.count > 1 || (f.count == 1 && f[0].time != 0)
        }
        return varies(color) || varies(intensity) || varies(width) || varies(height)
            || varies(radius) || varies(spread) || varies(enabled)
    }

    mutating func add(_ light: AreaLight?, time: Int) {
        guard let light else {
            if !intensity.isEmpty { intensity.add(time, [0]) }
            return
        }
        let (c, i) = USDLights.split(light.color * light.intensity)
        if i > 0 || lastColor.isEmpty {
            let rgb = [Double(c.x), Double(c.y), Double(c.z)]
            lastColor = rgb
            color.add(time, rgb)
        } else {
            color.add(time, lastColor)
        }
        intensity.add(time, [Double(i)])
        switch base.shape {
        case .rectangle:
            width.add(time, [Double(light.width)])
            height.add(time, [Double(light.height)])
        case .disk, .sphere:
            radius.add(time, [Double(light.radius)])
        case .tube:
            width.add(time, [Double(light.width)])
            radius.add(time, [Double(light.radius)])
        }
        if base.shape == .rectangle || base.shape == .disk {
            let s = light.resolvedSpread
            if s < Float.pi - 1e-4 { hasSpread = true }
            let halfDeg = min(90.0, max(0.01, Double(s) * 0.5 * 180.0 / .pi))
            spread.add(time, [halfDeg])
        }
        if light.isEnabled == false { hasDisabled = true }
        enabled.add(time, [light.isEnabled ? 1 : 0])
    }

    func write(name: String, meridianId: String? = nil, matrices: USDCurve?, out: inout USDText) {
        let primType = USDLights.areaPrimType(base.shape)
        var meta: [String] = []
        if let meridianId {
            meta.append("    customData = {\n        string meridianId = \(USDNumber.quoted(meridianId))\n    }")
        }
        if hasSpread {
            meta.append("    prepend apiSchemas = [\"ShapingAPI\"]")
        }
        let header = meta.isEmpty ? "" : " (\n" + meta.joined(separator: "\n") + "\n)"
        out.open("def \(primType) \(USDNumber.quoted(name))\(header)")
        out.curve("color3f inputs:color", color, format: USDFormat.float3)
        out.curve("float inputs:intensity", intensity, format: USDFormat.float)
        if base.isNormalized { out.line("bool inputs:normalize = 1") }
        switch base.shape {
        case .rectangle:
            out.curve("float inputs:width", width, format: USDFormat.float)
            out.curve("float inputs:height", height, format: USDFormat.float)
        case .disk:
            out.curve("float inputs:radius", radius, format: USDFormat.float)
        case .sphere:
            out.curve("float inputs:radius", radius, format: USDFormat.float)
            out.line("bool treatAsPoint = 0")
        case .tube:
            out.curve("float inputs:length", width, format: USDFormat.float)
            out.curve("float inputs:radius", radius, format: USDFormat.float)
        }
        if hasSpread {
            out.curve("float inputs:shaping:cone:angle", spread, format: USDFormat.float)
            out.line("float inputs:shaping:cone:softness = 1")
        }
        if base.isTwoSided { out.line("custom bool meridian:twoSided = 1") }
        if base.isVisibleInCamera { out.line("custom bool meridian:visibleInCamera = 1") }
        if let range = base.range { out.line("custom float meridian:range = \(USDNumber.text(range))") }
        if let casts = base.castsShadow { out.line("custom bool meridian:castsShadow = \(casts ? 1 : 0)") }
        if let bias = base.shadowBias { out.line("custom float meridian:shadowBias = \(USDNumber.text(bias))") }
        if hasDisabled {
            out.curve("custom bool meridian:enabled", enabled) { $0[0] >= 0.5 ? "1" : "0" }
        }
        if let matrices, !matrices.isEmpty {
            out.curve("matrix4d xformOp:transform", matrices, format: USDFormat.matrix)
            out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        }
        out.close()
    }
}
