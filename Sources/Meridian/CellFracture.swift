import Foundation

/// Options for deterministic 3D Voronoi cell fracture of a closed, manifold mesh.
/// All coordinates (`impact`, `sites`, `axis`) are expressed in the source mesh's local space.
/// `margin` is a dimensionless fraction of the source mesh's longest bounding-box extent so
/// fracturing produces identical fragment topology across uniform scales.
public struct CellFractureOptions: Codable, Equatable, Sendable {
    public enum Distribution: String, Codable, CaseIterable, Sendable {
        /// Deterministic rejection sampling inside the mesh volume.
        case uniform
        /// Concentrated around `impact` within `clusterRadius` (fraction `clusterRatio`), rest uniform.
        case clustered
        /// Concentric rings and radial spokes around `impact` perpendicular to `axis`.
        case radial
    }

    public static let countRange = 2...256
    public static let relaxRange = 0...5
    public static let marginRange: ClosedRange<Double> = 0...0.05
    public static let minimumVolumeRatioRange: ClosedRange<Double> = 0...0.1
    public static let clusterRatioRange: ClosedRange<Double> = 0...1

    /// Number of generated Voronoi sites (2...256). Ignored when explicit `sites` are supplied.
    public var count: Int
    /// Deterministic RNG seed (default 1).
    public var seed: UInt32
    /// Site placement strategy (default `.uniform`).
    public var distribution: Distribution
    /// Optional focal point in source mesh local space for `.clustered` and `.radial` distributions.
    public var impact: D3?
    /// Optional cluster radius in source mesh local meters (> 0) for `.clustered` (default 0.25 of max extent).
    public var clusterRadius: Double?
    /// Fraction of sites placed inside `clusterRadius` for `.clustered` (0...1, default 0.65).
    public var clusterRatio: Double?
    /// Optional axis in source mesh local space for `.radial` (default: shortest bounding-box axis).
    public var axis: D3?
    /// Explicit Voronoi seed points in source mesh local space (2...256). Overrides `count` and `distribution`.
    public var sites: [D3]?
    /// Lloyd centroid relaxation iterations (0...5, default 0).
    public var relaxIterations: Int?
    /// Dimensionless inset fraction along cut planes (0...0.05 of longest mesh extent, default 0).
    /// Each side retreats by `margin * 0.5` along the bisector normal.
    public var margin: Double?
    /// Face-group name assigned to newly created interior cut faces (default `"interior"`).
    public var interiorPart: String?
    /// Optional visual material key (library or preset) applied to newly created interior cut faces.
    public var interiorMaterial: String?
    /// Planar projection UV repeats per meter on interior cut faces (> 0, default 1.0).
    public var uvScale: Float?
    /// Drop microscopic slivers below this fraction of the source volume (0...0.1, default 1e-4).
    public var minimumVolumeRatio: Double?

    public init(
        count: Int = 16,
        seed: UInt32 = 1,
        distribution: Distribution = .uniform,
        impact: D3? = nil,
        clusterRadius: Double? = nil,
        clusterRatio: Double? = nil,
        axis: D3? = nil,
        sites: [D3]? = nil,
        relaxIterations: Int? = nil,
        margin: Double? = nil,
        interiorPart: String? = nil,
        interiorMaterial: String? = nil,
        uvScale: Float? = nil,
        minimumVolumeRatio: Double? = nil
    ) {
        self.count = count
        self.seed = seed
        self.distribution = distribution
        self.impact = impact
        self.clusterRadius = clusterRadius
        self.clusterRatio = clusterRatio
        self.axis = axis
        self.sites = sites
        self.relaxIterations = relaxIterations
        self.margin = margin
        self.interiorPart = interiorPart
        self.interiorMaterial = interiorMaterial
        self.uvScale = uvScale
        self.minimumVolumeRatio = minimumVolumeRatio
    }

