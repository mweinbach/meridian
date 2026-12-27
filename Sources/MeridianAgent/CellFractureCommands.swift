import Foundation
import Meridian

extension Catalog {
    private static let cellFractureOptionFields: [String: String] = [
        "count": "number of generated Voronoi sites, 2...256, default 16 (ignored when sites is given)",
        "seed": "deterministic RNG seed (unsigned 32-bit integer), default 1",
        "distribution": "uniform | clustered | radial, default uniform",
        "impact": "[x,y,z] focal point in source mesh local space for clustered or radial distribution",
        "clusterRadius": "radius in source mesh local meters (> 0) for clustered distribution, default 0.25 of max extent",
        "clusterRatio": "fraction of sites placed inside clusterRadius for clustered distribution, 0...1, default 0.65",
        "axis": "[x,y,z] axis in source mesh local space for radial distribution, default shortest bounding-box axis",
        "sites": "explicit 2...256 Voronoi seed points [[x,y,z], ...] in source mesh local space; overrides count and distribution",
        "relaxIterations": "Lloyd centroid relaxation passes, 0...5, default 0",
        "margin": "dimensionless inset fraction along cut planes (0...0.05 of longest mesh extent), default 0",
        "interiorPart": "face-group name for newly cut interior faces, default \"interior\"",
        "interiorMaterial": "visual material key (scene library or preset) assigned to newly cut interior faces",
        "uvScale": "planar UV repeats per meter on interior cut faces (> 0), default 1",
        "minimumVolumeRatio": "drop microscopic slivers below this fraction of the source volume, 0...0.1, default 0.0001"
    ]

    static let cellFractureCommands: [String: Operation] = [
        "fractureMesh": Operation(
            "Pre-fracture a closed, manifold shape, mesh, or model asset using deterministic 3D Voronoi cell fracture. Optionally register the shards as polygon shapes under registerPrefix and render an exploded preview PNG.",
            required: ["source"],
            cellFractureOptionFields.merging([
                "source": "shape, mesh, or model asset key",
                "registerPrefix": "optional prefix to register shard polygon shapes as <prefix>_shard_000, ...",
                "previewPng": "optional output .png path for an exploded preview image (2x2 or single three-quarter view)",
                "explode": "explosion offset factor for previewPng, 0...3, default 0.25",
                "width": "preview width in pixels, 64...2048, default 640",
                "height": "preview height in pixels, 64...2048, default 640",
                "backend": "software (default) or metal for previewPng"
            ]) { a, _ in a }
        ),
        "fractureEntity": Operation(
            "Shatter a scene entity immediately into Voronoi shard entities with convex hull colliders and optional breakable fixed glue joints. Entity world scale is baked into shard geometry so cells stay isotropic in meters.",
            required: ["name"],
            cellFractureOptionFields.merging([
                "name": "source entity ID",
                "prefix": "shard entity ID prefix, default is the source entity ID (<prefix>_shard_000, ...)",
                "density": "shard density in kg/m³, 0.001...1e6, default 1000",
                "bondStrength": "optional glue bond stress in N/m² (Pa); Joint.breakForce = bondStrength * area",
                "bondMaterial": "progressive glue material as for bodyJoint.bond, needs bondStrength or bondTorque",
                "bondTorque": "optional glue bond torque strength in N·m/m²; Joint.breakTorque = bondTorque * area",
                "keepSource": "keep the original source entity instead of removing it, default false",
                "dynamic": "spawn dynamic rigid bodies (true, default) or kinematic hull colliders (false)"
            ]) { a, _ in a }
        ),
        "setCellFracture": Operation(
            "Attach or update an impact-triggered Voronoi cell fracture component on an entity. The entity stays intact until a non-trigger contact delivers impactImpulse >= threshold (N·s).",
            required: ["name"],
            cellFractureOptionFields.merging([
                "name": "entity ID",
                "threshold": "collision impact impulse threshold in N·s (> 0), default 5",
                "density": "shard density in kg/m³, 0.001...1e6, default 1000",
                "bondStrength": "optional glue bond stress in N/m² (Pa); null clears",
                "bondMaterial": "progressive glue material as for bodyJoint.bond, null clears",
                "bondTorque": "optional glue bond torque strength in N·m/m²; null clears",
                "prefix": "optional shard entity ID prefix; null clears"
            ]) { a, _ in a }
        ),
        "clearCellFracture": Operation(
            "Remove an entity's impact-triggered cellFracture component.",
            required: ["name"],
            ["name": "entity ID"]
        ),
        "setForceField": Operation(
            "Attach or update a deterministic 3D force field on an entity. Uses the entity's world position, orientation, and scale (for box shape). Wind blows along local forward (-Z); vortex swirls around local +Y.",
            required: ["name"],
            [
                "name": "entity ID",
                "kind": "wind | point | vortex | turbulence | drag, default wind",
                "strength": "field magnitude (-1e6...1e6; >= 0 for drag). Units: m/s² (1/s for drag) in acceleration mode, or N (N·s/m for drag) in force mode. Default 10",
                "mode": "acceleration (default) | force",
                "falloff": "none (default) | linear | inverseSquare",
                "minDistance": "regularization / inner distance in meters, 0.001...1e6, default 0.1",
                "maxDistance": "outer cutoff distance (or sphere radius, default 5) in meters, 0.001...1e6; null clears to infinite",
                "shape": "infinite (default) | sphere | box",
                "noise": "wind gust noise amplitude, 0...2, default 0",
                "noiseFrequency": "spatial frequency of wind/turbulence noise in 1/m, 0.01...20, default 0.5",
                "noiseSpeed": "temporal speed of wind/turbulence noise in 1/s, 0...20, default 1",
                "inflow": "vortex inward radial pull factor, -5...5, default 0",
                "lift": "vortex axial lift factor along local +Y, -5...5, default 0",
                "seed": "deterministic noise seed (unsigned 32-bit integer), default 1",
                "affectRigid": "affect dynamic rigid bodies, default true",
                "affectDeformable": "affect non-pinned deformable particles, default true",
                "enabled": "enable the force field, default true"
            ]
        ),
        "clearForceField": Operation(
            "Remove an entity's forceField component.",
            required: ["name"],
            ["name": "entity ID"]
        ),
        "sampleForceField": Operation(
            "Evaluate the combined force (N) and acceleration (m/s²) of all active force fields (or a single named one) at one or more world-space points.",
            required: ["points"],
            [
                "points": "1...1024 world-space points [[x,y,z], ...]",
                "name": "optional single force field entity ID; omit to sample all active fields",
                "velocity": "[x,y,z] particle velocity in m/s (affects drag), default [0,0,0]",
                "mass": "particle mass in kg (> 0), default 1",
                "time": "optional simulation time in seconds; omit for current scene tick time"
            ]
        )
    ]

