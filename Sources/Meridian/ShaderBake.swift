import Foundation

/// Immutable maps in the renderer's ordinary channels. The factors stay on
/// the draw, so an animated tint or emission strength never invalidates a map.
private struct ShaderMaps: Sendable {
    var albedo, orm, normal, emission, opacity, transmission: Texture2D?
    var relief: ShaderRelief?
    var rough = false, metal = false

    func apply(to m: inout Material, emissionStrength: Float) {
        if let albedo { m.albedo = albedo }
        if let orm { m.orm = orm }
        if rough { m.roughness = 1 }
        if metal { m.metallic = 1 }
        if let normal { m.normalMap = normal }
        if let emission {
            if m.emission == .zero { m.emission = V3(repeating: emissionStrength) }
            m.emissionMap = emission
        }
        if let opacity { m.opacityMap = opacity }
        if let transmission { m.transmissionMap = transmission }
        if let relief { m.shaderRelief = relief }
    }
}

/// One runtime and one export entry per graph. Retain the inputs so replacing a
/// linked texture, even at a reused address, cannot return stale texels.
final class ShaderBakeCache: @unchecked Sendable {
    private let lock = NSLock()
    private var inputs = [Texture2D?]()
    private var header = V4.zero
    private var cutoff: Float = 0
    private var value: ShaderMaps?
    private var frozen: ShaderMaps?
    private var frozenInputs = [Texture2D?]()
    private var frozenHeader = V4.zero

    fileprivate func maps(_ program: ShaderProgram, base: Material) -> ShaderMaps {
        let keys = program.sources.map { Optional($0) } + [base.albedo, base.orm, base.normalMap,
            base.emissionMap, base.opacityMap, base.transmissionMap]
        lock.lock()
        defer { lock.unlock() }
        if let value, header == program.code[0], cutoff == base.alphaCutoff,
           inputs.elementsEqual(keys, by: { $0 === $1 }) { return value }
        let maps = program.maps(base, size: program.graph.bakeSize, facing: 1, live: program.hasLiveSurface)
        inputs = keys
        header = program.code[0]
        cutoff = base.alphaCutoff
        value = maps
        return maps
    }

    // An export may contain hundreds of instances of the same surface.
    // Reuse map identity so both interchange writers also deduplicate images.
    fileprivate func surface(_ program: ShaderProgram, base: Material) -> ShaderMaps {
        let keys: [Texture2D?] = program.images.map { Optional($0) } + [base.albedo, base.orm]
        lock.lock()
        defer { lock.unlock() }
        if let frozen, frozenHeader == program.words[0],
           frozenInputs.elementsEqual(keys, by: { $0 === $1 }) { return frozen }
        let maps = program.maps(base, size: program.graph.bakeSize, facing: 1, live: false, surfaceOnly: true)
        frozenInputs = keys
        frozenHeader = program.words[0]
        frozen = maps
        return maps
    }
}

extension ShaderProgram {
    /// Automatic binding for CPU, Metal (including direct and rays), GL and
    /// GLES. Only the checked per-hit prefix survives as executable words.
    public func resolve(into m: inout Material, emissionStrength: Float = 1) {
        if !hasLiveSurface || graph.layers != .init() {
            let maps = graph.cache.maps(self, base: m)
            maps.apply(to: &m, emissionStrength: emissionStrength)
        }
        m.shader = hasLiveSurface ? self : nil
    }

    /// Bake the complete bound program over one repeating UV square. Supplying
    /// a cosine is an explicit approximation for a view-dependent material.
    public func bake(over base: Material, size: Int? = nil, facing: Float? = nil,
                     emissionStrength: Float = 1) throws -> Material {
        let size = size ?? graph.bakeSize
        guard (1...1024).contains(size) else { throw TextureGraphError("Bake size must be 1...1024") }
        guard !graph.usesFacing || facing != nil else {
            throw TextureGraphError("A view-dependent graph needs an explicit facing cosine for UV baking")
        }
        guard (-1...1).contains(facing ?? 1), (0...65504).contains(emissionStrength) else {
            throw TextureGraphError("Bake facing must be -1...1 and emission strength 0...65504")
        }
        var m = base
        maps(base, size: size, facing: facing ?? 1, live: false).apply(to: &m, emissionStrength: emissionStrength)
        m.shader = nil
        return m
    }

    // A hybrid draw already has its six UV layers, including any composed
    // material maps. Only freeze the remaining per-hit channels for export.
    func exportSurface(_ base: Material) -> Material {
        var m = base
        graph.cache.surface(self, base: base).apply(to: &m, emissionStrength: 1)
        m.shader = nil
        return m
    }

