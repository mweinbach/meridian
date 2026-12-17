import Foundation

/// An optional geometric response on a solid or its passive contact faces.
/// Use a connected, lower-detail proxy in the same local frame when the art
/// contains separate fittings, open seams or several million faces.
public struct Vibration: Codable, Equatable, Sendable {
    public var mesh: String?
    public var order: Int
    public var shell: Bool?
    public var modes: Int?

    public init(mesh: String? = nil, order: Int = 4, shell: Bool? = nil, modes: Int? = nil) {
        self.mesh = mesh
        self.order = order
        self.shell = shell
        self.modes = modes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(mesh: try c.decodeIfPresent(String.self, forKey: .mesh),
                  order: try c.decodeIfPresent(Int.self, forKey: .order) ?? 4,
                  shell: try c.decodeIfPresent(Bool.self, forKey: .shell),
                  modes: try c.decodeIfPresent(Int.self, forKey: .modes))
    }
}

/// Public probes expose the geometry, frequencies and signed shape response.
/// The full displacement polynomial stays with the immutable asset library.
public struct VibrationReport: Encodable, Sendable {
    public let entity, mesh: String
    public let order, triangles: Int
    public let center: D3
    public let size: V3
    public let area, volume, mass, geometricError: Double
    public let wallThickness: Double?
    public let frequenciesHz: [Double]
    public let participation: [Float]?
    public let refinement: MeshModes.Refinement?
}

struct PreparedVibration: Sendable {
    struct Key: Hashable, Sendable {
        let name: String
        let meshes: [ObjectIdentifier]
        let scale: V3
        let thickness: Double?
        let order: Int
        let modes: Int
        let poisson: Double
    }
    let key: Key
    let solution: MeshModes
    let triangles: Int
    let error: Double

    // For fixed geometry and Poisson ratio the eigenspace is independent
    // of E and ρ. Solve once with a 1,000 m/s reference material. Retuning
    // either property rescales frequency and mass normalization exactly.
    static func reference(_ poisson: Double) -> PhysicalMaterial {
        PhysicalMaterial(density: 1000, youngModulus: 1e9, poissonRatio: poisson)
    }
    func frequencies(_ material: PhysicalMaterial) -> [Double] {
        let factor = material.waveSpeed / 1000
        return solution.modes.map { $0.frequencyHz * factor }
    }
    func participation(_ material: PhysicalMaterial, at point: V3, direction: V3) -> [Float] {
        let factor = Float(sqrt(1000 / material.density))
        return solution.participation(at: point, direction: direction).map { $0 * factor }
    }

    /// A repeated eigenvalue has no preferred basis. For example, turning
    /// an axisymmetric casting merely rotates the two bending coordinates.
    /// Preserve their joint squared projection in one oscillator and leave
    /// the other lanes available for higher, distinct partials.
    func strike(_ material: PhysicalMaterial, at point: V3, direction: V3) -> MeshStrike {
        let projection = participation(material, at: point, direction: direction)
        let spectrum = frequencies(material)
        var bands = [Double](), weights = [Float]()
        for (f, q) in zip(spectrum, projection) {
            if let prior = bands.last, f - prior < prior * 1e-6 {
                let i = weights.count - 1
                weights[i] = hypotf(weights[i], q)
            } else {
                if bands.count == 8 { break }
                bands.append(f)
                weights.append(q)
            }
        }
        return MeshStrike(frequenciesHz: bands, coupling: weights, mass: solution.volume * material.density,
                          area: solution.area)
    }
}

