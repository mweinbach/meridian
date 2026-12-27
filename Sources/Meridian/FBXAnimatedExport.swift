import Foundation

public struct AnimatedFBXExport: Sendable {
    public let data: Data
    public let takes: [String]
    public let samples: Int
    public let seconds: Double
    public let warnings: [String]
}

public extension Game {
    /// Retain the bind geometry and export model takes by default. Supplying
    /// ticks or a sequence bakes a single evaluated performance instead.
    func exportAnimatedFBX(root: String? = nil, ticks: Int? = nil, stride: Int = 1,
                           sequence: String? = nil, clip: String? = nil) throws -> AnimatedFBXExport {
        if let root, entities[root] == nil { throw ModelingError("Unknown FBX root \(root)") }
        guard (0...216_000).contains(ticks ?? 0), (1...600).contains(stride) else {
            throw ModelingError("Use 0…216000 FBX ticks and a stride of 1…600")
        }
        let staged = ticks != nil || sequence != nil
        guard !staged || clip == nil else { throw ModelingError("Select a model take or a scene range, not both") }
        let copy = try fork()
        var end = ticks ?? 0
        if let sequence {
            guard let shot = copy.cutscenes[sequence] else { throw ModelingError("Unknown sequence \(sequence)") }
            end = min(ticks ?? (shot.duration - 1), shot.duration - 1)
            try copy.playCutscene(sequence)
        }
        guard (0...216_000).contains(end) else { throw ModelingError("FBX takes are limited to 216000 ticks") }
        let export = try FBXPerformance(copy, root: root, staged: staged)
        if staged {
            try export.sample(sequence ?? "Scene", duration: Double(end) / 60, stride: stride, staged: true)
        } else {
            let takes = export.clipDurations
            if let clip, takes[clip] == nil { throw ModelingError("Unknown FBX model take \(clip)") }
            for name in takes.keys.sorted() where clip == nil || name == clip {
                try export.sample(name, duration: takes[name]!, stride: stride, staged: false)
            }
            if takes.isEmpty {
                export.writer.warnings.insert("No model clips. Exported the rest hierarchy. Supply ticks or a sequence to sample scene motion.")
            }
        }
        return try export.finish()
    }
}

private final class FBXPerformance {
    struct Actor {
        let id: String
        let parent: String?
        let mesh: String
        let track: Int
        let model: Model?
        let channels: [(node: Int, track: Int)]
    }

    let writer = FBXWriter()
    private let game: Game
    private var actors: [Actor] = []
    private var tracks: [FBXTrack] = []
    private var shapes: [FBXShape] = []
    private var sockets: [String: [String: (model: Int, rest: GLTFAffine)]] = [:]
    private var attached = Set<String>()
    private var takes: [String] = []
    private var samples = 0, remaining = 8_388_608
    private var seconds = 0.0
    private(set) var clipDurations: [String: Double] = [:]

    init(_ game: Game, root: String?, staged: Bool) throws {
        self.game = game
        writer.warnings.insert("Polygon meshes only. Cameras, lights, audio, control rigs and simulation settings are omitted.")
        writer.warnings.insert("Visibility and material bindings are fixed at the first sample. Curves are sampled as local TRS and morph values.")
        var parents: [String: Int] = [:]
        for id in game.exportOrder(root: root) {
            try Task.checkCancellation()
            guard let world = game.presentedEntity(id), world.hidden != true else { continue }
            let parent = world.parent.flatMap { parents[$0] == nil ? nil : $0 }
            if let parent, let frame = game.presentedEntity(parent), frame.scale.min() != frame.scale.max() {
                writer.warnings.insert("A rotated child of a non-uniformly scaled parent can inherit shear in other FBX readers.")
            }
            var local = FBXFrame(world, parent: parent.flatMap { game.presentedEntity($0) })
            var owner = parent.flatMap { parents[$0] } ?? 0
            if let joint = world.joint, let parent {
                if !staged, let socket = sockets[parent]?[joint], let source = game.entities[id] {
                    // An attachment lives in the actor's rest model space.
                    // Author that offset once under the actual moving joint.
                    local = try FBXFrame(socket.rest.inverted().applied(to: Self.frame(source)))
                    owner = socket.model
                    attached.insert(id)
                } else {
                    writer.warnings.insert("\(id) follows a joint. Its evaluated transform is baked under the parent entity.")
                }
            }
            let rootModel = writer.node(id, kind: "Null", parent: owner, local: local)
            parents[id] = rootModel
            let track = tracks.count
            tracks.append(FBXTrack(model: rootModel, rest: local))
            if world.camera != nil {
                actors.append(Actor(id: id, parent: parent, mesh: world.mesh, track: track, model: nil, channels: []))
                continue
            }
            let model = game.model(world.mesh)
            if world.liquid != nil || world.basin != nil || world.cloth != nil || world.deformable != nil || world.hair != nil
                || world.fracture != nil || world.cellFracture != nil || model?.alembic != nil {
                throw ModelingError("FBX cannot represent \(id)'s simulated or cached geometry as a joint rig. Use Alembic or a snapshot.")
            }
            var channels: [(node: Int, track: Int)] = []
            if let scene = model?.scene {
                let draws = game.draws(for: world, eye: world.position)
                for take in scene.clips {
                    clipDurations[take.name] = max(clipDurations[take.name] ?? 0, Double(take.duration))
                }
                channels = try add(scene, world: world, parent: rootModel, draws: draws)
                if world.uv != nil || world.garment != nil {
                    writer.warnings.insert("\(id) uses model bind UVs and geometry. Entity UV projections and garment simulation are omitted.")
                }
            } else {
                // Rigid draws may already contain pitch, roll and scale. Ask for
                // local geometry, since their parent now carries the entire TRS.
                var flat = world
                flat.orientation = nil
                flat.yaw = 0
                flat.pitch = nil
                flat.roll = nil
                flat.scale = V3(repeating: 1)
                flat.scale /= flat.visualScale
                let parts = game.draws(for: flat, eye: world.position)
                try rigid(parts, model: model, parent: rootModel, name: id)
            }
            actors.append(Actor(id: id, parent: parent, mesh: world.mesh, track: track, model: model, channels: channels))
        }
        if staged {
            writer.warnings.insert("One sampled take replaces source clips. Control curves, constraints and material animation are not editable in the FBX.")
        }
    }

