import Foundation

/// The single-entity scope also describes links saved before prefab support.
public enum LibraryScope: String, Codable, Sendable, CaseIterable, Hashable {
    case entity, hierarchy, collection
}

/// Only source baselines live here. The editable values are the actual scene
/// objects. Source IDs are the join keys, even after a local Studio rename.
struct LibraryPrefab: Codable, Equatable, Sendable {
    let scope: LibraryScope
    let root: String
    var children: [String: Entity]
    var bindings: [String: String]
    var relations: LibraryRelations
}

extension AssetLink {
    /// Check cached provenance without touching any library or dependency.
    func validateIdentity(named name: String, owned: inout Set<String>) -> Bool {
        guard base.id == name, !original.isEmpty, looks.keys.allSatisfy({ $0.hasPrefix(prefix) }) else { return false }
        if let prefab {
            guard !prefab.root.isEmpty, prefab.children[prefab.root] == nil,
                  prefab.bindings.keys.allSatisfy({ !$0.isEmpty }),
                  prefab.bindings.values.allSatisfy({ !$0.isEmpty }) else { return false }
        }
        for (sourceID, member) in members {
            guard !sourceID.isEmpty, !member.isEmpty, owned.insert(member).inserted else { return false }
        }
        return true
    }

    var baselines: [String: Entity] {
        var result = prefab?.children ?? [:]
        result[prefab?.root ?? original] = base
        return result
    }

    func overrides(in entities: [String: Entity]) throws -> [String] {
        var result = [String]()
        for (key, prior) in baselines {
            guard let local = entities[prior.id] else {
                result.append(key + "/deleted")
                continue
            }
            let path = prior.id == base.id ? "" : key + "/"
            result += try LibraryMerge(prior, local).fields.map { path + $0 }
        }
        return result
    }

    /// Keep the authored baseline in the same namespace as the Studio edit.
    /// Otherwise a rename would look like a parent or constraint override.
    mutating func renamed(_ old: String, to name: String) throws {
        func renamedObject(_ input: Entity) -> Entity {
            var result = input
            if result.id == old { result.id = name }
            result.mapLibraryReferences { $0 == old ? name : $0 }
            return result
        }
        base = renamedObject(base)
        guard var group = prefab else { return }
        group.children = group.children.mapValues(renamedObject)
        group.bindings = group.bindings.mapValues { $0 == old ? name : $0 }
        let ids = Set(members.values).union(bindings.values).union([old])
        let replacements = Dictionary(uniqueKeysWithValues: ids.map { ($0, $0 == old ? name : $0) })
        let names = LibraryNames(members: replacements, bindings: [:], prefix: "")
        group.relations = try group.relations.mapped(names)
        prefab = group
    }
}

/// Select actual hierarchy edges, independently of scene or outliner order.
/// Collection visibility and nesting are separate from the transform tree.
struct LibraryGroup {
    let objects: [String: Entity]
    let root: String
    let relations: LibraryRelations

    init(_ scene: Game.Snapshot, original: String, scope: LibraryScope, preferredRoot: String?) throws {
        var byID = [String: Entity]()
        var children = [String: [String]]()
        for item in scene.entities {
            guard byID.updateValue(item, forKey: item.id) == nil else { throw SceneError.invalidSnapshot }
            if let parent = item.parent { children[parent, default: []].append(item.id) }
        }
        var collections = [SceneCollection]()
        var pending = [original]
        if scope == .collection {
            let all = scene.collections ?? []
            let names = SceneCollection.descendants(of: original, in: all).union([original])
            collections = all.filter { names.contains($0.name) }.sorted { $0.name < $1.name }
            pending = SceneCollection.effectiveEntities(of: original, in: all)
            guard !pending.isEmpty else {
                throw LibraryIssue(.missing, "Collection \(original) is missing or empty.")
            }
        }
        var selected = [String: Entity]()
        while let id = pending.popLast() {
            if selected[id] != nil { continue }
            guard let object = byID[id] else {
                throw LibraryIssue(.missing, "Library entity \(id) is missing. Relink it or make it unique.")
            }
            selected[id] = object
            if scope != .entity {
                pending += children[id] ?? []
                // Bone colliders are scene roots, not transform children.
                if let rig = scene.ragdolls?[id] { pending += rig.bones.map(\.body) }
                if let nested = scene.assetLinks?[id] { pending += nested.members.values }
            }
        }
        var checked = Set<String>()
        for start in selected.keys.sorted() where !checked.contains(start) {
            var path = Set<String>()
            var cursor: String? = start
            while let id = cursor, !checked.contains(id), let item = selected[id] {
                guard path.insert(id).inserted else {
                    throw LibraryIssue(.cycle, "Parent cycle at \(id) in \(original).")
                }
                cursor = item.parent
            }
            checked.formUnion(path)
        }
        objects = selected
        if scope != .collection {
            root = original
        } else if let preferredRoot {
            guard selected[preferredRoot] != nil else {
                throw LibraryIssue(.conflict, "Collection \(original) lost its handle \(preferredRoot). Make Unique and link the replacement collection.")
            }
            root = preferredRoot
        } else {
            // Use an existing object as the browser handle. Inserting a new
            // transform parent would invalidate independent rigid bodies.
            guard let first = selected.values.filter({ item in
                item.parent.map { selected[$0] == nil } ?? true
            }).map(\.id).min() else {
                throw LibraryIssue(.cycle, "No root in collection \(original). Check its parent links.")
            }
            root = first
        }
        relations = scope == .entity ? LibraryRelations() :
            LibraryRelations(scene, ids: Set(selected.keys), collections: collections)
    }
}

