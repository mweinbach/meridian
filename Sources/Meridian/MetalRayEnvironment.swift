#if os(macOS)
import Foundation
import Metal

/// The importance map of a bright environment on the GPU: the tables the CPU
/// path tracer builds in `RayEnvironment`, uploaded once per panorama. Absent
/// when the image light is spread out, so diffuse skies trace as before.
final class MetalRayEnvironment {
    private struct Size {
        var width: UInt32 = 0
        var height: UInt32 = 0
    }

    /// Holding the panorama keeps its identity from being reused.
    private let panorama: Texture2D
    private let tables: (rows: any MTLBuffer, columns: any MTLBuffer, density: any MTLBuffer)?
    private var size = Size()

    private init(_ lighting: ImageLighting, device: any MTLDevice) throws {
        panorama = lighting.probe.panorama
        guard let map = RayEnvironment(lighting) else {
            tables = nil
            return
        }
        func upload(_ values: [Float]) throws -> any MTLBuffer {
            guard let buffer = values.withUnsafeBytes({
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            }) else { throw MetalFailure("Cannot allocate Metal environment sampling tables") }
            return buffer
        }
        tables = (try upload(map.rows), try upload(map.columns), try upload(map.density))
        size = Size(width: UInt32(map.width), height: UInt32(map.height))
    }

    /// The tables depend on the panorama's pixels alone. Rotation, tint and
    /// intensity are applied when a direction is looked up.
    static func matching(_ lighting: ImageLighting?, previous: MetalRayEnvironment?,
                         device: any MTLDevice) throws -> MetalRayEnvironment? {
        guard let lighting else { return nil }
        if let previous, previous.panorama === lighting.probe.panorama { return previous }
        return try MetalRayEnvironment(lighting, device: device)
    }

    static func bind(_ environment: MetalRayEnvironment?, to encoder: any MTLComputeCommandEncoder, empty: any MTLBuffer) {
        var size = environment?.size ?? Size()
        encoder.setBytes(&size, length: MemoryLayout<Size>.stride, index: 10)
        encoder.setBuffer(environment?.tables?.rows ?? empty, offset: 0, index: 11)
        encoder.setBuffer(environment?.tables?.columns ?? empty, offset: 0, index: 12)
        encoder.setBuffer(environment?.tables?.density ?? empty, offset: 0, index: 13)
    }
}
#endif
