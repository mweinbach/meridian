import Foundation

/// Deduplicated `UsdPreviewSurface` networks. Constant factors become each
/// texture's `inputs:scale`, so a map times a factor survives the round trip:
/// ORM channels drive occlusion (R), roughness (G) and metallic (B). An
/// emission map is written in zero to one with its range in the scale.
struct USDMaterialTable {
    struct Key: Hashable {
        let color, emission: V3
        let metallic, roughness, cutoff: Float
        let albedo, normal, orm, height, glow: ObjectIdentifier?
        let kind: Int
        let physical: String?
        let specular, ior, clearcoat, clearcoatRoughness: Float?
        let specularTint, sheenTint, attenuationColor, subsurfaceRadius: V3?
        let sheen, sheenRoughness, transmission, attenuationDistance, subsurface, subsurfaceScale, opacity: Float?
        let anisotropy, anisotropyRotation: Float?
        let thinWalled, energyCompensation: Bool?
        let clearcoatMap, sheenMap, transmissionMap, opacityMap: ObjectIdentifier?
    }
    struct Entry {
        let name: String
        let material: Material
        let height: Texture2D?
        let physical: String?
        let library: String?
        /// Sampled constant factors: color, emission, metallic, roughness, cutoff.
        var curve: USDCurve? = nil
    }
    private var index: [Key: Int] = [:]
    private(set) var entries: [Entry] = []
    private var names = USDNames()
    private var textures: [ObjectIdentifier: String] = [:]
    private var textureNames = USDNames()
    private var images: [(path: String, data: Data)] = []
    private var ranges: [ObjectIdentifier: Float] = [:]

    mutating func name(for m: Material, height: Texture2D?, physical: String?, library: String?, fallback: String) -> String {
        let key = Key(color: m.color, emission: m.emission, metallic: m.metallic, roughness: m.roughness, cutoff: m.alphaCutoff,
                      albedo: m.albedo.map(ObjectIdentifier.init), normal: m.normalMap.map(ObjectIdentifier.init),
                      orm: m.orm.map(ObjectIdentifier.init), height: height.map(ObjectIdentifier.init), glow: m.emissionMap.map(ObjectIdentifier.init),
                      kind: m.kind.rawValue, physical: physical,
                      specular: m.specular, ior: m.ior, clearcoat: m.clearcoat, clearcoatRoughness: m.clearcoatRoughness,
                      specularTint: m.specularTint, sheenTint: m.sheenTint, attenuationColor: m.attenuationColor,
                      subsurfaceRadius: m.subsurfaceRadius, sheen: m.sheen, sheenRoughness: m.sheenRoughness,
                      transmission: m.transmission, attenuationDistance: m.attenuationDistance,
                      subsurface: m.subsurface, subsurfaceScale: m.subsurfaceScale, opacity: m.opacity,
                      anisotropy: m.anisotropy, anisotropyRotation: m.anisotropyRotation,
                      thinWalled: m.thinWalled, energyCompensation: m.energyCompensation,
                      clearcoatMap: m.clearcoatMap.map(ObjectIdentifier.init),
                      sheenMap: m.sheenMap.map(ObjectIdentifier.init),
                      transmissionMap: m.transmissionMap.map(ObjectIdentifier.init),
                      opacityMap: m.opacityMap.map(ObjectIdentifier.init))
        if let i = index[key] { return entries[i].name }
        let name = names.unique(library ?? fallback)
        index[key] = entries.count
        entries.append(Entry(name: name, material: m, height: height, physical: physical, library: library))
        return name
    }

    /// A material of its own for a part whose constant factors animate.
    mutating func animated(_ m: Material, height: Texture2D?, physical: String?, fallback: String, tolerance: Double?) -> Int {
        entries.append(Entry(name: names.unique(fallback), material: m, height: height, physical: physical, library: nil,
                             curve: USDCurve(tolerance: tolerance)))
        return entries.count - 1
    }

    mutating func sample(_ entry: Int, time: Int, _ m: Material) {
        entries[entry].curve?.add(time, Self.factors(m))
    }

    func name(of entry: Int) -> String { entries[entry].name }

    static func factors(_ m: Material) -> [Double] {
        [m.color.x, m.color.y, m.color.z, m.emission.x, m.emission.y, m.emission.z, m.metallic, m.roughness, m.alphaCutoff].map(Double.init)
    }

