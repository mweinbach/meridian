#if canImport(MetalKit)
import Accelerate
import Metal

/// A view's emitter lights as the shaders read them: `Emitters` in `MetalEmitterShaders`.
struct EmitterUniforms: BitwiseCopyable {
    private typealias Bank = (SurfaceLight, SurfaceLight, SurfaceLight, SurfaceLight,
                              SurfaceLight, SurfaceLight, SurfaceLight, SurfaceLight)
    private typealias Row = SIMD16<UInt32>
    private let header: V4
    private let slots: (V4, V4, V4, V4)
    private let grid: (Row, Row, Row, Row, Row, Row, Row, Row, Row)
    private let lights: (Bank, Bank, Bank, Bank)

    /// `layer` is where this view's lights begin among the radiance tiles.
    init(_ set: EmitterLights, camera: Camera, aspect: Float, layer: Int = 0) {
        header = V4(Float(set.lights.count), Float(set.slots.count), Float(layer), 0)
        func slot(_ i: Int) -> V4 { i < set.slots.count ? V4(set.slots[i].origin, set.slots[i].reach) : .zero }
        slots = (slot(0), slot(1), slot(2), slot(3))
        let masks = set.isEmpty ? [UInt32](repeating: 0, count: LightGrid.columns * LightGrid.rows)
            : set.tiles(camera, aspect: aspect)
        func row(_ i: Int) -> Row { Row(masks[(i * 16)..<(i * 16 + 16)]) }
        grid = (row(0), row(1), row(2), row(3), row(4), row(5), row(6), row(7), row(8))
        let off = SurfaceLight(center: .zero, u: .zero, v: .zero, radiance: .zero, range: .zero)
        func item(_ i: Int) -> SurfaceLight { i < set.lights.count ? set.lights[i] : off }
        func bank(_ i: Int) -> Bank {
            (item(i), item(i + 1), item(i + 2), item(i + 3), item(i + 4), item(i + 5), item(i + 6), item(i + 7))
        }
        lights = (bank(0), bank(8), bank(16), bank(24))
    }
}

/// One side of the cube a shadowed emitter's light is occluded through.
struct EmitterFace: BitwiseCopyable {
    let origin, right, up, forward: V4
}

/// What a Metal frame needs of the scene's emitting surfaces: the lights,
/// packed for the shaders, and the depth views of the few that cast shadows.
///
/// Each shadowed draw has one row of six tiles in a depth atlas, a cube
/// about the centre of its light. A face is drawn a little wider than a
/// quarter turn so that the filter never reads across to its neighbour.
struct MetalEmitters {
    static let tile = 512
    static let tangent: Float = 1.25, near: Float = 0.02

    struct View {
        let face: EmitterFace
        let slot, side: Int
        let casters: [Draw]
    }

    let set: EmitterLights
    let uniforms: EmitterUniforms
    let views: [View]
    /// The first of this view's layers in `MetalEmitterTiles`.
    let layer: Int
    /// Whether the atlas is read this frame, and so must be cleared and drawn.
    var castsShadows: Bool { !set.slots.isEmpty }

    /// A mirrored view casts no emitter shadows and keeps its lights' tiles
    /// after the main view's.
    init(_ scene: RenderScene, aspect: Float, shadows: Bool) {
        set = EmitterLights(scene, shadows: shadows)
        layer = shadows ? 0 : EmitterLights.most
        uniforms = EmitterUniforms(set, camera: scene.camera, aspect: aspect, layer: layer)
        var views = [View]()
        for (index, slot) in set.slots.enumerated() {
            let step = 2 * Self.tangent / Float(Self.tile)
            let near: [Draw] = scene.allDraws.enumerated().compactMap { i, draw in
                guard i != slot.draw, draw.material.kind.castsShadow, draw.metalLayer != .strand,
                      !draw.mesh.indices.isEmpty else { return nil }
                let gap = length(draw.offset - slot.origin) - draw.radius
                guard gap < slot.reach else { return nil }
                return scene.shadowCaster(draw, texel: max(0.25, gap) * step)
            }
            for side in 0..<6 {
                let axis = side / 2
                var forward = V3.zero, right = V3.zero, up = V3.zero
                forward[axis] = side % 2 == 0 ? 1 : -1
                right[(axis + 1) % 3] = 1
                up[(axis + 2) % 3] = 1
                let slant = (1 + Self.tangent * Self.tangent).squareRoot()
                let seen = near.filter { draw in
                    let c = draw.offset - slot.origin, z = dot(c, forward), r = draw.radius
                    return z + r > Self.near && abs(dot(c, right)) - Self.tangent * z <= r * slant
                        && abs(dot(c, up)) - Self.tangent * z <= r * slant
                }
                guard !seen.isEmpty else { continue }
                let face = EmitterFace(origin: V4(slot.origin, Self.near), right: V4(right, Self.tangent),
                                       up: V4(up, 0), forward: V4(forward, 0))
                views.append(View(face: face, slot: index, side: side, casters: seen))
            }
        }
        self.views = views
    }