    static func frame(_ entity: Entity) -> GLTFAffine {
        let b = Basis(entity), s = entity.visualScale
        return GLTFAffine(x: V3(b.x) * s.x, y: V3(b.y) * s.y, z: V3(b.z) * s.z, t: V3(entity.position))
    }

    private func rigid(_ draws: [Draw], model: Model?, parent: Int, name: String) throws {
        var parents: [Int: (id: Int, world: GLTFAffine)] = [:]
        var containers: [Int: (id: Int, world: GLTFAffine)] = [:]
        for link in model?.staticNodes ?? [] {
            let base = parents[link.parent]
            let local = FBXFrame(link.local)
            let id = writer.node(link.name ?? "Node \(link.id)", kind: "Null", parent: base?.id ?? parent, local: local)
            let world = (base?.world ?? .identity).applied(to: link.local.transform)
            parents[link.id] = (id, world)
            for part in link.parts { containers[part] = (id, world) }
        }
        for (index, draw) in draws.enumerated() where draw.mesh.indexCount > 0 {
            let label = model.flatMap { $0.parts.indices.contains(index) ? $0.parts[index].nodeName : nil }
            let title = fbxName(label ?? "\(name)_\(index)")
            let container = containers[index]
            let mesh = writer.node(title, kind: "Mesh", parent: container?.id ?? parent)
            var vertices = draw.mesh.vertices, triangles = draw.mesh.indices
            if let world = container?.world, world != .identity {
                let inverse = try world.inverted(), normal = inverse.normals
                for i in vertices.indices {
                    vertices[i].position = inverse.point(vertices[i].position)
                    vertices[i].normal = normalized(normal.matrix.direction(vertices[i].normal))
                }
                if normal.reversed {
                    for i in stride(from: 0, to: triangles.count, by: 3) { triangles.swapAt(i + 1, i + 2) }
                }
            }
            let ids = try writer.surface(mesh, title: title, vertices: vertices, triangles: triangles, look: draw.material)
            try writer.texture(draw.material, material: ids.material)
        }
    }