    private enum CodingKeys: String, CodingKey {
        case count, seed, distribution, impact, clusterRadius, clusterRatio, axis, sites
        case relaxIterations, margin, interiorPart, interiorMaterial, uvScale, minimumVolumeRatio
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            count: try c.decodeIfPresent(Int.self, forKey: .count) ?? 16,
            seed: try c.decodeIfPresent(UInt32.self, forKey: .seed) ?? 1,
            distribution: try c.decodeIfPresent(Distribution.self, forKey: .distribution) ?? .uniform,
            impact: try c.decodeIfPresent(D3.self, forKey: .impact),
            clusterRadius: try c.decodeIfPresent(Double.self, forKey: .clusterRadius),
            clusterRatio: try c.decodeIfPresent(Double.self, forKey: .clusterRatio),
            axis: try c.decodeIfPresent(D3.self, forKey: .axis),
            sites: try c.decodeIfPresent([D3].self, forKey: .sites),
            relaxIterations: try c.decodeIfPresent(Int.self, forKey: .relaxIterations),
            margin: try c.decodeIfPresent(Double.self, forKey: .margin),
            interiorPart: try c.decodeIfPresent(String.self, forKey: .interiorPart),
            interiorMaterial: try c.decodeIfPresent(String.self, forKey: .interiorMaterial),
            uvScale: try c.decodeIfPresent(Float.self, forKey: .uvScale),
            minimumVolumeRatio: try c.decodeIfPresent(Double.self, forKey: .minimumVolumeRatio)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(count, forKey: .count)
        try c.encode(seed, forKey: .seed)
        try c.encode(distribution, forKey: .distribution)
        try c.encodeIfPresent(impact, forKey: .impact)
        try c.encodeIfPresent(clusterRadius, forKey: .clusterRadius)
        try c.encodeIfPresent(clusterRatio, forKey: .clusterRatio)
        try c.encodeIfPresent(axis, forKey: .axis)
        try c.encodeIfPresent(sites, forKey: .sites)
        try c.encodeIfPresent(relaxIterations, forKey: .relaxIterations)
        try c.encodeIfPresent(margin, forKey: .margin)
        try c.encodeIfPresent(interiorPart, forKey: .interiorPart)
        try c.encodeIfPresent(interiorMaterial, forKey: .interiorMaterial)
        try c.encodeIfPresent(uvScale, forKey: .uvScale)
        try c.encodeIfPresent(minimumVolumeRatio, forKey: .minimumVolumeRatio)
    }