    private mutating func file(_ map: Texture2D, sRGB: Bool, folder: String, keys: [ObjectIdentifier: String]) -> String {
        let id = ObjectIdentifier(map)
        if let path = textures[id] { return path }
        let path = "\(folder)/\(textureNames.unique(keys[id] ?? "map")).png"
        textures[id] = path
        let stored = map.unitRange()
        ranges[id] = stored.peak
        images.append((path, stored.map.png(sRGB: sRGB)))
        return path
    }

    mutating func write(_ out: inout USDText, folder: String, keys: [ObjectIdentifier: String] = [:]) throws -> [(path: String, data: Data)] {
        guard !entries.isEmpty else { return [] }
        out.open("def Scope \"Materials\"")
        for entry in entries { writeMaterial(entry, folder: folder, keys: keys, out: &out) }
        out.close()
        return images
    }

    private mutating func writeMaterial(_ e: Entry, folder: String, keys: [ObjectIdentifier: String], out: inout USDText) {
        let m = e.material, base = "/World/Materials/\(e.name)"
        out.open("def Material \(USDNumber.quoted(e.name))")
        out.line("token outputs:surface.connect = <\(base)/Surface.outputs:surface>")
        if e.height != nil { out.line("token outputs:displacement.connect = <\(base)/Surface.outputs:displacement>") }
        if let profile = ShadingModel.allCases.first(where: { $0.kind == m.kind }), profile != .standard {
            out.line("custom token meridian:shading = \(USDNumber.quoted(profile.rawValue))")
        }
        if let physical = e.physical { out.line("custom string meridian:physicalMaterial = \(USDNumber.quoted(physical))") }
        if let library = e.library { out.line("custom string meridian:visualMaterial = \(USDNumber.quoted(library))") }
        if m.hasPrincipledLayers {
            if let v = m.specular { out.line("custom float meridian:specular = \(USDNumber.text(v))") }
            if let v = m.specularTint { out.line("custom color3f meridian:specularTint = \(USDNumber.tuple(v))") }
            if let v = m.transmission { out.line("custom float meridian:transmission = \(USDNumber.text(v))") }
            if let v = m.sheen { out.line("custom float meridian:sheen = \(USDNumber.text(v))") }
            if let v = m.sheenRoughness { out.line("custom float meridian:sheenRoughness = \(USDNumber.text(v))") }
            if let v = m.sheenTint { out.line("custom color3f meridian:sheenTint = \(USDNumber.tuple(v))") }
            if let v = m.subsurface { out.line("custom float meridian:subsurface = \(USDNumber.text(v))") }
            if let v = m.subsurfaceRadius { out.line("custom float3 meridian:subsurfaceRadius = \(USDNumber.tuple(v))") }
            if let v = m.subsurfaceScale { out.line("custom float meridian:subsurfaceScale = \(USDNumber.text(v))") }
            if let v = m.attenuationColor { out.line("custom color3f meridian:attenuationColor = \(USDNumber.tuple(v))") }
            if let v = m.attenuationDistance { out.line("custom float meridian:attenuationDistance = \(USDNumber.text(v))") }
            if let v = m.thinWalled { out.line("custom bool meridian:thinWalled = \(v ? 1 : 0)") }
            if let v = m.anisotropy { out.line("custom float meridian:anisotropy = \(USDNumber.text(v))") }
            if let v = m.anisotropyRotation { out.line("custom float meridian:anisotropyRotation = \(USDNumber.text(v))") }
            if let v = m.energyCompensation { out.line("custom bool meridian:energyCompensation = \(v ? 1 : 0)") }
            if let map = m.sheenMap {
                out.line("custom asset meridian:sheenMap = @./\(file(map, sRGB: true, folder: folder, keys: keys))@")
            }
            if let map = m.transmissionMap {
                out.line("custom asset meridian:transmissionMap = @./\(file(map, sRGB: true, folder: folder, keys: keys))@")
            }
            if m.alphaCutoff > 0, let map = m.opacityMap {
                out.line("custom asset meridian:opacityMap = @./\(file(map, sRGB: true, folder: folder, keys: keys))@")
            }
        }
        out.open("def Shader \"Surface\"")
        out.line("uniform token info:id = \"UsdPreviewSurface\"")
        out.line("int inputs:useSpecularWorkflow = 0")
        // Animated factors are written as samples where a constant would be.
        func put(_ declaration: String, _ text: String, _ pick: @escaping ([Double]) -> String) {
            if let curve = e.curve { out.curve(declaration, curve, format: pick) } else { out.line("\(declaration) = \(text)") }
        }
        func pick(_ range: Range<Int>) -> ([Double]) -> String {
            { v in range.count == 1 ? USDFormat.float([v[range.lowerBound]]) : USDFormat.float3(Array(v[range])) }
        }
        if m.albedo != nil { out.line("color3f inputs:diffuseColor.connect = <\(base)/BaseColor.outputs:rgb>") }
        else { put("color3f inputs:diffuseColor", USDNumber.tuple(m.color), pick(0..<3)) }
        if m.emissionMap != nil { out.line("color3f inputs:emissiveColor.connect = <\(base)/Emissive.outputs:rgb>") }
        else { put("color3f inputs:emissiveColor", USDNumber.tuple(m.emission), pick(3..<6)) }
        if m.orm != nil {
            out.line("float inputs:metallic.connect = <\(base)/ORM.outputs:b>")
            out.line("float inputs:roughness.connect = <\(base)/ORM.outputs:g>")
            out.line("float inputs:occlusion.connect = <\(base)/ORM.outputs:r>")
        } else {
            put("float inputs:metallic", USDNumber.text(m.metallic), pick(6..<7))
            put("float inputs:roughness", USDNumber.text(m.roughness), pick(7..<8))
        }
        if m.normalMap != nil { out.line("normal3f inputs:normal.connect = <\(base)/Normal.outputs:rgb>") }
        if m.alphaCutoff > 0 {
            if m.albedo != nil { out.line("float inputs:opacity.connect = <\(base)/BaseColor.outputs:a>") }
            put("float inputs:opacityThreshold", USDNumber.text(m.alphaCutoff), pick(8..<9))
        } else if m.opacityMap != nil {
            out.line("float inputs:opacity.connect = <\(base)/OpacityMap.outputs:r>")
        } else if let opacity = m.opacity {
            out.line("float inputs:opacity = \(USDNumber.text(opacity))")
        }
        if let ior = m.ior { out.line("float inputs:ior = \(USDNumber.text(ior))") }
        if m.clearcoatMap != nil {
            out.line("float inputs:clearcoat.connect = <\(base)/ClearcoatMap.outputs:r>")
        } else if let clearcoat = m.clearcoat {
            out.line("float inputs:clearcoat = \(USDNumber.text(clearcoat))")
        }
        if let clearcoatRoughness = m.clearcoatRoughness {
            out.line("float inputs:clearcoatRoughness = \(USDNumber.text(clearcoatRoughness))")
        }
        if e.height != nil { out.line("float inputs:displacement.connect = <\(base)/Height.outputs:r>") }
        out.line("token outputs:surface")
        if e.height != nil { out.line("token outputs:displacement") }
        out.close()
        let any = m.albedo != nil || m.orm != nil || m.normalMap != nil || e.height != nil || m.emissionMap != nil
            || m.clearcoatMap != nil || (m.alphaCutoff == 0 && m.opacityMap != nil)
        if any {
            out.open("def Shader \"PrimvarST\"")
            out.line("uniform token info:id = \"UsdPrimvarReader_float2\"")
            out.line("string inputs:varname = \"st\"")
            out.line("float2 outputs:result")
            out.close()
        }
        func texture(_ name: String, _ map: Texture2D, sRGB: Bool, scale: V4, bias: V4? = nil, outputs: [String],
                     animated: (([Double]) -> String)? = nil) {
            let path = file(map, sRGB: sRGB, folder: folder, keys: keys)
            // A map brighter than one was stored in unit range; its colour scale carries the rest.
            let peak = ranges[ObjectIdentifier(map)] ?? 1
            let scale = V4(scale.x * peak, scale.y * peak, scale.z * peak, scale.w)
            out.open("def Shader \(USDNumber.quoted(name))")
            out.line("uniform token info:id = \"UsdUVTexture\"")
            out.line("asset inputs:file = @./\(path)@")
            out.line("token inputs:sourceColorSpace = \(sRGB ? "\"sRGB\"" : "\"raw\"")")
            out.line("float2 inputs:st.connect = <\(base)/PrimvarST.outputs:result>")
            out.line("token inputs:wrapS = \"repeat\"")
            out.line("token inputs:wrapT = \"repeat\"")
            func v4(_ v: V4) -> String { "(\(USDNumber.text(v.x)), \(USDNumber.text(v.y)), \(USDNumber.text(v.z)), \(USDNumber.text(v.w)))" }
            if let animated, let curve = e.curve { out.curve("float4 inputs:scale", curve) { animated($0.map { $0 * Double(peak) }) } }
            else if scale != V4(repeating: 1) { out.line("float4 inputs:scale = \(v4(scale))") }
            if let bias { out.line("float4 inputs:bias = \(v4(bias))") }
            for output in outputs { out.line(output) }
            out.close()
        }
        if let map = m.albedo {
            texture("BaseColor", map, sRGB: true, scale: V4(m.color, 1), outputs: ["float3 outputs:rgb", "float outputs:a"],
                    animated: { v in "(\(USDNumber.text(Float(v[0]))), \(USDNumber.text(Float(v[1]))), \(USDNumber.text(Float(v[2]))), 1)" })
        }
        if let map = m.orm {
            texture("ORM", map, sRGB: false, scale: V4(1, m.roughness, m.metallic, 1),
                    outputs: ["float outputs:r", "float outputs:g", "float outputs:b"],
                    animated: { v in "(1, \(USDNumber.text(Float(v[7]))), \(USDNumber.text(Float(v[6]))), 1)" })
        }
        if let map = m.emissionMap {
            texture("Emissive", map, sRGB: true, scale: V4(m.emission, 1), outputs: ["float3 outputs:rgb"],
                    animated: { v in "(\(USDNumber.text(Float(v[3]))), \(USDNumber.text(Float(v[4]))), \(USDNumber.text(Float(v[5]))), 1)" })
        }
        if let map = m.normalMap {
            texture("Normal", map, sRGB: false, scale: V4(2, 2, 2, 1), bias: V4(-1, -1, -1, 0), outputs: ["float3 outputs:rgb"])
        }
        if let map = e.height { texture("Height", map, sRGB: false, scale: V4(repeating: 1), outputs: ["float outputs:r"]) }
        if let map = m.clearcoatMap {
            texture("ClearcoatMap", map, sRGB: true, scale: V4(m.clearcoat ?? 1, 1, 1, 1), outputs: ["float outputs:r"])
        }
        if m.alphaCutoff == 0, let map = m.opacityMap {
            texture("OpacityMap", map, sRGB: true, scale: V4(m.opacity ?? 1, 1, 1, 1), outputs: ["float outputs:r"])
        }
        out.close()
    }
}