    private func add(_ scene: GLTFScene, world: Entity, parent: Int, draws: [Draw]) throws -> [(node: Int, track: Int)] {
        let parts = scene.exportParts
        guard draws.count == parts.count else { throw ModelingError("FBX mesh parts changed on \(world.id). Use Alembic.") }
        let bones = Set(parts.flatMap { $0.skin?.joints ?? [] })
        let single = Set(Dictionary(grouping: parts, by: { $0.node }).filter { $0.value.count == 1 }.keys).subtracting(bones)
        var nodes: [Int: Int] = [:], channels: [(node: Int, track: Int)] = []
        var trackForNode: [Int: Int] = [:]
        for (n, p) in scene.exportNodes {
            let local = FBXFrame(scene.poses[n])
            let title = scene.nodeNames[n] ?? "Node \(n)"
            let kind = bones.contains(n) ? "LimbNode" : (single.contains(n) ? "Mesh" : "Null")
            let model = writer.node(title, kind: kind, parent: nodes[p] ?? parent, local: local)
            nodes[n] = model
            channels.append((n, tracks.count))
            trackForNode[n] = tracks.count
            tracks.append(FBXTrack(model: model, rest: local))
        }
        for link in scene.rig?.links ?? [] {
            if let name = link.name, let id = nodes[link.node] {
                sockets[world.id, default: [:]][name] = (id, link.world)
            }
        }
        let origin = Self.frame(world)
        for (i, part) in parts.enumerated() {
            try Task.checkCancellation()
            let base = part.primitive.bindData
            let title = fbxName(scene.nodeNames[part.node] ?? "\(world.id)_\(i)")
            guard let owner = nodes[part.node], let track = trackForNode[part.node] else { throw ModelingError("Inactive FBX mesh \(title)") }
            let model = single.contains(part.node) ? owner : writer.node(title, kind: "Mesh", parent: owner)
            let look = draws[i].material
            let ids = try writer.surface(model, title: title, vertices: base.vertices, triangles: base.indices,
                                         look: look, vertexNormals: base.normals)
            try writer.texture(look, material: ids.material)
            if let skin = part.skin {
                try writer.skin(skin, primitive: part.primitive, geometry: ids.geometry, model: model,
                                nodes: nodes, origin: origin, title: title)
            }
            let targets = try writer.shapes(part.primitive, geometry: ids.geometry, scene: scene, node: part.node)
            for shape in targets {
                shapes.append(FBXShape(channel: shape.channel, node: track, index: shape.index))
            }
        }
        return channels
    }

    func sample(_ name: String, duration: Double, stride: Int, staged: Bool) throws {
        guard duration.isFinite, (0...3600).contains(duration), takes.count < 256 else {
            throw ModelingError("FBX supports at most 256 one-hour takes")
        }
        var times: [Double] = []
        let ticks = duration * 60
        var tick = 0
        while Double(tick) < ticks - 0.00001 {
            times.append(Double(tick) / 60)
            tick += stride
        }
        // Clip durations arrive as Float. A terminal sub-tick may otherwise
        // round back onto the preceding exported key when read as Float.
        if let prior = times.last, Float(prior) == Float(duration) { times.removeLast() }
        times.append(duration)
        if !staged && stride == 1 {
            // Preserve imported keys between simulation ticks, including extrema at 24 fps.
            var unique = Set(times.map(Float.init))
            for actor in actors {
                actor.model?.scene?.clips.first(where: { $0.name == name })?.collectKeyTimes(into: &unique)
            }
            times = unique.sorted().map(Double.init)
        }
        let width = tracks.reduce(0) { $0 + 9 + $1.rest.weights.count }
        guard width <= remaining / times.count else { throw ModelingError("FBX exceeds 8M sampled values. Shorten the range or increase stride.") }
        remaining -= width * times.count
        var last = 0
        for time in times {
            try Task.checkCancellation()
            let now = Int((time * 60).rounded())
            if staged, now > last { game.step(ticks: now - last) }
            last = now
            for actor in actors {
                guard let world = game.presentedEntity(actor.id), world.hidden != true, world.mesh == actor.mesh else {
                    throw ModelingError("FBX \(actor.id) changes mesh or visibility at \(time)s. Split the take.")
                }
                let parent = actor.parent.flatMap { game.presentedEntity($0) }
                let sample = attached.contains(actor.id) ? tracks[actor.track].rest : FBXFrame(world, parent: parent)
                try tracks[actor.track].append(sample)
                guard let model = actor.model, let scene = model.scene else { continue }
                var local = scene.poses
                if staged {
                    if let sample = game.withDriverStage({ game.poseClock.sample(world) }) {
                        let source = world.retarget.flatMap { game.model($0.source) }
                        local = try model.pose(sample, binding: world.retarget, source: source)
                    }
                } else if let clip = scene.clips.first(where: { $0.name == name }) {
                    try clip.apply(time: Float(time), to: &local, loop: false)
                }
                for (node, track) in actor.channels { try tracks[track].append(FBXFrame(local[node])) }
            }
        }
        try writer.take(name, seconds: times, tracks: tracks, shapes: shapes)
        for i in tracks.indices { tracks[i].keys.removeAll(keepingCapacity: true) }
        takes.append(name)
        samples += times.count
        seconds += duration
    }

    func finish() throws -> AnimatedFBXExport {
        AnimatedFBXExport(data: try writer.finish(), takes: takes, samples: max(samples, 1),
                          seconds: seconds, warnings: writer.warnings.sorted())
    }
}