extension Assets {
    /// Keep material, scale and geometry edits atomic. A fork shares its
    /// parent's immutable solutions. No eigensolver runs on a contact tick.
    mutating func prepareVibrations(in entities: [String: Entity], materials: [String: PhysicalMaterial],
                                    changing id: String? = nil, loading: Bool = false) throws {
        var ids = loading ? entities.values.compactMap { $0.vibration != nil ? $0.id : nil } : Array(vibrations.keys)
        if let id, entities[id]?.vibration != nil, vibrations[id] == nil { ids.append(id) }
        guard !ids.isEmpty else {
            if loading { vibrations.removeAll() }
            return
        }
        var prepared: [String: PreparedVibration] = [:]
        var shared = Dictionary(vibrations.values.map { ($0.key, $0) }, uniquingKeysWith: { a,_ in a })
        for id in ids {
            guard let item = entities[id], let request = item.vibration else { continue }
            guard !item.isFluid else { throw SceneError.invalidEntity(id, reason: "vibration does not apply to a liquid or a basin") }
            guard let e = item.resolved(in: entities, models: models) else {
                throw SceneError.invalidEntity(id, reason: item.hierarchyFault(in: entities, models: models))
            }
            guard (2...MeshModes.maximumOrder).contains(request.order) else {
                throw SceneError.invalidEntity(id, reason: "vibration order is \(request.order); use 2...\(MeshModes.maximumOrder)")
            }
            let useWall = request.shell ?? (e.wallThickness != nil)
            guard !useWall || e.wallThickness != nil else { throw ModelingError("A midsurface needs a wall thickness in metres") }
            let thickness = useWall ? e.wallThickness.map(Double.init) : nil
            let name = request.mesh ?? e.mesh
            let input: [Mesh]
            if let mesh = meshes[name], dynamicGuideCount(name) == nil { input = [mesh] }
            else if let model = models[name], model.skinnedPartIndices.isEmpty { input = model.parts.map(\.mesh) }
            else { throw ModelingError("Choose a static mesh for the vibration calculation") }

            var selected = input, error = 0.0
            var faces = input.reduce(0) { $0 + $1.indices.count / 3 }
            // Keep the highest available detail that fits the solve.
            var levels = [Int](repeating: 0, count: input.count)
            while faces > MeshModes.maximumTriangles {
                let available = input.indices.filter { levels[$0] < input[$0].detailLevels.count }
                guard let i = available.max(by: { selected[$0].indices.count < selected[$1].indices.count }) else {
                    throw ModelingError("Supply a connected vibration proxy with at most \(MeshModes.maximumTriangles) faces")
                }
                let level = input[i].detailLevels[levels[i]]
                faces += (level.mesh.indices.count - selected[i].indices.count) / 3
                levels[i] += 1
                selected[i] = level.mesh
                error = max(error, Double(level.error * e.visualScale.max()))
            }
            let material: PhysicalMaterial
            let look = appearance(e)
            if let key = look.physicalMaterial ?? look.texture.flatMap({ files[$0]?.physicalMaterial }) {
                guard let value = Game.material(key, library: materials) else { throw SceneError.missingAsset(key) }
                material = value
            } else {
                material = .preset(defaultSurface(of: e))
            }
            let key = PreparedVibration.Key(name: name, meshes: selected.map(ObjectIdentifier.init), scale: e.visualScale,
                                            thickness: thickness, order: request.order, modes: request.modes ?? 8,
                                            poisson: material.poissonRatio)
            if shared[key] == nil {
                let solution = try MeshModes.solve(selected, scale: e.visualScale,
                                                   material: PreparedVibration.reference(material.poissonRatio),
                                                   wallThickness: thickness, order: request.order, count: key.modes)
                shared[key] = PreparedVibration(key: key, solution: solution, triangles: faces, error: error)
            }
            prepared[id] = shared[key]
        }
        vibrations = prepared
    }

    func defaultSurface(of source: Entity) -> FootstepSurface {
        let entity = appearance(source)
        if let tag = entity.surface ?? entity.texture.flatMap({ files[$0]?.surface }) { return tag }
        let parts = models[entity.mesh]?.parts
        let part = parts?.count == 1 ? parts?.first?.material : nil
        let metallic = entity.metallic == 0 ? part?.metallic ?? 0 : entity.metallic
        return entity.orm == nil && part?.orm == nil && metallic > 0.75 ? .metal : .stone
    }
}

extension Game {
    /// A point and direction, when supplied, are both in world coordinates.
    public func vibrationReport(_ id: String, at point: D3? = nil, direction: V3 = V3(0,1,0)) -> VibrationReport? {
        guard let face = worldEntity(id) else { return nil }
        let e = structuralShell(of: face)
        guard let bake = assets.vibrations[e.id] else { return nil }
        let solution = bake.solution, material = physicalMaterial(of: e)
        let basis = Basis(e)
        let projection = point.map { p in
            bake.participation(material, at: V3(basis.inverse(p - e.position)), direction: V3(basis.inverse(D3(direction))))
        }
        return VibrationReport(entity: e.id, mesh: bake.key.name, order: solution.order, triangles: bake.triangles,
                               center: solution.center, size: solution.size, area: solution.area,
                               volume: solution.volume, mass: solution.volume * material.density, geometricError: bake.error,
                               wallThickness: bake.key.thickness, frequenciesHz: bake.frequencies(material),
                               participation: projection, refinement: solution.refinement)
    }
}