    public var resolvedInteriorPart: String {
        guard let name = interiorPart?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return "interior"
        }
        return name
    }

    public var resolvedRelaxIterations: Int { relaxIterations ?? 0 }
    public var resolvedMargin: Double { margin ?? 0 }
    public var resolvedUVScale: Float { uvScale ?? 1.0 }
    public var resolvedMinimumVolumeRatio: Double { minimumVolumeRatio ?? 1e-4 }
    public var resolvedClusterRatio: Double { clusterRatio ?? 0.65 }

    public func validate() throws {
        if let sites {
            guard Self.countRange.contains(sites.count) else {
                throw ModelingError("Cell fracture sites count is \(sites.count); expected \(Self.countRange.lowerBound)...\(Self.countRange.upperBound)")
            }
            for (i, p) in sites.enumerated() {
                guard p.x.isFinite && p.y.isFinite && p.z.isFinite else {
                    throw ModelingError("Cell fracture site[\(i)] must have finite coordinates")
                }
            }
        } else {
            guard Self.countRange.contains(count) else {
                throw ModelingError("Cell fracture count is \(count); expected \(Self.countRange.lowerBound)...\(Self.countRange.upperBound)")
            }
        }
        if let impact {
            guard impact.x.isFinite && impact.y.isFinite && impact.z.isFinite else {
                throw ModelingError("Cell fracture impact must have finite coordinates")
            }
        }
        if let clusterRadius {
            guard clusterRadius.isFinite && clusterRadius > 0 && clusterRadius <= 1e9 else {
                throw ModelingError("Cell fracture clusterRadius must be finite, > 0, and <= 1e9")
            }
        }
        if let clusterRatio {
            guard clusterRatio.isFinite && Self.clusterRatioRange.contains(clusterRatio) else {
                throw ModelingError("Cell fracture clusterRatio is \(clusterRatio); expected 0...1")
            }
        }
        if let axis {
            guard axis.x.isFinite && axis.y.isFinite && axis.z.isFinite else {
                throw ModelingError("Cell fracture axis must have finite coordinates")
            }
            let lenSq = axis.x * axis.x + axis.y * axis.y + axis.z * axis.z
            guard lenSq > 1e-18 else {
                throw ModelingError("Cell fracture axis must be nonzero")
            }
        }
        if let relaxIterations {
            guard Self.relaxRange.contains(relaxIterations) else {
                throw ModelingError("Cell fracture relaxIterations is \(relaxIterations); expected 0...5")
            }
        }
        if let margin {
            guard margin.isFinite && Self.marginRange.contains(margin) else {
                throw ModelingError("Cell fracture margin is \(margin); expected 0...0.05")
            }
        }
        if let uvScale {
            guard uvScale.isFinite && uvScale > 0 && uvScale <= 1e6 else {
                throw ModelingError("Cell fracture uvScale must be finite, > 0, and <= 1e6")
            }
        }
        if let minimumVolumeRatio {
            guard minimumVolumeRatio.isFinite && Self.minimumVolumeRatioRange.contains(minimumVolumeRatio) else {
                throw ModelingError("Cell fracture minimumVolumeRatio is \(minimumVolumeRatio); expected 0...0.1")
            }
        }
        if let interiorPart {
            let trimmed = interiorPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty && trimmed.count <= 160 else {
                throw ModelingError("Cell fracture interiorPart must be a non-empty name up to 160 characters")
            }
        }
        if let interiorMaterial {
            let trimmed = interiorMaterial.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty && trimmed.count <= 160 else {
                throw ModelingError("Cell fracture interiorMaterial must be a non-empty material key up to 160 characters")
            }
        }
    }
}

/// One watertight fragment produced by Voronoi cell fracture, re-centered on its
/// exact signed-volume center of mass (`originOffset`).
public struct CellFractureShard: Sendable, Equatable {
    /// Deterministic index in `CellFractureResult.shards`.
    public let index: Int
    /// Index of the generating Voronoi site.
    public let siteIndex: Int
    /// Closed, manifold shard mesh centered on `originOffset`.
    public let mesh: PolyMesh
    /// Part index assigned to newly created interior cut faces.
    public let interiorPartIndex: Int
    /// Face-group name for interior cut faces (stored in `mesh.groups`).
    public let interiorPart: String
    /// Exact signed-volume center of mass in the source mesh's local space.
    public let originOffset: D3
    /// Exact signed volume in source mesh cubic units (m³).
    public let volume: Double
    /// Bounding box in shard-local space (relative to `originOffset`).
    public let low: V3
    public let high: V3
    /// Number of newly created interior cut faces.
    public let interiorFaceCount: Int
    /// Validated convex hull vertices in shard-local space (up to `ColliderSettings.defaultVertices`).
    public let hullVertices: [D3]
    /// Number of merged faces on the shard's convex hull.
    public let hullFaceCount: Int
}

/// Shared cut-face adjacency between two shards `a` and `b` (`a < b`).
public struct CellFractureBond: Codable, Equatable, Sendable {
    public let a: Int
    public let b: Int
    /// Shared cut face area in source mesh square units (m²).
    public let area: Double
    /// Shared cut face centroid in the source mesh's local space.
    public let center: D3
    /// Unit normal pointing from shard `a` toward shard `b`.
    public let normal: D3
}

/// Deterministic output of Voronoi cell fracture on a single mesh.
public struct CellFractureResult: Sendable {
    public let shards: [CellFractureShard]
    public let bonds: [CellFractureBond]
    public let sourceVolume: Double
    public let fragmentVolume: Double
    public let droppedSlivers: Int
}