enum USDMeshText {
    static func write(_ samples: [(Int, USDMeshSample)], name: String, out: inout USDText) {
        guard let first = samples.first?.1 else { return }
        out.open("def Mesh \(USDNumber.quoted(name)) (\n    prepend apiSchemas = [\"MaterialBindingAPI\"]\n)")
        out.line("uniform bool doubleSided = 1")
        out.samples("float3[] extent", samples.map { ($0.0, extent($0.1.points)) })
        let topology = samples.map { ($0.0, $0.1.indices) }
        var changes: [(Int, [UInt32])] = []
        for (time, indices) in topology where changes.last?.1 != indices { changes.append((time, indices)) }
        out.samples("int[] faceVertexCounts", changes.map { ($0.0, "[" + repeatElement("3", count: $0.1.count / 3).joined(separator: ", ") + "]") })
        out.samples("int[] faceVertexIndices", changes.map { ($0.0, "[" + $0.1.map(String.init).joined(separator: ", ") + "]") })
        if !first.material.isEmpty { out.line("rel material:binding = </World/Materials/\(first.material)>") }
        out.samples("normal3f[] normals", samples.map { ($0.0, list($0.1.normals.map(USDNumber.tuple))) }, metadata: "interpolation = \"vertex\"")
        out.samples("point3f[] points", samples.map { ($0.0, list($0.1.points.map(USDNumber.tuple))) })
        out.samples("texCoord2f[] primvars:st", samples.map { ($0.0, list($0.1.uvs.map(USDNumber.tuple))) }, metadata: "interpolation = \"vertex\"")
        out.line("uniform token subdivisionScheme = \"none\"")
        out.close()
    }

    static func list(_ items: [String]) -> String { "[" + items.joined(separator: ", ") + "]" }

    static func extent(_ points: [V3]) -> String {
        guard var low = points.first else { return "[(0, 0, 0), (0, 0, 0)]" }
        var high = low
        for p in points {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        return "[\(USDNumber.tuple(low)), \(USDNumber.tuple(high))]"
    }
}
