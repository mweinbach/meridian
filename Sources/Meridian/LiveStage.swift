import Foundation

/// What a game shows in place of what its scene says while something is
/// being modeled: live meshes standing in for entities' own, and how a
/// modeling view draws an entity. None of it is saved with the scene, and
/// none of it registers geometry, so a change makes no detail level,
/// collider or sound.
struct ModelingStage {
    var meshes: [String: [Int: Mesh]] = [:]
    var displays: [String: ModelingDisplay] = [:]
    var poses: [String: [Int: LivePose]] = [:]
    var looks: [String: [Int: PaintedLook]] = [:]
}

/// Maps an entity part shows in place of its material's while it is
/// painted: the maps of a paint document as they are, usually snapshots of
/// `LiveTexture`s. The maps carry everything, so the entity's colour,
/// metallic and roughness are not applied.
public struct PaintedLook: Sendable {
    public var color, normal, orm, emission: Texture2D
    /// One map shown alone, unlit, in place of the others: a single channel
    /// of a document. It goes through the view's tone mapping like any emission.
    public var flat: Texture2D?

    public init(color: Texture2D, normal: Texture2D, orm: Texture2D, emission: Texture2D, flat: Texture2D? = nil) {
        self.color = color
        self.normal = normal
        self.orm = orm
        self.emission = emission
        self.flat = flat
    }
}

/// A live mesh turned and scaled the way a tilted entity bakes its mesh,
/// kept up with its source a page at a time. A draw has a turn about the
/// vertical only, so pitch and roll go into the vertices; doing that again
/// for every vertex on every dab would cost what the pages save.
struct LivePose {
    private let source: LiveMesh.Identity
    private let identity = LiveMesh.Identity()
    let scale: V3
    let pitch, roll: Float
    private var points = [[Vertex]]()
    private var boxes = [LiveBox]()
    private var seen = [UInt64]()
    private var settledSource: Mesh?
    private var settled: Mesh?
    private var last: (source: Mesh, posed: Mesh)?

    init(_ snapshot: LiveSnapshot, scale: V3, pitch: Float, roll: Float) {
        source = snapshot.identity
        self.scale = scale
        self.pitch = pitch
        self.roll = roll
    }

    func matches(_ snapshot: LiveSnapshot, scale: V3, pitch: Float, roll: Float) -> Bool {
        source === snapshot.identity && self.scale == scale && self.pitch == pitch && self.roll == roll
    }

    /// The posed surface of `mesh`, which must be a snapshot of the live
    /// mesh this pose was made for. Only pages whose version changed since
    /// the last call are turned again.
    mutating func posed(_ mesh: Mesh) -> Mesh {
        if let last, last.source === mesh { return last.posed }
        let snapshot = mesh.live!
        let cx = cosf(pitch), sx = sinf(pitch), cz = cosf(roll), sz = sinf(roll)
        func rotate(_ p: V3) -> V3 {
            let x = p.x * cz - p.y * sz, y = p.x * sz + p.y * cz
            return V3(x, y * cx - p.z * sx, y * sx + p.z * cx)
        }
        let scale = scale, inverse = 1 / scale
        if points.count > snapshot.points.count {
            points.removeLast(points.count - snapshot.points.count)
            boxes.removeLast(boxes.count - snapshot.points.count)
            seen.removeLast(seen.count - snapshot.points.count)
        }
        for i in snapshot.points.indices {
            if i < seen.count, seen[i] == snapshot.versions[i] { continue }
            let page = snapshot.points[i].map { vertex -> Vertex in
                var result = vertex
                result.position = rotate(vertex.position * scale)
                result.normal = normalized(rotate(vertex.normal * inverse))
                return result
            }
            if i < points.count {
                points[i] = page
                boxes[i] = LiveBox(page)
                seen[i] = snapshot.versions[i]
            } else {
                points.append(page)
                boxes.append(LiveBox(page))
                seen.append(snapshot.versions[i])
            }
        }
        // Slow preparation keeps to the mesh the last stroke left, posed once.
        let rest = mesh.settled
        if settledSource !== rest {
            settledSource = rest
            settled = rest.applyingTransform(scale: scale, pitch: pitch, roll: roll)
        }
        // A page is turned the same way every time, so the source's version of it names the result too.
        let result = Mesh(live: LiveSnapshot(identity: identity, points: points, versions: seen, boxes: boxes,
                                             vertexCount: snapshot.vertexCount, tints: snapshot.tints,
                                             tintVersions: snapshot.tintVersions, faces: snapshot.faces,
                                             settled: settled),
                          topology: mesh.topology)
        last = (mesh, result)
        return result
    }
}

extension Game {
    /// Shows `mesh` in place of the geometry of one part of an entity, or
    /// its own geometry again with nil. Meant for a `LiveMesh` under a
    /// brush: pass `live.mesh` after each change. Nothing is registered and
    /// nothing is prepared from it, and the scene on disk is not touched.
    public func present(_ mesh: Mesh?, for entity: String, part: Int = 0) {
        modelingStage.meshes[entity, default: [:]][part] = mesh
        if modelingStage.meshes[entity]?.isEmpty == true { modelingStage.meshes[entity] = nil }
        if mesh?.live == nil { modelingStage.poses[entity]?[part] = nil }
    }