/// Resolve in one pass. Repeated string replacement could accidentally remap
/// a destination that is also a source ID (including swapped names).
struct LibraryNames {
    let members: [String: String]
    let bindings: [String: String]
    let prefix: String
    var groups: [String: String] = [:]

    func target(_ old: String) throws -> String {
        guard let result = members[old] ?? bindings[old] else {
            throw LibraryIssue(.invalid, "External reference \(old) needs an explicit binding. Include it or bind it to a scene entity.")
        }
        return result
    }

    func group(_ old: String) throws -> String {
        guard let name = groups[old] else {
            throw LibraryIssue(.invalid, "Light link \(old) is outside the selection. Link its containing collection.")
        }
        return name
    }
}

extension Entity {
    mutating func mapLibraryReferences(_ resolve: (String) throws -> String) rethrows {
        parent = try parent.map(resolve)
        if let focus = camera?.focusTarget { camera?.focusTarget = try resolve(focus) }
        if var pins = deformable?.pins {
            for i in pins.indices { pins[i].to = try pins[i].to.map(resolve) }
            deformable?.pins = pins
        }
        if var constraints = poseStack?.constraints {
            for i in constraints.indices {
                if let ref = constraints[i].target?.entity { constraints[i].target?.entity = try resolve(ref) }
                if let ref = constraints[i].pole?.entity { constraints[i].pole?.entity = try resolve(ref) }
            }
            poseStack?.constraints = constraints
        }
    }
}

/// Scene-level components owned by an assembly. These are kept separate from
/// the mesh and file digest so edits to other instances never affect this one.
struct LibraryRelations: Codable, Equatable, Sendable {
    var collections = [SceneCollection]()
    var joints = [String: DistanceJoint]()
    var bodyJoints = [String: Joint]()
    var couplings = [String: JointCoupling]()
    var ragdolls = [String: Ragdoll]()
    var drivers = [PropertyDriver]()
    var loops = [String: SceneLoop]()

    init() {}

    init(_ scene: Game.Snapshot, ids: Set<String>, collections: [SceneCollection]) {
        self.collections = collections
        func touches(_ a: String, _ b: String?) -> Bool {
            ids.contains(a) || b.map(ids.contains) == true
        }
        joints = (scene.joints ?? [:]).filter { touches($0.value.a, $0.value.b) }
        bodyJoints = (scene.bodyJoints ?? [:]).filter { touches($0.value.a, $0.value.b) }
        couplings = (scene.couplings ?? [:]).filter {
            bodyJoints[$0.value.a] != nil || bodyJoints[$0.value.b] != nil
        }
        ragdolls = (scene.ragdolls ?? [:]).filter { ids.contains($0.key) }
        let looks = Set(scene.entities.compactMap { ids.contains($0.id) ? $0.visualMaterial : nil })
            .intersection((scene.visualMaterials ?? [:]).keys)
        func selected(_ target: AnimationTarget) -> Bool {
            switch target {
            case .entity(let id): return ids.contains(id)
            case .material(let id): return looks.contains(id)
            default: return false
            }
        }
        drivers = (scene.drivers ?? []).filter {
            if case .property(let target, _, _) = $0.target { return selected(target) }
            return $0.target.entityID.map(ids.contains) == true
        }
        for (name, var loop) in scene.animations ?? [:] {
            loop.tracks = loop.tracks.filter { selected($0.target) }
            if !loop.tracks.isEmpty { loops[name] = loop }
        }
    }

