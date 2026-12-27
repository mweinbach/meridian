import Foundation

/// A placement in shape space. The angle uses the polygon editor's right-handed
/// Y rotation. Draw's positive yaw turns in the opposite direction.
public struct GeometryPlacement: Equatable, Sendable {
    public let position: V3
    public let scale, rotation: Float
    public let color: V3
    let wave: GeometryWave?

    public func offset(atTick tick: Int) -> V3 {
        guard let wave else { return position }
        let turns = Double(tick) * Game.timeStep * Double(wave.hz)
        let angle = Float(turns.remainder(dividingBy: 1)) * (2 * Float.pi) + wave.phase
        return position + V3(0, wave.amplitude * sinf(angle), 0)
    }

    public func transform(_ point: V3, atTick tick: Int = 0) -> V3 {
        offset(atTick: tick) + rotate(point * scale, by: V3(0, rotation, 0))
    }
}

struct GeometryWave: Equatable, Sendable {
    let amplitude, hz, phase: Float
}

/// One immutable prototype and a compact array of placements. A plain mesh
/// joined to instances contributes a single identity placement.
public struct GeometryBatch: Sendable {
    public let source: PolyMesh
    public let placements: [GeometryPlacement]
    let requiresRealize: Bool

    var triangles: Int { source.triangleCount * placements.count }
}

public enum GeometryOutput: Sendable {
    case mesh(PolyMesh)
    case instances([GeometryBatch])

    var batches: [GeometryBatch] {
        switch self {
        case .mesh(let mesh):
            let identity = GeometryPlacement(position: .zero, scale: 1, rotation: 0, color: V3(repeating: 1), wave: nil)
            return [GeometryBatch(source: mesh, placements: [identity], requiresRealize: false)]
        case .instances(let batches): return batches
        }
    }

    /// An explicit topology snapshot. Material multipliers are scene attributes,
    /// not polygon parts. Preserve the legacy instance order and transform math.
    public func realized(atTick tick: Int = 0) throws -> PolyMesh {
        switch self {
        case .mesh(let mesh): return mesh
        case .instances(let batches):
            let count = batches.reduce(0) { $0 + $1.triangles }
            guard count <= GeometryGraph.maximumTriangles else {
                throw ModelingError("Realize exceeds triangle budget (\(count) requested, \(GeometryGraph.maximumTriangles) allowed). Reduce the source or point count.")
            }
            var builder = PolyBuilder(positions: [])
            for batch in batches {
                for placement in batch.placements {
                    builder.appendGeometry(batch.source) { placement.transform($0, atTick: tick) }
                }
            }
            return try builder.build()
        }
    }
}

/// A typed field is sampled at the original point index, before masking.
/// Arc-length samples and ordered grid / scatter sites share a 0...1 parameter.
enum GeometryField {
    case ramp(Float, Float)
    case random(Float, Float, UInt32)

    func sample(_ index: Int, _ factor: Float) -> Float {
        switch self {
        case let .ramp(a, b): return a + (b - a) * factor
        case let .random(a, b, seed):
            var stream = SceneryRandom(seed &+ (UInt32(index) &* 0x9e37_79b9))
            return a + (b - a) * stream.unit()
        }
    }
}

struct GeometryTint {
    let a, b: V3
    let factor: GeometryField?

    func sample(_ index: Int, _ t: Float) -> V3 {
        let weight = min(1, max(0, factor?.sample(index, t) ?? t))
        return a + (b - a) * weight
    }
}

struct GeometryMask {
    let interval: ClosedRange<Float>
    let factor: GeometryField?
}