    /// Shows painted maps in place of the material of one part of an
    /// entity, or its own material again with nil. Like `present`, nothing
    /// is registered or saved.
    public func present(look: PaintedLook?, for entity: String, part: Int = 0) {
        modelingStage.looks[entity, default: [:]][part] = look
        if modelingStage.looks[entity]?.isEmpty == true { modelingStage.looks[entity] = nil }
    }

    /// Shows the given live meshes for one entity, keeping existing `LivePose`
    /// caches for parts still present and clearing any part omitted.
    public func present(_ meshes: [Int: Mesh], for entity: String) {
        if var existing = modelingStage.meshes[entity] {
            for part in existing.keys where meshes[part] == nil {
                existing[part] = nil
                modelingStage.poses[entity]?[part] = nil
            }
            for (part, mesh) in meshes {
                existing[part] = mesh
                if mesh.live == nil { modelingStage.poses[entity]?[part] = nil }
            }
            modelingStage.meshes[entity] = existing.isEmpty ? nil : existing
        } else if !meshes.isEmpty {
            modelingStage.meshes[entity] = meshes
        }
        if modelingStage.poses[entity]?.isEmpty == true { modelingStage.poses[entity] = nil }
    }

    /// Shows every part of an entity with its own material again.
    public func removeLooks(from entity: String) { modelingStage.looks[entity] = nil }

    /// The entities shown with painted maps now, in the order of their names.
    public var paintedEntities: [String] { modelingStage.looks.keys.sorted() }

    /// Draws an entity as a modeling view does, with its brush rings and
    /// symmetry planes given in the entity's own space, or as the scene
    /// does again with nil.
    public func display(_ display: ModelingDisplay?, for entity: String) {
        modelingStage.displays[entity] = display
    }

    /// How a modeling view draws an entity now, if one does.
    public func modelingDisplay(for entity: String) -> ModelingDisplay? { modelingStage.displays[entity] }

    /// The entities a modeling view draws now, in the order of their names.
    public var modelingDisplayed: [String] { modelingStage.displays.keys.sorted() }

    /// Shows every entity as the scene says again.
    public func clearModelingStage() { modelingStage = ModelingStage() }

    func stagedMesh(_ mesh: Mesh, for entity: Entity, part: Int) -> Mesh {
        modelingStage.meshes[entity.id]?[part] ?? mesh
    }

    /// The material of an entity part, or the painted look shown in its place.
    func stagedMaterial(_ material: Material, for entity: Entity, part: Int) -> Material {
        guard let look = modelingStage.looks[entity.id]?[part] else { return material }
        var result = material
        result.emissionLight = false
        result.emission = V3(repeating: 1)
        if let flat = look.flat {
            result.color = .zero
            result.metallic = 0
            result.roughness = 1
            (result.albedo, result.normalMap, result.orm, result.emissionMap) = (nil, nil, nil, flat)
        } else {
            result.color = V3(repeating: 1)
            result.metallic = 1
            result.roughness = 1
            (result.albedo, result.normalMap, result.orm, result.emissionMap) = (look.color, look.normal, look.orm, look.emission)
        }
        return result
    }

    /// A draw of an entity that is not tilted, with what a modeling view adds.
    func staged(_ draw: Draw, for entity: Entity) -> Draw {
        guard let display = modelingStage.displays[entity.id] else { return draw }
        var draw = draw
        draw.display = display
        return draw
    }

    /// A draw whose mesh has the entity's scale, pitch and roll in its
    /// vertices: the rings and planes of a modeling view go the same way.
    func staged(_ draw: Draw, for entity: Entity, scale: V3, pitch: Float, roll: Float) -> Draw {
        guard let display = modelingStage.displays[entity.id] else { return draw }
        let cx = cosf(pitch), sx = sinf(pitch), cz = cosf(roll), sz = sinf(roll)
        func rotate(_ p: V3) -> V3 {
            let x = p.x * cz - p.y * sz, y = p.x * sz + p.y * cz
            return V3(x, y * cx - p.z * sx, y * sx + p.z * cx)
        }
        var draw = draw
        var mapped = display.mapped(point: { rotate($0 * scale) }, direction: { rotate($0 / scale) },
                                    along: { rotate($0 * scale) })
        let inv = V3(scale.x == 0 ? 1 : 1 / scale.x, scale.y == 0 ? 1 : 1 / scale.y, scale.z == 0 ? 1 : 1 / scale.z)
        mapped.inverseBasis = (rotate(V3(inv.x, 0, 0)), rotate(V3(0, inv.y, 0)), rotate(V3(0, 0, inv.z)))
        draw.display = mapped
        return draw
    }

    /// The posed surface of a live mesh on a tilted entity, kept up a page
    /// at a time. Nil for anything else, which the usual bake handles.
    func livePose(_ mesh: Mesh, for entity: Entity, part: Int, scale: V3, pitch: Float, roll: Float) -> Mesh? {
        guard let snapshot = mesh.live, entity.uv == nil,
              (scale.x < 0) == ((scale.y < 0) != (scale.z < 0)) else { return nil }
        var pose = modelingStage.poses[entity.id]?[part]
        if pose?.matches(snapshot, scale: scale, pitch: pitch, roll: roll) != true {
            pose = LivePose(snapshot, scale: scale, pitch: pitch, roll: roll)
        }
        let result = pose!.posed(mesh)
        modelingStage.poses[entity.id, default: [:]][part] = pose
        return result
    }
}