/// Summary returned after fracturing a scene entity into shard entities and optional glue joints.
public struct CellFractureEntityResult: Codable, Equatable, Sendable {
    public let shards: [String]
    public let joints: [String]
    public let sourceVolume: Double
    public let fragmentVolume: Double
    public let bondCount: Int
    public let droppedSlivers: Int
}

/// Impact-triggered Voronoi cell fracture attached to an `Entity`.
/// The entity stays intact until a non-trigger contact delivers an impact impulse
/// (`Contact.impactImpulse`) >= `threshold` (N·s), then fractures deterministically.
public struct CellFractureTrigger: Codable, Equatable, Sendable {
    public static let densityRange: ClosedRange<Float> = 0.001...1e6
    public static let bondRange: ClosedRange<Double> = 0.0001...1e15

    public var options: CellFractureOptions
    /// Normal collision impact impulse threshold in N·s (must be finite and > 0).
    public var threshold: Double
    /// Shard material density in kg/m³ (0.001...1e6, default 1000).
    public var density: Float?
    /// Optional glue bond strength in N/m² (Pa); multiplied by bond area (m²) for `Joint.breakForce`.
    public var bondStrength: Double?
    /// Optional glue bond torque strength in N·m/m²; multiplied by bond area (m²) for `Joint.breakTorque`.
    public var bondTorque: Double?
    /// Optional progressive response for every shared cut face.
    public var bondMaterial: BondMaterial?
    /// Optional prefix for spawned shard entity IDs (default: source entity ID).
    public var prefix: String?

    public init(
        options: CellFractureOptions = .init(),
        threshold: Double = 5.0,
        density: Float? = nil,
        bondStrength: Double? = nil,
        bondTorque: Double? = nil,
        bondMaterial: BondMaterial? = nil,
        prefix: String? = nil
    ) {
        self.options = options
        self.threshold = threshold
        self.density = density
        self.bondStrength = bondStrength
        self.bondTorque = bondTorque
        self.bondMaterial = bondMaterial
        self.prefix = prefix
    }

    public func validate(for entityID: String) throws {
        try bondMaterial?.validateGlue(entityID, strength: bondStrength, torque: bondTorque)
        do {
            try options.validate()
        } catch {
            throw SceneError.invalidEntity(entityID, reason: "cellFracture: \(error)")
        }
        guard threshold.isFinite && threshold > 0 && threshold <= 1e15 else {
            throw SceneError.invalidEntity(entityID, reason: "cellFracture threshold must be finite, > 0, and <= 1e15 N·s")
        }
        if let density {
            guard density.isFinite && Self.densityRange.contains(density) else {
                throw SceneError.invalidEntity(entityID, reason: "cellFracture density must be in 0.001...1e6 kg/m³")
            }
        }
        if let bondStrength {
            guard bondStrength.isFinite && Self.bondRange.contains(bondStrength) else {
                throw SceneError.invalidEntity(entityID, reason: "cellFracture bondStrength must be in 0.0001...1e15 N/m²")
            }
        }
        if let bondTorque {
            guard bondTorque.isFinite && Self.bondRange.contains(bondTorque) else {
                throw SceneError.invalidEntity(entityID, reason: "cellFracture bondTorque must be in 0.0001...1e15 N·m/m²")
            }
        }
        if let prefix {
            let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty && trimmed.count <= 120 else {
                throw SceneError.invalidEntity(entityID, reason: "cellFracture prefix must be 1...120 non-whitespace characters")
            }
        }
    }
}

public extension PolyMesh {
    /// Deterministically fracture this closed, manifold polygon mesh into 3D Voronoi shards.
    func cellFracture(_ options: CellFractureOptions = .init()) throws -> CellFractureResult {
        try CellFractureEngine.fracture(self, options: options)
    }
}

public extension Mesh {
    /// Deterministically fracture this closed, manifold triangle mesh into 3D Voronoi shards.
    func cellFracture(_ options: CellFractureOptions = .init()) throws -> CellFractureResult {
        let poly = try PolyMesh(self, recoverQuads: false)
        return try CellFractureEngine.fracture(poly, options: options)
    }
}