    fileprivate func maps(_ m: Material, size: Int, facing: Float, live: Bool, surfaceOnly: Bool = false) -> ShaderMaps {
        let layer = surfaceOnly ? ShaderGraph.Layers() : graph.layers
        let header = live ? V4.zero : code[0]
        let cutout = layer.opacity > 0 && m.alphaCutoff > 0
        let step = 1 / Float(size)
        var samples = [Sample]()
        samples.reserveCapacity(size * size)
        func coord(_ i: Int) -> V2 { (V2(Float(i % size), Float(i / size)) + V2(repeating: 0.5)) * step }
        for i in 0..<(size * size) {
            let uv = coord(i)
            let s = surfaceOnly
                ? liveSample(uv: uv, facing: facing, roughness: 1, metallic: 1)
                : sample(uv: uv, facing: facing, roughness: 1, metallic: 1)
            samples.append(s)
        }
        func map(_ pixel: (Int, V2, Sample) -> V4) -> Texture2D {
            let pixels = samples.indices.map { pixel($0, coord($0), samples[$0]) }
            return Texture2D(base: .init(validatedWidth: size, height: size, pixels: pixels))
        }
        func mask(_ x: Float, _ map: Texture2D?, _ uv: V2) -> V4 {
            V4(repeating: x * saturate(map?.sample(uv, lod: 0).x ?? 1))
        }
        var maps = ShaderMaps()
        if header.y != 0 || cutout {
            let composite = map { _, uv, s in
                let base = m.albedo?.sample(uv, lod: 0) ?? V4(repeating: 1)
                return base * V4(header.y == 0 ? V3(repeating: 1) : s.tint, cutout ? s.opacity : 1)
            }
            maps.albedo = cutout ? composite.preservingCoverage(at: m.alphaCutoff) : composite
        }
        if header.z != 0 || header.w != 0 {
            maps.rough = header.z != 0
            maps.metal = header.w != 0
            maps.orm = map { _, uv, s in
                let base = m.orm?.sample(uv, lod: 0) ?? V4(repeating: 1)
                return base * V4(1, s.roughness, s.metallic, 1)
            }
        }
        if layer.emission != 0 {
            maps.emission = map { _, uv, s in
                let base = m.emissionMap?.sample(uv, lod: 0) ?? V4(repeating: 1)
                return base * V4(s.emission, 1)
            }
        }
        if layer.opacity != 0 && !cutout {
            maps.opacity = map { _, uv, s in mask(s.opacity, m.opacityMap, uv) }
        }
        if layer.transmission != 0 {
            maps.transmission = map { _, uv, s in mask(s.transmission, m.transmissionMap, uv) }
        }
        if layer.normal != 0 || layer.bump != 0 {
            // Add slopes in the tangent frame. Wrapped central differences
            // use UV units, so the authored bump amplitude is size independent.
            maps.normal = map { i, uv, s in
                var slope = V2(s.normal.x, s.normal.y) / max(0.001, s.normal.z)
                if let p = m.normalMap?.sample(uv, lod: 0) {
                    slope += (V2(p.x, p.y) * 2 - V2(repeating: 1)) / max(0.001, p.z * 2 - 1)
                }
                if layer.bump != 0 {
                    let x = i % size, y = i / size
                    let left = y * size + (x + size - 1) % size, right = y * size + (x + 1) % size
                    let up = ((y + size - 1) % size) * size + x, down = ((y + 1) % size) * size + x
                    let dx = samples[right].bump - samples[left].bump
                    let dy = samples[down].bump - samples[up].bump
                    slope -= V2(dx, dy) / (2 * step)
                }
                let normal = normalized(V3(slope, 1))
                return V4(normal * 0.5 + V3(repeating: 0.5), 1)
            }
        }
        if layer.displacement != 0 {
            maps.relief = ShaderRelief(map { _, _, s in V4(repeating: s.displacement) })
        }
        return maps
    }
}

extension Material {
    /// Resolved UV maps ready for interchange. A facing lobe is captured
    /// head-on. The draw already carries displaced positions and normals.
    public var portableSurface: Material { shader?.exportSurface(self) ?? self }
}

extension Draw {
    func portableDraw() -> Draw {
        guard material.shader != nil else { return self }
        return Draw(mesh: mesh, material: material.portableSurface, offset: offset,
                    scale: scale, yaw: yaw, lightMask: lightMask)
    }
}

/// glTF carries smooth coverage in baseColor.a. Meridian keeps it separate
/// from albedo alpha, which belongs to the cutout test.
enum ShaderPacking {
    static func alpha(_ color: Texture2D?, _ mask: Texture2D) -> Texture2D {
        let w = min(2048, max(color?.levels[0].width ?? 1, mask.levels[0].width))
        let h = min(2048, max(color?.levels[0].height ?? 1, mask.levels[0].height))
        var pixels = [V4]()
        pixels.reserveCapacity(w * h)
        for y in 0..<h {
            for x in 0..<w {
                let uv = V2((Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h))
                var p = color?.sample(uv, lod: 0) ?? V4(repeating: 1)
                p.w = saturate(mask.sample(uv, lod: 0).x)
                pixels.append(p)
            }
        }
        return Texture2D(base: .init(validatedWidth: w, height: h, pixels: pixels))
    }
}
