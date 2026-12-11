import Foundation

/// Free vibration of a connected, homogeneous, isotropic part. The
/// reference geometry and every evaluation point use scaled mesh-local
/// metres, including the original pivot offset. No world pose is baked.
public struct MeshModes: Codable, Equatable, Sendable {
    public static let maximumTriangles = 131_072
    public static let maximumOrder = 10
    public static let maximumModes = 24

    public struct Mode: Codable, Equatable, Sendable {
        public let frequencyHz: Double
        /// Vector-valued Cartesian monomials in ascending total degree.
        /// Within a degree the X and then Y powers descend. The vectors
        /// are in the original mesh axes and have units of kg^(-1/2).
        public let coefficients: [D3]
    }

    /// Relative change of each sorted frequency from the same geometry
    /// at a lower order. This measures resolution sensitivity, not error
    /// against a manufactured part. The ratio survives material retuning.
    public struct Refinement: Codable, Equatable, Sendable {
        public let referenceOrder: Int
        public let relativeFrequencyChanges: [Double]
    }

    public let center: D3
    public let size: V3
    public let area, volume, mass: Double
    public let order: Int
    public let modes: [Mode]
    public let refinement: Refinement?
    // Normalize in the surface's principal frame for conditioning, but
    // keep the public pivot and all displacement vectors in mesh axes.
    let origin: D3
    let coordinates: [D3]

    public var isValid: Bool {
        guard (2...Self.maximumOrder).contains(order), (1...Self.maximumModes).contains(modes.count),
              center.inWorld, origin.inWorld, D3(size).inWorld, size.min() > 0,
              [area, volume, mass].allSatisfy({ $0 > 0 && $0.isFinite }),
              coordinates.count == 3, coordinates.allSatisfy({ $0.inWorld && $0.norm > 0 }) else { return false }
        if let refinement {
            guard order >= 4, refinement.referenceOrder == order-2,
                  refinement.relativeFrequencyChanges.count == modes.count,
                  refinement.relativeFrequencyChanges.allSatisfy({ $0 > -1 && $0.isFinite }) else { return false }
        }
        for i in 0..<3 {
            let a = coordinates[i], b = coordinates[(i+1) % 3]
            if abs(a.projected(on: b)) > 1e-8 * a.norm * b.norm { return false }
        }
        let terms = (order+1)*(order+2)*(order+3)/6
        var prior = 0.0
        for mode in modes {
            guard mode.frequencyHz.isFinite, mode.frequencyHz >= prior, mode.frequencyHz > 0,
                  mode.coefficients.count == terms, mode.coefficients.contains(where: { $0 != .zero }),
                  mode.coefficients.allSatisfy(\.inWorld) else { return false }
            prior = mode.frequencyHz
        }
        return true
    }

    public static func solve(_ mesh: Mesh, scale: V3 = V3(repeating: 1), material: PhysicalMaterial,
                             wallThickness: Double? = nil, order: Int = 4, count: Int = 8) throws -> Self {
        try solve([mesh], scale: scale, material: material, wallThickness: wallThickness, order: order, count: count)
    }

    /// A thickness extrudes every midsurface triangle symmetrically. Omit
    /// thickness for a watertight, consistently wound solid boundary.
    public static func solve(_ meshes: [Mesh], scale: V3 = V3(repeating: 1), material: PhysicalMaterial,
                             wallThickness: Double? = nil, order: Int = 4, count: Int = 8) throws -> Self {
        guard (2...maximumOrder).contains(order), (1...maximumModes).contains(count),
              D3(scale).inWorld, scale.min() > 0, material.isValid,
              wallThickness.map({ $0.isFinite && $0 > 0 }) != false else {
            throw ModelingError("Use order 2...\(maximumOrder), 1...24 modes, a valid material and positive dimensions")
        }
        let shape = try RitzGeometry(meshes, scale: D3(scale), thickness: wallThickness)
        let integrals = try shape.moments(order: order)
        let mass = integrals.volume * material.density
        let fields = try shape.fields(integrals.moments, order: order, material: material, mass: mass, count: count)
        let coordinates = (0..<3).map { shape.axes[$0] / shape.halfSize[$0] }
        let result = Self(center: shape.center, size: shape.size, area: shape.area, volume: integrals.volume,
                          mass: mass, order: order, modes: fields.modes, refinement: fields.refinement,
                          origin: shape.origin, coordinates: coordinates)
        guard result.isValid else { throw ModelingError("Unresolvable modal model. Inspect geometry and units.") }
        return result
    }

    private func basis(at point: V3) -> [Double] {
        guard (2...Self.maximumOrder).contains(order), coordinates.count == 3, D3(point).inWorld else { return [] }
        let q = D3(point) - origin
        var power = [D3(repeating: 1)]
        // Every input triangle or wall prism lies in this oriented box.
        // Preserve its interior exactly. A contact on a larger collision
        // proxy must not extrapolate high powers beyond the structure.
        let local = D3(coordinates[0].projected(on: q), coordinates[1].projected(on: q), coordinates[2].projected(on: q))
        let p = local.clamped(lowerBound: D3(repeating: -1), upperBound: D3(repeating: 1))
        for i in 0..<order { power.append(power[i] * p) }
        var terms = [Double]()
        terms.reserveCapacity((order+1)*(order+2)*(order+3)/6)
        for d in 0...order {
            for x in stride(from: d, through: 0, by: -1) {
                for y in stride(from: d-x, through: 0, by: -1) {
                    terms.append(power[x].x * power[y].y * power[d-x-y].z)
                }
            }
        }
        return terms
    }

    private func evaluate(_ mode: Mode, _ terms: [Double]) -> D3 {
        guard terms.count == mode.coefficients.count else { return .zero }
        var result = D3.zero
        for i in terms.indices { result += mode.coefficients[i] * terms[i] }
        return result
    }

    /// Mass-normalized displacement. A missing mode has zero response.
    public func displacement(mode index: Int, at point: V3) -> V3 {
        guard modes.indices.contains(index) else { return .zero }
        return V3(evaluate(modes[index], basis(at: point)))
    }

    /// Signed coupling to a unit impulse in the incoming local direction.
    public func participation(at point: V3, direction: V3) -> [Float] {
        let terms = basis(at: point), n = D3(normalized(direction))
        return modes.map { Float(evaluate($0, terms).projected(on: n)) }
    }
}