    func mapped(_ names: LibraryNames, collection: String? = nil) throws -> Self {
        var result = Self()
        func key(_ old: String) -> String { names.prefix + old }
        for var item in collections {
            if collection != nil {
                item.parent = item.name == collection ? nil : (try item.parent.map(names.group))
                item.name = try names.group(item.name)
            }
            item.entities = try item.entities.map(names.target).sorted()
            result.collections.append(item)
        }
        for (name, var joint) in joints {
            joint.a = try names.target(joint.a)
            joint.b = try joint.b.map(names.target)
            result.joints[key(name)] = joint
        }
        for (name, var joint) in bodyJoints {
            joint.a = try names.target(joint.a)
            joint.b = try joint.b.map(names.target)
            result.bodyJoints[key(name)] = joint
        }
        for (name, var coupling) in couplings {
            guard bodyJoints[coupling.a] != nil, bodyJoints[coupling.b] != nil else {
                throw LibraryIssue(.invalid, "Include both joints of coupling \(name) in the prefab.")
            }
            coupling.a = key(coupling.a)
            coupling.b = key(coupling.b)
            result.couplings[key(name)] = coupling
        }
        for (actor, var rig) in ragdolls {
            for i in rig.bones.indices {
                rig.bones[i].body = try names.target(rig.bones[i].body)
                rig.bones[i].link = rig.bones[i].link.map(key)
            }
            result.ragdolls[try names.target(actor)] = rig
        }
        for (name, var loop) in loops {
            for i in loop.tracks.indices {
                loop.tracks[i].target = try names.animationTarget(loop.tracks[i].target)
            }
            result.loops[key(name)] = loop
        }
        for var driver in drivers {
            driver.name = key(driver.name)
            switch driver.target {
            case .property(let target, let path, let channel):
                driver.target = .property(target: try names.animationTarget(target), path: path, channel: channel)
            case .shapeKey(let entity, let shape):
                driver.target = .shapeKey(entity: try names.target(entity), shapeKey: shape)
            case .joint(let entity, let joint, let channel):
                driver.target = .joint(entity: try names.target(entity), joint: joint, channel: channel)
            }
            for i in driver.variables.indices {
                var variable = driver.variables[i]
                variable.entity = try variable.entity.map(names.target)
                variable.target = try variable.target.map(names.animationTarget)
                if let a = variable.a?.entity { variable.a?.entity = try names.target(a) }
                if let b = variable.b?.entity { variable.b?.entity = try names.target(b) }
                driver.variables[i] = variable
            }
            result.drivers.append(driver)
        }
        return result
    }

    /// Replace only records actually owned by this link. Name collisions and
    /// local structural edits must not be overwritten during a refresh.
    func replace(_ prior: Self, in scene: inout Game.Snapshot) throws {
        func merge<T: Equatable>(_ local: [String: T]?, _ old: [String: T], _ new: [String: T]) throws -> [String: T]? {
            var result = local ?? [:]
            for key in Set(old.keys).union(new.keys).sorted() {
                guard result[key] == old[key] else {
                    throw LibraryIssue(.conflict, "Local constraint or collection \(key) differs from the saved instance. Make Unique to keep it.")
                }
                result[key] = new[key]
            }
            return result.isEmpty ? nil : result
        }
        func named<T>(_ list: [T]?, _ key: KeyPath<T, String>) throws -> [String: T] {
            var result = [String: T]()
            for item in list ?? [] {
                guard result.updateValue(item, forKey: item[keyPath: key]) == nil else { throw SceneError.invalidSnapshot }
            }
            return result
        }
        scene.animations = try merge(scene.animations, prior.loops, loops)
        scene.joints = try merge(scene.joints, prior.joints, joints)
        scene.bodyJoints = try merge(scene.bodyJoints, prior.bodyJoints, bodyJoints)
        scene.couplings = try merge(scene.couplings, prior.couplings, couplings)
        scene.ragdolls = try merge(scene.ragdolls, prior.ragdolls, ragdolls)
        if !prior.collections.isEmpty || !collections.isEmpty {
            let groups = try merge(named(scene.collections, \.name), named(prior.collections, \.name), named(collections, \.name))
            scene.collections = groups?.values.sorted { $0.name < $1.name }
        }
        if !prior.drivers.isEmpty || !drivers.isEmpty {
            let old = try named(prior.drivers, \.name)
            let values = try merge(named(scene.drivers, \.name), old, named(drivers, \.name))
            let unrelated = (scene.drivers ?? []).filter { old[$0.name] == nil }
            scene.drivers = values == nil ? nil : unrelated + drivers
        }
    }
}

private extension LibraryNames {
    func animationTarget(_ old: AnimationTarget) throws -> AnimationTarget {
        switch old {
        case .entity(let id): return .entity(try target(id))
        case .material(let name): return .material(prefix + name)
        default: throw LibraryIssue(.invalid, "A prefab driver cannot read a scene camera, light or environment.")
        }
    }
}
