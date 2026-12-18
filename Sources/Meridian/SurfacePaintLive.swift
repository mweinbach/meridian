import Foundation

/// One map of a paint document shown alone and flat, for checking a single channel.
public enum PaintShownMap: Hashable, Sendable {
    case color, roughness, metallic, occlusion, height, emission, normal
    /// The mask of the named layer, white where the layer shows.
    case mask(String)

    /// The names a view gives: color, roughness, metallic, occlusion,
    /// height, emission, normal, or "mask:<layer>".
    public init?(name: String) {
        switch name {
        case "color": self = .color
        case "roughness": self = .roughness
        case "metallic": self = .metallic
        case "occlusion": self = .occlusion
        case "height": self = .height
        case "emission": self = .emission
        case "normal": self = .normal
        default:
            guard name.hasPrefix("mask:"), name.count > 5 else { return nil }
            self = .mask(String(name.dropFirst(5)))
        }
    }

    public var name: String {
        switch self {
        case .color: "color"
        case .roughness: "roughness"
        case .metallic: "metallic"
        case .occlusion: "occlusion"
        case .height: "height"
        case .emission: "emission"
        case .normal: "normal"
        case .mask(let layer): "mask:" + layer
        }
    }
}

/// The maps of a paint canvas as live textures, for showing a document
/// while it is painted. `update` copies the tiles the canvas changed since
/// the last call and remakes the mip levels under them; a renderer then
/// uploads only those pages. Make one display per canvas: it takes the
/// canvas's changed tiles.
public final class SurfacePaintDisplay: @unchecked Sendable {
    public let canvas: SurfacePaintCanvas
    public let color, normal, orm, emission: LiveTexture
    /// The map shown alone, if one is.
    public private(set) var shown: PaintShownMap?
    private var flat: LiveTexture?
    /// Whether the emission map is black everywhere, as it stays while nothing emits.
    private var emissionBlank = false

    public init(canvas: SurfacePaintCanvas) throws {
        self.canvas = canvas
        let w = canvas.width, h = canvas.height
        color = try LiveTexture(width: w, height: h, sRGB: true)
        normal = try LiveTexture(width: w, height: h, sRGB: false)
        orm = try LiveTexture(width: w, height: h, sRGB: false)
        emission = try LiveTexture(width: w, height: h, sRGB: true)
        _ = canvas.takeChangedTiles()
        push(Array(0..<canvas.tileCount))
    }

    /// The maps as they are now, for `Game.present(_:for:part:)`.
    public var look: PaintedLook {
        PaintedLook(color: color.texture, normal: normal.texture, orm: orm.texture, emission: emission.texture,
                    flat: flat?.texture)
    }

    /// Copy the tiles the canvas changed since the last call. Returns them, ascending.
    @discardableResult
    public func update() -> [Int] {
        let tiles = canvas.takeChangedTiles()
        push(tiles)
        return tiles
    }

    /// Show one map alone, or the whole material again with nil. A mask of
    /// a layer that has none shows white.
    public func show(_ map: PaintShownMap?) {
        shown = map
        guard map != nil else {
            flat = nil
            return
        }
        flat = try? LiveTexture(width: canvas.width, height: canvas.height, sRGB: true)
        writeFlat(Array(0..<canvas.tileCount))
    }

    private func push(_ tiles: [Int]) {
        guard !tiles.isEmpty else { return }
        let composite = canvas.composite
        var maps = [(color, composite.color, tiles), (normal, composite.normal, tiles), (orm, composite.orm, tiles)]
        // While nothing emits, the emission map is left black. A change that stops
        // emission recomposites every covered tile, so one whole copy then clears it.
        if canvas.uses(.emission) {
            maps.append((emission, composite.emission, tiles))
            emissionBlank = false
        } else if !emissionBlank {
            maps.append((emission, composite.emission, Array(0..<canvas.tileCount)))
            emissionBlank = true
        }
        nonisolated(unsafe) let work = maps
        TextureWork.rows(work.count, threads: work.count) { k in
            let (texture, source, tiles) = work[k]
            nonisolated(unsafe) let from = source
            texture.update(tiles: tiles) { tile, texels in
                _ = texels.update(fromContentsOf: UnsafeMutableBufferPointer(rebasing: from[(tile << 12)..<((tile + 1) << 12)]))
            }
        }
        writeFlat(tiles)
    }

    /// Bytes shown for a linear value: stored as sRGB so the screen shows the value itself.
    private func writeFlat(_ tiles: [Int]) {
        guard let flat, let map = shown, !tiles.isEmpty else { return }
        nonisolated(unsafe) let c = canvas.composite, atlas = canvas.atlas
        let state = map.layerName.flatMap { canvas.states[$0] }
        nonisolated(unsafe) let layerState = state
        flat.update(tiles: tiles) { tile, texels in
            let base = tile << 12
            for local in 0..<PaintAtlas.tileTexels {
                let i = base + local
                let value: SIMD4<UInt8>
                switch map {
                case .color: value = c.color[i]
                case .emission: value = c.emission[i]
                case .normal: value = Self.linearShown(c.normal[i])
                case .roughness: value = Self.grey(c.orm[i].y)
                case .metallic: value = Self.grey(c.orm[i].z)
                case .occlusion: value = Self.grey(c.orm[i].x)
                case .height: value = Self.grey(UInt8(c.height[i] >> 8))
                case .mask:
                    guard let layerState else {
                        value = SIMD4(255, 255, 255, 255)
                        break
                    }
                    let k = atlas.triangle[i] >= 0 ? i : Int(atlas.source[i])
                    value = k >= 0 ? Self.grey(PaintComposite.byte(layerState.mask(k))) : SIMD4(0, 0, 0, 255)
                }
                texels[local] = value
            }
        }
    }

    @inline(__always) private static func grey(_ v: UInt8) -> SIMD4<UInt8> { SIMD4(v, v, v, 255) }

    /// Linear bytes as they look on screen, written into an sRGB texture.
    @inline(__always) private static func linearShown(_ v: SIMD4<UInt8>) -> SIMD4<UInt8> { SIMD4(v.x, v.y, v.z, 255) }
}

extension PaintShownMap {
    var layerName: String? {
        if case .mask(let name) = self { return name }
        return nil
    }
}

extension SurfacePaintCanvas {
    /// The values the finished maps show at a point on the surface, read
    /// from the texel under it: what an eyedropper picks. Nil off the surface.
    public func shownValues(at point: V3) -> PaintValues? {
        guard let hit = tree.closest(to: point) else { return nil }
        let surface = atlas.surface, c = surface.triangles[hit.triangle]
        let uv = surface.uvs[Int(c.x)] * hit.weights.x + surface.uvs[Int(c.y)] * hit.weights.y + surface.uvs[Int(c.z)] * hit.weights.z
        let v = shown(atlas.texelIndex(uv))
        return PaintValues(color: V3(v[0], v[1], v[2]), roughness: v[3], metallic: v[4], height: v[5],
                           emission: V3(v[6], v[7], v[8]), occlusion: v[9])
    }
}