    static func cellFractureParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard cellFractureCommands[operation] != nil else { return nil }
        let number: JSON = .object(["type": .string("number")])
        func vec3(_ nullable: Bool = false) -> [String: JSON] {
            let arr: [String: JSON] = ["type": .string("array"), "items": number, "minItems": .integer(3), "maxItems": .integer(3)]
            if nullable {
                return ["anyOf": .array([.object(arr), .object(["type": .string("null")])])]
            }
            return arr
        }
        func num(_ low: Double, _ high: Double, integer: Bool = false, nullable: Bool = false) -> [String: JSON] {
            let base: JSON = .object([
                "type": .string(integer ? "integer" : "number"),
                "minimum": .real(low),
                "maximum": .real(high)
            ])
            if nullable {
                return ["anyOf": .array([base, .object(["type": .string("null")])])]
            }
            return [
                "type": .string(integer ? "integer" : "number"),
                "minimum": .real(low),
                "maximum": .real(high)
            ]
        }
        func choices(_ values: [String]) -> [String: JSON] {
            ["type": .string("string"), "enum": .array(values.map(JSON.string))]
        }
        func nullableString() -> [String: JSON] {
            ["type": .array([.string("string"), .string("null")])]
        }

        var shape: [String: JSON]
        switch name {
        case "count": shape = num(2, 256, integer: true)
        case "seed": shape = num(0, Double(UInt32.max), integer: true)
        case "distribution": shape = choices(CellFractureOptions.Distribution.allCases.map(\.rawValue))
        case "impact", "axis": shape = vec3(operation == "setCellFracture")
        case "clusterRadius": shape = num(1e-9, 1e9, nullable: operation == "setCellFracture")
        case "clusterRatio": shape = num(0, 1, nullable: operation == "setCellFracture")
        case "sites":
            shape = [
                "type": .string("array"),
                "items": .object(vec3()),
                "minItems": .integer(2),
                "maxItems": .integer(256)
            ]
        case "relaxIterations": shape = num(0, 5, integer: true, nullable: operation == "setCellFracture")
        case "margin": shape = num(0, 0.05, nullable: operation == "setCellFracture")
        case "interiorPart", "interiorMaterial": shape = nullableString()
        case "uvScale": shape = num(1e-6, 1e6, nullable: operation == "setCellFracture")
        case "minimumVolumeRatio": shape = num(0, 0.1, nullable: operation == "setCellFracture")
        case "explode": shape = num(0, 3)
        case "width", "height": shape = num(64, 2048, integer: true)
        case "backend": shape = choices(["software", "metal"])
        case "density": shape = num(0.001, 1e6)
        case "bondStrength", "bondTorque": shape = num(0.0001, 1e15, nullable: true)
        case "bondMaterial": return nil // Shared nested schema in jointParameter.
        case "threshold": shape = num(1e-12, 1e15)
        case "keepSource", "dynamic", "affectRigid", "affectDeformable", "enabled": shape = ["type": .string("boolean")]
        case "prefix": shape = nullableString()
        case "kind": shape = choices(ForceFieldKind.allCases.map(\.rawValue))
        case "strength": shape = num(-1e6, 1e6)
        case "mode": shape = choices(ForceFieldMode.allCases.map(\.rawValue))
        case "falloff": shape = choices(ForceFalloff.allCases.map(\.rawValue))
        case "shape": shape = choices(ForceFieldShape.allCases.map(\.rawValue))
        case "minDistance": shape = num(0.001, 1e6, nullable: true)
        case "maxDistance": shape = num(0.001, 1e6, nullable: true)
        case "noise": shape = num(0, 2, nullable: true)
        case "noiseFrequency": shape = num(0.01, 20, nullable: true)
        case "noiseSpeed": shape = num(0, 20, nullable: true)
        case "inflow", "lift": shape = num(-5, 5, nullable: true)
        case "points":
            shape = [
                "type": .string("array"),
                "items": .object(vec3()),
                "minItems": .integer(1),
                "maxItems": .integer(1024)
            ]
        case "velocity": shape = vec3()
        case "mass": shape = num(1e-12, 1e9)
        case "time": shape = ["type": .string("number")]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

private struct FractureMeshReply: Encodable {
    let source: String
    let shardCount: Int
    let sourceVolume: Double
    let fragmentVolume: Double
    let bondCount: Int
    let droppedSlivers: Int
    let registered: [String]?
    let previewPng: String?
}

extension AgentSession {
    func cellFractureOperation(_ op: String, _ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        switch op {
        case "fractureMesh":
            return try runFractureMesh(a, renderer: renderer)
        case "fractureEntity":
            return try runFractureEntity(a)
        case "setCellFracture":
            return try runSetCellFracture(a)
        case "clearCellFracture":
            let name = try a.string("name")
            guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
            entity.cellFracture = nil
            try game.upsert(entity)
            return changed(game.entities[name])
        case "setForceField":
            return try runSetForceField(a)
        case "clearForceField":
            let name = try a.string("name")
            guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
            entity.forceField = nil
            try game.upsert(entity)
            return changed(game.entities[name])
        case "sampleForceField":
            return try runSampleForceField(a)
        default:
            throw Fault("Unknown operation \(op)")
        }
    }

    private func parseFractureOptions(_ a: Arguments, base: CellFractureOptions = .init()) throws -> CellFractureOptions {
        var opts = base
        if let val = a.fields["count"] {
            guard case .integer(let n) = val else { throw Fault("count must be an integer in 2...256") }
            opts.count = n
        }
        if let val = a.fields["seed"] {
            guard case .integer(let n) = val, n >= 0, n <= Int(UInt32.max) else {
                throw Fault("seed must be an integer in 0...\(UInt32.max)")
            }
            opts.seed = UInt32(n)
        }
        if a.fields["distribution"] != nil {
            let raw = try a.string("distribution")
            guard let dist = CellFractureOptions.Distribution(rawValue: raw) else {
                throw Fault("distribution must be one of " + CellFractureOptions.Distribution.allCases.map(\.rawValue).joined(separator: ", "))
            }
            opts.distribution = dist
        }
        if let val = a.fields["impact"] {
            opts.impact = val == .null ? nil : try val.vector("impact")
        }
        if let val = a.fields["clusterRadius"] {
            opts.clusterRadius = val == .null ? nil : try a.double("clusterRadius", default: 0, in: 1e-12...1e9)
        }
        if let val = a.fields["clusterRatio"] {
            opts.clusterRatio = val == .null ? nil : try a.double("clusterRatio", default: 0.65, in: 0...1)
        }
        if let val = a.fields["axis"] {
            opts.axis = val == .null ? nil : try val.vector("axis")
        }
        if let val = a.fields["sites"] {
            if val == .null {
                opts.sites = nil
            } else {
                let list: [D3] = try a.vectors("sites")
                opts.sites = list
            }
        }
        if let val = a.fields["relaxIterations"] {
            opts.relaxIterations = val == .null ? nil : try a.integer("relaxIterations", default: 0)
        }
        if let val = a.fields["margin"] {
            opts.margin = val == .null ? nil : try a.double("margin", default: 0, in: 0...0.05)
        }
        if let val = a.fields["interiorPart"] {
            opts.interiorPart = val == .null ? nil : try a.string("interiorPart")
        }
        if let val = a.fields["interiorMaterial"] {
            opts.interiorMaterial = val == .null ? nil : try a.string("interiorMaterial")
        }
        if let val = a.fields["uvScale"] {
            opts.uvScale = val == .null ? nil : try a.float("uvScale", default: 1)
        }
        if let val = a.fields["minimumVolumeRatio"] {
            opts.minimumVolumeRatio = val == .null ? nil : try a.double("minimumVolumeRatio", default: 1e-4, in: 0...0.1)
        }
        do {
            try opts.validate()
        } catch {
            throw Fault("\(error)")
        }
        return opts
    }

    private func runFractureMesh(_ a: Arguments, renderer: AgentRenderer) throws -> FractureMeshReply {
        let source = try a.string("source")
        let options = try parseFractureOptions(a)
        let registerPrefix = try a.optionalString("registerPrefix")
        let (result, registered) = try game.fractureMesh(source, options: options, registerPrefix: registerPrefix)
        var writtenPreview: String?
        if let output = try a.optionalString("previewPng") {
            let explode = try a.double("explode", default: 0.25, in: 0...3)
            let width = try a.integer("width", default: 640)
            let height = try a.integer("height", default: 640)
            guard (64...2048).contains(width), (64...2048).contains(height) else {
                throw Fault("width and height must be in 64...2048")
            }
            let backend = try a.string("backend", default: "software")
            let url = try renderFracturePreview(
                result: result,
                interiorMaterial: options.interiorMaterial,
                explode: explode,
                width: width,
                height: height,
                backend: backend,
                output: output,
                renderer: renderer
            )
            writtenPreview = url.path
        }
        return FractureMeshReply(
            source: source,
            shardCount: result.shards.count,
            sourceVolume: result.sourceVolume,
            fragmentVolume: result.fragmentVolume,
            bondCount: result.bonds.count,
            droppedSlivers: result.droppedSlivers,
            registered: registered.isEmpty ? nil : registered,
            previewPng: writtenPreview
        )
    }

    private func renderFracturePreview(
        result: CellFractureResult,
        interiorMaterial: String?,
        explode: Double,
        width: Int,
        height: Int,
        backend: String,
        output: String,
        renderer: AgentRenderer
    ) throws -> URL {
        // Compute centroid of shards for explosion direction.
        var center = D3.zero
        for shard in result.shards { center += shard.originOffset }
        if !result.shards.isEmpty { center /= Double(result.shards.count) }

        let extMat = Material(color: V3(0.56, 0.56, 0.58), roughness: 0.72)
        let intMat: Material
        if let key = interiorMaterial, let vm = game.visualMaterial(named: key) {
            intMat = Material(
                color: vm.color,
                metallic: vm.metallic,
                roughness: vm.roughness,
                emission: vm.emission * (vm.emissionStrength ?? 1)
            )
        } else {
            intMat = Material(color: V3(0.84, 0.42, 0.24), roughness: 0.65)
        }

        func shifted(_ mesh: Mesh, by delta: V3) -> Mesh {
            let verts = mesh.vertices.map { v in
                Vertex(position: v.position + delta, normal: v.normal, uv: v.uv)
            }
            return Mesh(vertices: verts, indices: mesh.indices)
        }

        var parts: [Model.Part] = []
        var lo = V3(repeating: .infinity)
        var hi = V3(repeating: -.infinity)
        for shard in result.shards {
            let dir = shard.originOffset - center
            let pos = V3(shard.originOffset + dir * explode)
            let split = try shard.splitMeshes()
            if let ext = split.exterior {
                let m = shifted(ext, by: pos)
                parts.append(Model.Part(mesh: m, material: extMat))
                let b = m.bounds
                lo = pointwiseMin(lo, b.low)
                hi = pointwiseMax(hi, b.high)
            }
            if let inner = split.interior {
                let m = shifted(inner, by: pos)
                parts.append(Model.Part(mesh: m, material: intMat))
                let b = m.bounds
                lo = pointwiseMin(lo, b.low)
                hi = pointwiseMax(hi, b.high)
            }
        }
        guard !parts.isEmpty else { throw Fault("Fracture preview has no visible geometry") }

        let backdrop = V3(0.05, 0.06, 0.08)
        let settings = try RenderSettings(width: width, height: height, exposure: 0)
        var view = InspectionView(framing: lo, hi, yaw: 0.55, pitch: -0.35, zoom: 1.0, width: width, height: height)
        view.size = max(1e-4, length(hi - lo))
        try view.validate()
        let stage = Self.previewStage(parts, view: view, look: ModelingView(), backdrop: backdrop)
        let (image, _) = try renderer.render(stage, settings: settings, backend: backend, samples: nil, bounces: 0, denoise: false)
        let url = try file(output, suffix: ".png")
        try image.png(settings: settings).write(to: url, options: .atomic)
        try onRender?(image, settings, nil)
        return url
    }

    private func runFractureEntity(_ a: Arguments) throws -> CellFractureEntityResult {
        let name = try a.string("name")
        let options = try parseFractureOptions(a)
        let prefix = try a.optionalString("prefix")
        let density: Float? = a.fields["density"] == nil || a.fields["density"] == .null ? nil : try a.float("density", default: 1000)
        let bondStrength: Double? = a.fields["bondStrength"] == nil || a.fields["bondStrength"] == .null
            ? nil : try a.double("bondStrength", default: 0, in: 0.0001...1e15)
        let bondTorque: Double? = a.fields["bondTorque"] == nil || a.fields["bondTorque"] == .null
            ? nil : try a.double("bondTorque", default: 0, in: 0.0001...1e15)
        let keepSource = try a.bool("keepSource", default: false)
        let dynamic = try a.bool("dynamic", default: true)
        return try game.fractureEntity(
            name,
            options: options,
            prefix: prefix,
            density: density,
            bondStrength: bondStrength,
            bondTorque: bondTorque,
            bondMaterial: try a.patch("bondMaterial", nil, schema: Catalog.bondMaterial),
            keepSource: keepSource,
            dynamic: dynamic
        )
    }

    private func runSetCellFracture(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
        var trigger = entity.cellFracture ?? CellFractureTrigger()
        trigger.bondMaterial = try a.fluidPatch("bondMaterial", trigger.bondMaterial, schema: Catalog.bondMaterial)
        trigger.options = try parseFractureOptions(a, base: trigger.options)
        if a.fields["threshold"] != nil {
            trigger.threshold = try a.double("threshold", default: trigger.threshold, in: 1e-12...1e15)
        }
        if let val = a.fields["density"] {
            trigger.density = val == .null ? nil : try a.float("density", default: 1000)
        }
        if let val = a.fields["bondStrength"] {
            trigger.bondStrength = val == .null ? nil : try a.double("bondStrength", default: 0, in: 0.0001...1e15)
        }
        if let val = a.fields["bondTorque"] {
            trigger.bondTorque = val == .null ? nil : try a.double("bondTorque", default: 0, in: 0.0001...1e15)
        }
        if let val = a.fields["prefix"] {
            trigger.prefix = val == .null ? nil : try a.string("prefix")
        }
        entity.cellFracture = trigger
        try game.upsert(entity)
        return changed(game.entities[name])
    }

    private func runSetForceField(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
        var field = entity.forceField ?? ForceField()
        if a.fields["kind"] != nil {
            let raw = try a.string("kind")
            guard let kind = ForceFieldKind(rawValue: raw) else {
                throw Fault("kind must be one of " + ForceFieldKind.allCases.map(\.rawValue).joined(separator: ", "))
            }
            field.kind = kind
        }
        if a.fields["strength"] != nil {
            field.strength = try a.double("strength", default: field.strength, in: -1e6...1e6)
        }
        if let val = a.fields["mode"] {
            if val == .null {
                field.mode = nil
            } else {
                let raw = try a.string("mode")
                guard let mode = ForceFieldMode(rawValue: raw) else {
                    throw Fault("mode must be one of " + ForceFieldMode.allCases.map(\.rawValue).joined(separator: ", "))
                }
                field.mode = mode
            }
        }
        if a.fields["falloff"] != nil {
            let raw = try a.string("falloff")
            guard let falloff = ForceFalloff(rawValue: raw) else {
                throw Fault("falloff must be one of " + ForceFalloff.allCases.map(\.rawValue).joined(separator: ", "))
            }
            field.falloff = falloff
        }
        if a.fields["shape"] != nil {
            let raw = try a.string("shape")
            guard let shape = ForceFieldShape(rawValue: raw) else {
                throw Fault("shape must be one of " + ForceFieldShape.allCases.map(\.rawValue).joined(separator: ", "))
            }
            field.shape = shape
        }
        if let val = a.fields["minDistance"] {
            field.minDistance = val == .null ? nil : try a.double("minDistance", default: 0.1, in: 0.001...1e6)
        }
        if let val = a.fields["maxDistance"] {
            field.maxDistance = val == .null ? nil : try a.double("maxDistance", default: 5, in: 0.001...1e6)
        }
        if let val = a.fields["noise"] {
            field.noise = val == .null ? nil : try a.float("noise", default: 0)
        }
        if let val = a.fields["noiseFrequency"] {
            field.noiseFrequency = val == .null ? nil : try a.float("noiseFrequency", default: 0.5)
        }
        if let val = a.fields["noiseSpeed"] {
            field.noiseSpeed = val == .null ? nil : try a.float("noiseSpeed", default: 1)
        }
        if let val = a.fields["inflow"] {
            field.inflow = val == .null ? nil : try a.float("inflow", default: 0)
        }
        if let val = a.fields["lift"] {
            field.lift = val == .null ? nil : try a.float("lift", default: 0)
        }
        if let val = a.fields["seed"] {
            if val == .null {
                field.seed = nil
            } else {
                guard case .integer(let n) = val, n >= 0, n <= Int(UInt32.max) else {
                    throw Fault("seed must be an integer in 0...\(UInt32.max)")
                }
                field.seed = UInt32(n)
            }
        }
        if a.fields["affectRigid"] != nil {
            field.affectRigid = try a.bool("affectRigid", default: true)
        }
        if a.fields["affectDeformable"] != nil {
            field.affectDeformable = try a.bool("affectDeformable", default: true)
        }
        if a.fields["enabled"] != nil {
            field.enabled = try a.bool("enabled", default: true)
        }
        entity.forceField = field
        try game.upsert(entity)
        return changed(game.entities[name])
    }

    private func runSampleForceField(_ a: Arguments) throws -> [ForceFieldSample] {
        let points: [D3] = try a.vectors("points")
        guard (1...1024).contains(points.count) else {
            throw Fault("points must contain 1...1024 [x,y,z] world points")
        }
        let name = try a.optionalString("name")
        let velocity: D3 = try a.vector("velocity", default: .zero)
        let mass = try a.double("mass", default: 1, in: 1e-12...1e9)
        let time: Double? = a.fields["time"] == nil || a.fields["time"] == .null
            ? nil : try a.double("time", default: 0, in: -1e12...1e12)
        return try points.map { point in
            try game.sampleForceField(at: point, velocity: velocity, mass: mass, entity: name, time: time)
        }
    }
}