    static func atlas(device: any MTLDevice) throws -> any MTLTexture {
        try metalTarget(.depth32Float, width: 6 * tile, height: EmitterLights.shadowed * tile,
                        device: device, usage: .shaderRead)
    }

    static func viewport(_ view: View) -> MTLViewport {
        MTLViewport(originX: Double(view.side * tile), originY: Double(view.slot * tile),
                    width: Double(tile), height: Double(tile), znear: 0, zfar: 1)
    }

    static func scissor(_ view: View) -> MTLScissorRect {
        MTLScissorRect(x: view.side * tile, y: view.slot * tile, width: tile, height: tile)
    }
}

/// The radiance tiles of the lights in view, one layer a light: the main
/// view's first, a mirrored view's after them. A layer is written only when
/// its light's tile is another than the one it holds, so a still scene
/// uploads once and an animated colour or strength never does.
final class MetalEmitterTiles {
    let texture: any MTLTexture
    private var held = [EmitterTile?](repeating: nil, count: 2 * EmitterLights.most)

    init(device: any MTLDevice) throws {
        texture = try Self.layers(held.count, side: EmitterTile.side, levels: EmitterTile.levelCount, device: device)
    }

    /// What is bound where the tiles go in a frame that has none: no light reads it.
    static func none(device: any MTLDevice) throws -> any MTLTexture {
        try layers(1, side: 1, levels: 1, device: device)
    }

    private static func layers(_ count: Int, side: Int, levels: Int, device: any MTLDevice) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type2DArray
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = side
        descriptor.height = side
        descriptor.arrayLength = count
        descriptor.mipmapLevelCount = levels
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor)
        else { throw MetalFailure("Cannot allocate emitter radiance tiles") }
        return texture
    }

    func hold(_ emitters: MetalEmitters) throws {
        for (index, tile) in emitters.set.tiles.enumerated() {
            let layer = emitters.layer + index
            guard let tile, layer < held.count, held[layer] !== tile else { continue }
            held[layer] = tile
            var size = EmitterTile.side
            for (level, texels) in tile.levels.enumerated() {
                var halves = [UInt16](repeating: 0, count: texels.count * 4)
                // vImage also supports Intel Macs without Swift.Float16.
                let converted = texels.withUnsafeBytes { bytes in
                    halves.withUnsafeMutableBytes { out in
                        var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes.baseAddress!),
                                                height: 1, width: vImagePixelCount(texels.count * 4), rowBytes: bytes.count)
                        var dst = vImage_Buffer(data: out.baseAddress!, height: 1,
                                                width: vImagePixelCount(texels.count * 4), rowBytes: out.count)
                        return vImageConvert_PlanarFtoPlanar16F(&src, &dst, 0) == kvImageNoError
                    }
                }
                guard converted else { throw MetalFailure("Cannot encode emitter radiance tile") }
                halves.withUnsafeBytes { bytes in
                    texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: level, slice: layer,
                                    withBytes: bytes.baseAddress!, bytesPerRow: size * 8, bytesPerImage: size * size * 8)
                }
                size /= 2
            }
        }
    }
}
#endif
