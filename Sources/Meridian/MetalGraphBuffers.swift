#if canImport(MetalKit)
import Foundation
import Metal

/// Shared by instances of the same program during one pass or ray world build.
/// The caller keeps the buffers resident for the lifetime of their GPU addresses.
struct MetalGraphBuffers {
    private(set) var buffers = [[V4]: any MTLBuffer]()

    mutating func buffer(_ program: ShaderProgram?, device: any MTLDevice) throws -> any MTLBuffer {
        let words = program?.words ?? [.zero]
        if let buffer = buffers[words] { return buffer }
        guard let buffer = words.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count,
                                                                      options: .storageModeShared) }) else {
            throw MetalFailure("Cannot allocate material graph instructions")
        }
        buffers[words] = buffer
        return buffer
    }
}
#endif
