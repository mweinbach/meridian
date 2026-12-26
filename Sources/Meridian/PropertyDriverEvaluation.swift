import Foundation

/// Per-joint local offset channels written by `DriverTarget.joint` drivers for one frame.
/// Kept in `PoseSample` sorted by `joint` name so the pose cache stays exact and deterministic.
struct DriverJointSample: Hashable, Sendable {
    var joint: String
    var rotX: Double?
    var rotY: Double?
    var rotZ: Double?
    var posX: Double?
    var posY: Double?
    var posZ: Double?

    mutating func set(_ channel: DriverJointChannel, to value: Double) {
        let clean = value == 0 ? 0 : value
        switch channel {
        case .rotX: rotX = clean
        case .rotY: rotY = clean
        case .rotZ: rotZ = clean
        case .posX: posX = clean
        case .posY: posY = clean
        case .posZ: posZ = clean
        }
    }
}

extension GLTFScene {
    /// Apply active joint-driver local offset channels after layers and joint keys,
    /// before reaches and pose constraints. Channels left `nil` keep the pose below.
    func apply(_ driverJoints: [DriverJointSample], to local: inout [GLTFPose]) {
        guard !driverJoints.isEmpty, let rig else { return }
        for item in driverJoints {
            guard let idx = rig.byName[item.joint] else { continue }
            let node = rig.links[idx].node
            let rest = poses[node]
            guard rest.matrix == nil else { continue }
            if local[node].matrix != nil { local[node].setLocal(local[node].transform) }
            if item.rotX != nil || item.rotY != nil || item.rotZ != nil {
                let off = (TrackRotation(rest.rotation).conjugate * TrackRotation(local[node].rotation)).normalized
                let q = Quaternion(x: off.x, y: off.y, z: off.z, w: off.w).normalized ?? .identity
                let euler = q.euler
                let pitch = item.rotX ?? euler.pitch
                let yaw = item.rotY ?? euler.yaw
                let roll = item.rotZ ?? euler.roll
                let nextQ = Quaternion(pitch: pitch, yaw: yaw, roll: roll).normalized ?? .identity
                let nextTR = TrackRotation(w: nextQ.w, x: nextQ.x, y: nextQ.y, z: nextQ.z)
                local[node].rotation = (TrackRotation(rest.rotation) * nextTR).normalized.gltf
            }
            if item.posX != nil || item.posY != nil || item.posZ != nil {
                var off = local[node].translation - rest.translation
                if let x = item.posX { off.x = Float(x) }
                if let y = item.posY { off.y = Float(y) }
                if let z = item.posZ { off.z = Float(z) }
                local[node].translation = rest.translation + off
            }
        }
    }
}

/// Transient, per-frame driver output overlays applied during presentation.
/// Held on single-writer `Game` while presenting a scene or evaluating drivers.
final class DriverStage {
    var entities: [String: Entity] = [:]
    var joints: [String: [String: DriverJointSample]] = [:]
    var materials: [String: VisualMaterial]?
    var environment: SceneEnvironment?
    var camera: Camera?
    var evaluations: [String: DriverEvaluation] = [:]
}

/// Canonical target channel key used for duplicate rejection and dependency edges.
enum DriverChannelKey: Hashable, Sendable {
    case property(AnimationTarget, String, Int)
    case shapeKey(String, String)
    case joint(String, String, DriverJointChannel)

    static func canonical(_ target: DriverTarget) -> Self {
        switch target {
        case .property(let animTarget, let path, let channel):
            if case .entity(let id) = animTarget, let key = AnimationRegistry.shapeKeyName(path), (channel ?? 0) == 0 {
                return .shapeKey(id, key)
            }
            return .property(animTarget, path, channel ?? 0)
        case .shapeKey(let entity, let key):
            return .shapeKey(entity, key)
        case .joint(let entity, let joint, let channel):
            return .joint(entity, joint, channel)
        }
    }

    /// Other canonical keys that write the same underlying field (e.g. `rotation[0]` and `yaw`).
    var overlappingKeys: [Self] {
        guard case .property(let target, let path, let ch) = self else { return [] }
        switch path {
        case "rotation":
            let scalar = ["yaw", "pitch", "roll"]
            guard ch >= 0 && ch < 3 else { return [] }
            return [.property(target, scalar[ch], 0)]
        case "yaw":
            var list: [Self] = [.property(target, "rotation", 0)]
            if target == .camera { list.append(contentsOf: (0..<3).map { .property(target, "aim", $0) }) }
            return list
        case "pitch":
            var list: [Self] = [.property(target, "rotation", 1)]
            if target == .camera { list.append(contentsOf: (0..<3).map { .property(target, "aim", $0) }) }
            return list
        case "roll":
            return [.property(target, "rotation", 2)]
        case "aim" where target == .camera:
            return [.property(target, "yaw", 0), .property(target, "pitch", 0)]
        default:
            return []
        }
    }
}

enum CompiledDriverTarget: Sendable {
    case entityProperty(id: String, access: PropertyAccess<Entity>, channel: Int, isTransform: Bool)
    case entityShapeKey(id: String, name: String)
    case entityJoint(id: String, joint: String, channel: DriverJointChannel)
    case lightProperty(index: Int, access: PropertyAccess<PointLight>, channel: Int)
    case environmentProperty(access: PropertyAccess<SceneEnvironment>, channel: Int)
    case cameraProperty(access: PropertyAccess<Camera>, channel: Int, isTransform: Bool)
    case materialProperty(name: String, access: PropertyAccess<VisualMaterial>, channel: Int)
}

enum CompiledDriverVariable: Sendable {
    case entityProperty(id: String, access: PropertyAccess<Entity>, channel: Int)
    case entityShapeKey(id: String, name: String, defaultValue: Double)
    case lightProperty(index: Int, access: PropertyAccess<PointLight>, channel: Int)
    case environmentProperty(access: PropertyAccess<SceneEnvironment>, channel: Int)
    case cameraProperty(access: PropertyAccess<Camera>, channel: Int)
    case materialProperty(name: String, access: PropertyAccess<VisualMaterial>, channel: Int)
    case jointAngle(entity: String, joint: String, axis: DriverJointAxis)
    case distance(a: PoseTarget, b: PoseTarget)
    case angleBetween(a: PoseTarget, b: PoseTarget, axisA: D3, axisB: D3, orientation: Bool)
}

struct CompiledDriver: Sendable {
    let driver: PropertyDriver
    let target: CompiledDriverTarget
    let variables: [CompiledDriverVariable]
    let variableNames: [String]
    let expression: PropertyDriverExpression?
    /// Maps each index in `expression.variableNames` to its slot in `variables`.
    let slotRemap: [Int]?
    let writesTransform: Bool
    let writesJoint: Bool
}

struct DriverPlan: Sendable {
    static let empty = DriverPlan(ordered: [], touchesEntities: false, touchesMaterials: false,
                                  touchesEnvironment: false, touchesCamera: false, movedEntities: [])
    let ordered: [CompiledDriver]
    let touchesEntities: Bool
    let touchesMaterials: Bool
    let touchesEnvironment: Bool
    let touchesCamera: Bool
    let movedEntities: Set<String>

    private static let cameraTransformPaths: Set<String> = ["position", "yaw", "pitch", "roll", "aim"]

    static func build(_ drivers: [PropertyDriver], entities: [String: Entity], assets: Assets,
                      lights: Int, cutscenes: [String: Cutscene]) throws -> DriverPlan {
        guard !drivers.isEmpty else { return .empty }
        guard drivers.count <= PropertyDriver.maximumPerScene else {
            throw TrackError("At most \(PropertyDriver.maximumPerScene) property drivers per scene")
        }

        var seenNames = Set<String>()
        var writers: [DriverChannelKey: String] = [:]
        var activeCompiled: [String: CompiledDriver] = [:]
        var activeTargets: [String: DriverChannelKey] = [:]
        var entityPosWriters: [String: [String]] = [:]
        var entityRotWriters: [String: [String]] = [:]
        var entityScaleWriters: [String: [String]] = [:]
        var jointRotWriters: [String: [String: [String]]] = [:]
        var jointPosWriters: [String: [String: [String]]] = [:]
        var cameraPosWriters: [String] = []
        var cameraRotWriters: [String] = []

        func entityAllTransformWriters(_ id: String) -> [String] {
            (entityPosWriters[id] ?? []) + (entityRotWriters[id] ?? []) + (entityScaleWriters[id] ?? [])
        }

        for driver in drivers {
            let trimmed = driver.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, driver.name.count <= PropertyDriver.maximumNameLength else {
                throw TrackError("Property driver name must be non-blank and 1...\(PropertyDriver.maximumNameLength) characters")
            }
            guard seenNames.insert(driver.name).inserted else {
                throw TrackError("Duplicate property driver name '\(driver.name)'")
            }
            let compiled = try compile(driver, entities: entities, assets: assets, lights: lights)
            let key = DriverChannelKey.canonical(driver.target)
            if let existing = writers[key] {
                throw TrackError("Driver '\(driver.name)' targets \(driver.target.label), which is already driven by '\(existing)'")
            }
            for overlap in key.overlappingKeys {
                if let existing = writers[overlap] {
                    throw TrackError("Driver '\(driver.name)' targets \(driver.target.label), which overlaps driver '\(existing)'")
                }
            }
            writers[key] = driver.name

            guard driver.isEnabled else { continue }
            activeCompiled[driver.name] = compiled
            activeTargets[driver.name] = key
            switch compiled.target {
            case .entityProperty(let id, let access, _, true):
                switch access.property.path {
                case "position": entityPosWriters[id, default: []].append(driver.name)
                case "scale": entityScaleWriters[id, default: []].append(driver.name)
                default: entityRotWriters[id, default: []].append(driver.name)
                }
            case .cameraProperty(let access, _, true):
                if access.property.path == "position" {
                    cameraPosWriters.append(driver.name)
                } else {
                    cameraRotWriters.append(driver.name)
                }
            case .entityJoint(let id, let joint, let channel):
                if channel.isRotation {
                    jointRotWriters[id, default: [:]][joint, default: []].append(driver.name)
                } else {
                    jointPosWriters[id, default: [:]][joint, default: []].append(driver.name)
                }
            default:
                break
            }
        }

        let activeNames = activeCompiled.keys.sorted()
        guard !activeNames.isEmpty else { return .empty }

        // Only active writers participate in execution-order edges and cycle detection.
        var activeWriters: [DriverChannelKey: String] = [:]
        for (name, key) in activeTargets { activeWriters[key] = name }

        func ancestorsAndSelf(_ id: String) -> [String] {
            var result: [String] = []
            var cursor: String? = id
            var depth = 0
            while let current = cursor, depth < 64 {
                result.append(current)
                cursor = entities[current]?.parent
                depth += 1
            }
            return result
        }

        func constraintTargetEntities(of id: String) -> (entities: Set<String>, usesCamera: Bool) {
            var ids = Set<String>()
            var usesCamera = false
            func scan(_ stack: PoseStack?) {
                for c in stack?.constraints ?? [] {
                    for t in c.targets {
                        if let e = t.entity { ids.insert(e) }
                        if t.camera == true { usesCamera = true }
                    }
                }
            }
            scan(entities[id]?.poseStack)
            for shot in cutscenes.values { scan(shot.poses?[id]) }
            return (ids, usesCamera)
        }

        var edges: [String: Set<String>] = [:]
        var inDegree: [String: Int] = [:]
        for name in activeNames { inDegree[name] = 0 }

        func addEdge(from provider: String, to consumer: String) {
            if edges[provider, default: []].insert(consumer).inserted {
                inDegree[consumer, default: 0] += 1
            }
        }

        func jointAncestorsAndSelf(_ entityID: String, joint: String) -> [String] {
            guard let mesh = entities[entityID]?.mesh, let rig = assets.models[mesh]?.scene?.rig,
                  var i = rig.byName[joint] else { return [joint] }
            var result: [String] = []
            while i >= 0 {
                if let name = rig.links[i].name { result.append(name) }
                i = rig.links[i].parent
            }
            return result
        }

        func addJointSubtreeWriters(_ entityID: String, joint: String, rotationOnly: Bool, to consumer: String) {
            for anc in jointAncestorsAndSelf(entityID, joint: joint) {
                for w in jointRotWriters[entityID]?[anc] ?? [] { addEdge(from: w, to: consumer) }
                if !rotationOnly {
                    for w in jointPosWriters[entityID]?[anc] ?? [] { addEdge(from: w, to: consumer) }
                }
            }
        }

        func constraintTargetDependencies(of id: String, to consumer: String) {
            func scan(_ stack: PoseStack?) {
                for c in stack?.constraints ?? [] {
                    for t in c.targets {
                        if let e = t.entity {
                            for anc in ancestorsAndSelf(e) {
                                for w in entityAllTransformWriters(anc) { addEdge(from: w, to: consumer) }
                            }
                            if let tj = t.joint {
                                addJointSubtreeWriters(e, joint: tj, rotationOnly: false, to: consumer)
                            }
                        } else if t.camera != true, let tj = t.joint {
                            addJointSubtreeWriters(id, joint: tj, rotationOnly: false, to: consumer)
                        }
                        if t.camera == true {
                            for w in cameraPosWriters { addEdge(from: w, to: consumer) }
                            for w in cameraRotWriters { addEdge(from: w, to: consumer) }
                        }
                    }
                }
            }
            scan(entities[id]?.poseStack)
            for shot in cutscenes.values { scan(shot.poses?[id]) }
        }

        func addSpatialDependencies(_ target: PoseTarget, to consumer: String, rotationOnly: Bool) {
            if target.camera == true {
                if !rotationOnly {
                    for w in cameraPosWriters { addEdge(from: w, to: consumer) }
                    if target.offset != nil {
                        for w in cameraRotWriters { addEdge(from: w, to: consumer) }
                    }
                } else {
                    for w in cameraRotWriters { addEdge(from: w, to: consumer) }
                }
                return
            }
            guard let id = target.entity else { return }
            if let joint = target.joint {
                addJointSubtreeWriters(id, joint: joint, rotationOnly: rotationOnly, to: consumer)
            }
            let chain = ancestorsAndSelf(id)
            for (depth, anc) in chain.enumerated() {
                if rotationOnly {
                    for w in entityRotWriters[anc] ?? [] { addEdge(from: w, to: consumer) }
                } else if depth == 0 {
                    for w in entityPosWriters[anc] ?? [] { addEdge(from: w, to: consumer) }
                    if target.offset != nil || target.joint != nil {
                        for w in entityRotWriters[anc] ?? [] { addEdge(from: w, to: consumer) }
                    }
                    if target.joint != nil {
                        for w in entityScaleWriters[anc] ?? [] { addEdge(from: w, to: consumer) }
                    }
                } else {
                    // Any ancestor's position, rotation or scale moves this descendant's world point.
                    for w in entityAllTransformWriters(anc) { addEdge(from: w, to: consumer) }
                }
                if let attachedJoint = entities[anc]?.joint, let parentID = entities[anc]?.parent {
                    addJointSubtreeWriters(parentID, joint: attachedJoint, rotationOnly: rotationOnly, to: consumer)
                }
                let deps = constraintTargetEntities(of: anc)
                for other in deps.entities {
                    for otherAnc in ancestorsAndSelf(other) {
                        for w in entityAllTransformWriters(otherAnc) { addEdge(from: w, to: consumer) }
                    }
                }
                if deps.usesCamera {
                    for w in cameraPosWriters { addEdge(from: w, to: consumer) }
                    for w in cameraRotWriters { addEdge(from: w, to: consumer) }
                }
                constraintTargetDependencies(of: anc, to: consumer)
            }
        }

        for name in activeNames {
            let compiled = activeCompiled[name]!
            for variable in compiled.driver.variables {
                switch variable.kind {
                case .property:
                    guard let animTarget = variable.target, let path = variable.path else { continue }
                    let key = DriverChannelKey.canonical(.property(target: animTarget, path: path, channel: variable.channel))
                    if let w = activeWriters[key] { addEdge(from: w, to: name) }
                    for overlap in key.overlappingKeys {
                        if let w = activeWriters[overlap] { addEdge(from: w, to: name) }
                    }
                case .shapeKey:
                    guard let entity = variable.entity, let shapeKey = variable.shapeKey else { continue }
                    let key = DriverChannelKey.shapeKey(entity, shapeKey)
                    if let w = activeWriters[key] { addEdge(from: w, to: name) }
                case .jointAngle:
                    guard let entity = variable.entity, let joint = variable.joint else { continue }
                    let axis = variable.axis ?? .angle
                    let channels: [DriverJointChannel] = switch axis {
                    case .x, .pitch: [.rotX]
                    case .y, .yaw: [.rotY]
                    case .z, .roll: [.rotZ]
                    case .angle: [.rotX, .rotY, .rotZ]
                    }
                    for ch in channels {
                        if let w = activeWriters[.joint(entity, joint, ch)] { addEdge(from: w, to: name) }
                    }
                    let isConstrained: Bool = {
                        func affects(_ stack: PoseStack?) -> Bool {
                            guard let rig = entities[entity].flatMap({ assets.models[$0.mesh]?.scene?.rig }) else { return false }
                            for c in stack?.constraints ?? [] {
                                if c.joint == joint { return true }
                                if c.kind == .limitRotation, (c.limits ?? []).contains(where: { $0.joint == joint }) { return true }
                                if c.kind == .chain, let tip = c.joint, let root = c.root,
                                   let ti = rig.byName[tip], let ri = rig.byName[root] {
                                    var cur = ti
                                    while cur >= 0 {
                                        if rig.links[cur].name == joint { return true }
                                        if cur == ri { break }
                                        cur = rig.links[cur].parent
                                    }
                                }
                                if c.kind == .splineIK, let tip = c.joint, let ti = rig.byName[tip],
                                   let chain = PoseConstraint.ancestorChain(rig: rig, tip: ti, length: c.chainLength ?? 1) {
                                    if chain.contains(where: { rig.links[$0].name == joint }) { return true }
                                }
                            }
                            return false
                        }
                        if affects(entities[entity]?.poseStack) { return true }
                        return cutscenes.values.contains { affects($0.poses?[entity]) }
                    }()
                    if isConstrained {
                        addJointSubtreeWriters(entity, joint: joint, rotationOnly: false, to: name)
                    }
                    constraintTargetDependencies(of: entity, to: name)
                case .distance:
                    if let a = variable.a { addSpatialDependencies(a, to: name, rotationOnly: false) }
                    if let b = variable.b { addSpatialDependencies(b, to: name, rotationOnly: false) }
                case .angleBetween:
                    if let a = variable.a { addSpatialDependencies(a, to: name, rotationOnly: true) }
                    if let b = variable.b { addSpatialDependencies(b, to: name, rotationOnly: true) }
                }
            }
        }

        // Kahn's algorithm with deterministic lexicographic tie-breaking by driver name.
        var ready = activeNames.filter { inDegree[$0] == 0 }
        var orderedNames: [String] = []
        orderedNames.reserveCapacity(activeNames.count)
        while !ready.isEmpty {
            let current = ready.removeFirst()
            orderedNames.append(current)
            guard let nexts = edges[current] else { continue }
            for next in nexts.sorted() {
                let remaining = (inDegree[next] ?? 0) - 1
                inDegree[next] = remaining
                if remaining == 0 {
                    // Insert keeping `ready` sorted lexicographically.
                    var lo = 0, hi = ready.count
                    while lo < hi {
                        let mid = (lo + hi) / 2
                        if ready[mid] < next { lo = mid + 1 } else { hi = mid }
                    }
                    ready.insert(next, at: lo)
                }
            }
        }

        if orderedNames.count < activeNames.count {
            let remaining = Set(activeNames).subtracting(orderedNames)
            let cycle = findCycle(in: remaining, edges: edges)
            throw TrackError("Property driver cycle: \(cycle.joined(separator: " -> "))")
        }

        var ordered: [CompiledDriver] = []
        ordered.reserveCapacity(orderedNames.count)
        var touchesEntities = false
        var touchesMaterials = false
        var touchesEnvironment = false
        var touchesCamera = false
        var movedEntities = Set<String>()
        for name in orderedNames {
            let c = activeCompiled[name]!
            ordered.append(c)
            switch c.target {
            case .entityProperty(let id, _, _, let isTransform):
                touchesEntities = true
                if isTransform { movedEntities.insert(id) }
            case .entityShapeKey, .entityJoint:
                touchesEntities = true
            case .lightProperty, .environmentProperty:
                touchesEnvironment = true
            case .cameraProperty:
                touchesCamera = true
            case .materialProperty:
                touchesMaterials = true
            }
        }
        return DriverPlan(ordered: ordered, touchesEntities: touchesEntities, touchesMaterials: touchesMaterials,
                          touchesEnvironment: touchesEnvironment, touchesCamera: touchesCamera, movedEntities: movedEntities)
    }

    private static func findCycle(in nodes: Set<String>, edges: [String: Set<String>]) -> [String] {
        var state: [String: UInt8] = [:] // 1 = visiting, 2 = done
        var stack: [String] = []
        var stackIndex: [String: Int] = [:]

        func dfs(_ u: String) -> [String]? {
            state[u] = 1
            stackIndex[u] = stack.count
            stack.append(u)
            for v in (edges[u] ?? []).sorted() where nodes.contains(v) {
                if state[v] == 1, let start = stackIndex[v] {
                    return Array(stack[start...]) + [v]
                }
                if state[v] == nil, let found = dfs(v) { return found }
            }
            stack.removeLast()
            stackIndex.removeValue(forKey: u)
            state[u] = 2
            return nil
        }

        for node in nodes.sorted() where state[node] == nil {
            if let found = dfs(node) { return found }
        }
        let sorted = nodes.sorted()
        return sorted + (sorted.first.map { [$0] } ?? [])
    }

    private static func validateAnimTarget(_ target: AnimationTarget, path: String, channel: Int?,
                                           entities: [String: Entity], assets: Assets, lights: Int,
                                           context: String) throws -> (AnimatableProperty, Int) {
        switch target {
        case .entity(let id):
            guard let entity = entities[id] else {
                throw TrackError("\(context): no entity named '\(id)'")
            }
            if path.hasPrefix("light."), entity.light == nil {
                throw TrackError("\(context): '\(path)' needs a light on \(id)")
            }
            if path.hasPrefix("light.cone."), entity.light?.cone == nil {
                throw TrackError("\(context): '\(path)' needs a spot cone on \(id)")
            }
            if path.hasPrefix("audio."), entity.audio == nil {
                throw TrackError("\(context): '\(path)' needs an audio emitter on \(id)")
            }
            if path.hasPrefix("forceField."), entity.forceField == nil {
                throw TrackError("\(context): '\(path)' needs a force field on \(id)")
            }
            if path.hasPrefix("areaLight."), entity.areaLight == nil {
                throw TrackError("\(context): '\(path)' needs an area light on \(id)")
            }
            if path.hasPrefix("camera."), let problem = CameraRig.trackProblem(path, on: entity) {
                throw TrackError("\(context): \(problem)")
            }
            if let key = AnimationRegistry.shapeKeyName(path) {
                guard assets.models[entity.mesh]?.shapeKeyNames.contains(key) == true else {
                    throw TrackError("\(context): entity '\(id)' model '\(entity.mesh)' has no shape key '\(key)'")
                }
            }
        case .light(let index):
            guard index >= 0 && index < lights else {
                throw TrackError("\(context): light index \(index) is out of range (environment has \(lights) light\(lights == 1 ? "" : "s"))")
            }
        case .camera, .environment:
            break
        case .material(let name):
            guard assets.materials[name] != nil else {
                throw TrackError("\(context): no library material named '\(name)'")
            }
        }
        guard path != AnimationRegistry.kinematic.path else {
            throw TrackError("\(context): \(path) needs a timeline toggle, not a property driver")
        }
        guard let property = AnimationRegistry.property(path, on: target) else {
            let known = AnimationRegistry.properties(for: target).map(\.path).joined(separator: ", ")
            throw TrackError("\(context): unknown property '\(path)' on \(target). Animatable: \(known)")
        }
        let ch = channel ?? 0
        guard ch >= 0 && ch < property.kind.channels else {
            throw TrackError("\(context): channel \(ch) is out of range for '\(path)' (0..<\(property.kind.channels))")
        }
        return (property, ch)
    }

    private static func validatePoseTarget(_ t: PoseTarget, entities: [String: Entity], assets: Assets,
                                           context: String) throws {
        guard t.offset?.inWorld != false else { throw TrackError("\(context): target offset is out of range") }
        if let turn = t.turn {
            guard turn.count == 3 && turn.allSatisfy({ $0.isFinite && abs($0) <= 1000 }) else {
                throw TrackError("\(context): target turn must be 3 finite radians within ±1000")
            }
        }
        if t.camera == true {
            guard t.entity == nil && t.joint == nil else {
                throw TrackError("\(context): camera target cannot also name an entity or joint")
            }
        } else if let id = t.entity {
            guard let entity = entities[id] else {
                throw TrackError("\(context): no entity named '\(id)'")
            }
            if let joint = t.joint, assets.models[entity.mesh]?.jointNames.contains(joint) != true {
                throw TrackError("\(context): entity '\(id)' has no joint '\(joint)'")
            }
        } else if t.joint != nil {
            throw TrackError("\(context): joint target must also name an entity")
        }
    }

    private static func compile(_ driver: PropertyDriver, entities: [String: Entity],
                                assets: Assets, lights: Int) throws -> CompiledDriver {
        let what = "Driver '\(driver.name)'"
        guard (1...PropertyDriver.maximumVariables).contains(driver.variables.count) else {
            throw TrackError("\(what): variables must have 1...\(PropertyDriver.maximumVariables) entries")
        }
        guard driver.expression != nil || driver.curve != nil else {
            throw TrackError("\(what): must specify at least one of expression or curve")
        }
        if let lo = driver.clampMin {
            guard lo.isFinite else { throw TrackError("\(what): clampMin must be finite") }
        }
        if let hi = driver.clampMax {
            guard hi.isFinite else { throw TrackError("\(what): clampMax must be finite") }
        }
        if let lo = driver.clampMin, let hi = driver.clampMax, lo > hi {
            throw TrackError("\(what): clampMin (\(lo)) must be ≤ clampMax (\(hi))")
        }
        if let curve = driver.curve, let problem = curve.problem {
            throw TrackError("\(what): curve \(problem)")
        }

        // Compile target.
        let compiledTarget: CompiledDriverTarget
        let writesTransform: Bool
        var writesJoint = false
        switch driver.target {
        case .shapeKey(let entityID, let key):
            guard let entity = entities[entityID] else {
                throw TrackError("\(what) target: no entity named '\(entityID)'")
            }
            guard assets.models[entity.mesh]?.shapeKeyNames.contains(key) == true else {
                throw TrackError("\(what) target: entity '\(entityID)' model '\(entity.mesh)' has no shape key '\(key)'")
            }
            compiledTarget = .entityShapeKey(id: entityID, name: key)
            writesTransform = false
        case .joint(let entityID, let joint, let channel):
            guard let entity = entities[entityID] else {
                throw TrackError("\(what) target: no entity named '\(entityID)'")
            }
            guard let scene = assets.models[entity.mesh]?.scene, let rig = scene.rig else {
                throw TrackError("\(what) target: entity '\(entityID)' has no bound skeleton")
            }
            guard let idx = rig.byName[joint] else {
                throw TrackError("\(what) target: entity '\(entityID)' has no joint '\(joint)'")
            }
            guard scene.poses[rig.links[idx].node].matrix == nil else {
                throw TrackError("\(what) target: joint '\(joint)' on '\(entityID)' uses a fixed matrix")
            }
            compiledTarget = .entityJoint(id: entityID, joint: joint, channel: channel)
            writesTransform = false
            writesJoint = true
        case .property(let animTarget, let path, let channel):
            let (_, ch) = try validateAnimTarget(animTarget, path: path, channel: channel,
                                                 entities: entities, assets: assets, lights: lights,
                                                 context: "\(what) target")
            switch animTarget {
            case .entity(let id):
                if let key = AnimationRegistry.shapeKeyName(path) {
                    compiledTarget = .entityShapeKey(id: id, name: key)
                    writesTransform = false
                } else {
                    let isTransform = AnimationRegistry.transformPaths.contains(path)
                    compiledTarget = .entityProperty(id: id, access: AnimationRegistry.entityAccess(path)!,
                                                     channel: ch, isTransform: isTransform)
                    writesTransform = isTransform
                }
            case .light(let i):
                compiledTarget = .lightProperty(index: i, access: AnimationRegistry.lightPaths[path]!, channel: ch)
                writesTransform = false
            case .environment:
                compiledTarget = .environmentProperty(access: AnimationRegistry.environmentPaths[path]!, channel: ch)
                writesTransform = false
            case .camera:
                let isTransform = cameraTransformPaths.contains(path)
                compiledTarget = .cameraProperty(access: AnimationRegistry.cameraPaths[path]!,
                                                 channel: ch, isTransform: isTransform)
                writesTransform = isTransform
            case .material(let name):
                compiledTarget = .materialProperty(name: name, access: AnimationRegistry.materialPaths[path]!, channel: ch)
                writesTransform = false
            }
        }

        // Compile variables.
        var varNames: [String] = []
        var varSlot: [String: Int] = [:]
        var compiledVars: [CompiledDriverVariable] = []
        varNames.reserveCapacity(driver.variables.count)
        compiledVars.reserveCapacity(driver.variables.count)
        for (i, v) in driver.variables.enumerated() {
            let vctx = "\(what) variable '\(v.name)'"
            guard DriverVariable.isValidIdentifier(v.name) else {
                throw TrackError("\(vctx): variable name must match [a-zA-Z_][a-zA-Z0-9_]*")
            }
            guard !PropertyDriverExpression.isReserved(v.name) else {
                throw TrackError("\(vctx): variable name collides with a built-in constant or function")
            }
            guard varSlot.updateValue(i, forKey: v.name) == nil else {
                throw TrackError("\(what): duplicate variable name '\(v.name)'")
            }
            varNames.append(v.name)
            func forbid(_ present: Bool, _ field: String) throws {
                if present { throw TrackError("\(vctx): field '\(field)' is not allowed for \(v.kind.rawValue) variables") }
            }
            switch v.kind {
            case .property:
                try forbid(v.entity != nil, "entity")
                try forbid(v.shapeKey != nil, "shapeKey")
                try forbid(v.joint != nil, "joint")
                try forbid(v.axis != nil, "axis")
                try forbid(v.a != nil, "a")
                try forbid(v.b != nil, "b")
                try forbid(v.axisA != nil, "axisA")
                try forbid(v.axisB != nil, "axisB")
                try forbid(v.orientation != nil, "orientation")
                guard let animTarget = v.target, let path = v.path else {
                    throw TrackError("\(vctx): property variable requires target and path")
                }
                let (_, ch) = try validateAnimTarget(animTarget, path: path, channel: v.channel,
                                                     entities: entities, assets: assets, lights: lights, context: vctx)
                switch animTarget {
                case .entity(let id):
                    if let key = AnimationRegistry.shapeKeyName(path) {
                        let rest = defaultShapeKeyValue(key, on: entities[id]!, assets: assets)
                        compiledVars.append(.entityShapeKey(id: id, name: key, defaultValue: rest))
                    } else {
                        compiledVars.append(.entityProperty(id: id, access: AnimationRegistry.entityAccess(path)!, channel: ch))
                    }
                case .light(let idx):
                    compiledVars.append(.lightProperty(index: idx, access: AnimationRegistry.lightPaths[path]!, channel: ch))
                case .environment:
                    compiledVars.append(.environmentProperty(access: AnimationRegistry.environmentPaths[path]!, channel: ch))
                case .camera:
                    compiledVars.append(.cameraProperty(access: AnimationRegistry.cameraPaths[path]!, channel: ch))
                case .material(let name):
                    compiledVars.append(.materialProperty(name: name, access: AnimationRegistry.materialPaths[path]!, channel: ch))
                }
            case .shapeKey:
                try forbid(v.target != nil, "target")
                try forbid(v.path != nil, "path")
                try forbid(v.channel != nil, "channel")
                try forbid(v.joint != nil, "joint")
                try forbid(v.axis != nil, "axis")
                try forbid(v.a != nil, "a")
                try forbid(v.b != nil, "b")
                try forbid(v.axisA != nil, "axisA")
                try forbid(v.axisB != nil, "axisB")
                try forbid(v.orientation != nil, "orientation")
                guard let id = v.entity, let key = v.shapeKey else {
                    throw TrackError("\(vctx): shapeKey variable requires entity and shapeKey")
                }
                guard let entity = entities[id] else { throw TrackError("\(vctx): no entity named '\(id)'") }
                guard assets.models[entity.mesh]?.shapeKeyNames.contains(key) == true else {
                    throw TrackError("\(vctx): entity '\(id)' model '\(entity.mesh)' has no shape key '\(key)'")
                }
                let rest = defaultShapeKeyValue(key, on: entity, assets: assets)
                compiledVars.append(.entityShapeKey(id: id, name: key, defaultValue: rest))
            case .jointAngle:
                try forbid(v.target != nil, "target")
                try forbid(v.path != nil, "path")
                try forbid(v.channel != nil, "channel")
                try forbid(v.shapeKey != nil, "shapeKey")
                try forbid(v.a != nil, "a")
                try forbid(v.b != nil, "b")
                try forbid(v.axisA != nil, "axisA")
                try forbid(v.axisB != nil, "axisB")
                try forbid(v.orientation != nil, "orientation")
                guard let id = v.entity, let joint = v.joint else {
                    throw TrackError("\(vctx): jointAngle variable requires entity and joint")
                }
                guard let entity = entities[id] else { throw TrackError("\(vctx): no entity named '\(id)'") }
                guard assets.models[entity.mesh]?.jointNames.contains(joint) == true else {
                    throw TrackError("\(vctx): entity '\(id)' has no joint '\(joint)'")
                }
                compiledVars.append(.jointAngle(entity: id, joint: joint, axis: v.axis ?? .angle))
            case .distance:
                try forbid(v.target != nil, "target")
                try forbid(v.path != nil, "path")
                try forbid(v.channel != nil, "channel")
                try forbid(v.entity != nil, "entity")
                try forbid(v.shapeKey != nil, "shapeKey")
                try forbid(v.joint != nil, "joint")
                try forbid(v.axis != nil, "axis")
                try forbid(v.axisA != nil, "axisA")
                try forbid(v.axisB != nil, "axisB")
                try forbid(v.orientation != nil, "orientation")
                guard let a = v.a, let b = v.b else {
                    throw TrackError("\(vctx): distance variable requires a and b targets")
                }
                try validatePoseTarget(a, entities: entities, assets: assets, context: "\(vctx).a")
                try validatePoseTarget(b, entities: entities, assets: assets, context: "\(vctx).b")
                compiledVars.append(.distance(a: a, b: b))
            case .angleBetween:
                try forbid(v.target != nil, "target")
                try forbid(v.path != nil, "path")
                try forbid(v.channel != nil, "channel")
                try forbid(v.entity != nil, "entity")
                try forbid(v.shapeKey != nil, "shapeKey")
                try forbid(v.joint != nil, "joint")
                try forbid(v.axis != nil, "axis")
                guard let a = v.a, let b = v.b else {
                    throw TrackError("\(vctx): angleBetween variable requires a and b targets")
                }
                try validatePoseTarget(a, entities: entities, assets: assets, context: "\(vctx).a")
                try validatePoseTarget(b, entities: entities, assets: assets, context: "\(vctx).b")
                let orient = v.orientation == true
                if orient && (v.axisA != nil || v.axisB != nil) {
                    throw TrackError("\(vctx): axisA and axisB cannot be set when orientation is true")
                }
                func unitAxis(_ raw: V3?, _ field: String) throws -> D3 {
                    let vec = raw ?? V3(0, 0, 1)
                    guard vec.x.isFinite && vec.y.isFinite && vec.z.isFinite && length(vec) > 1e-6 else {
                        throw TrackError("\(vctx): \(field) must be finite and nonzero")
                    }
                    let d = D3(vec)
                    return d / (d * d).sum().squareRoot()
                }
                let axA = try unitAxis(v.axisA, "axisA")
                let axB = try unitAxis(v.axisB, "axisB")
                compiledVars.append(.angleBetween(a: a, b: b, axisA: axA, axisB: axB, orientation: orient))
            }
        }

        // Compile expression or verify single variable for curve-only drivers.
        let compiledExpr: PropertyDriverExpression?
        let slotRemap: [Int]?
        if let source = driver.expression {
            let parsed = try PropertyDriverExpression.parse(source)
            for ref in parsed.variableNames where varSlot[ref] == nil {
                throw TrackError("\(what): expression references undeclared variable '\(ref)'")
            }
            compiledExpr = parsed
            slotRemap = parsed.variableNames.map { varSlot[$0]! }
        } else {
            guard driver.variables.count == 1 else {
                throw TrackError("\(what): a curve-only driver (without expression) must have exactly 1 variable")
            }
            compiledExpr = nil
            slotRemap = nil
        }

        return CompiledDriver(driver: driver, target: compiledTarget, variables: compiledVars,
                              variableNames: varNames, expression: compiledExpr, slotRemap: slotRemap,
                              writesTransform: writesTransform, writesJoint: writesJoint)
    }

    private static func defaultShapeKeyValue(_ name: String, on entity: Entity, assets: Assets) -> Double {
        if let v = assets.rigging.bindings[entity.mesh]?.keys?.first(where: { $0.name == name })?.value {
            return Double(v)
        }
        return 0
    }
}

extension Game {
    var hasActiveDrivers: Bool { !driverPlan.ordered.isEmpty }

    func rebuildDriverPlan() {
        guard let drivers, !drivers.isEmpty else {
            driverPlan = .empty
            return
        }
        driverPlan = (try? DriverPlan.build(drivers, entities: entities, assets: assets,
                                            lights: environment.lights.count, cutscenes: cutscenes)) ?? .empty
    }

    func validateDrivers(_ list: [PropertyDriver], entities: [String: Entity], assets: Assets,
                         lights: Int, cutscenes: [String: Cutscene]) throws -> DriverPlan {
        try DriverPlan.build(list, entities: entities, assets: assets, lights: lights, cutscenes: cutscenes)
    }

    /// Validate a candidate driver against the current scene without mutating state.
    public func validateDriver(_ driver: PropertyDriver) throws {
        var next = drivers ?? []
        if let i = next.firstIndex(where: { $0.name == driver.name }) {
            next[i] = driver
        } else {
            next.append(driver)
        }
        _ = try validateDrivers(next, entities: entities, assets: assets,
                                lights: environment.lights.count, cutscenes: cutscenes)
    }

    /// Create or replace a property driver by name. Validates syntax, targets,
    /// variables, duplicates, overlaps and cycles atomically before committing.
    public func setDriver(_ driver: PropertyDriver) throws {
        var next = drivers ?? []
        if let i = next.firstIndex(where: { $0.name == driver.name }) {
            next[i] = driver
        } else {
            next.append(driver)
        }
        next.sort { $0.name < $1.name }
        let plan = try validateDrivers(next, entities: entities, assets: assets,
                                       lights: environment.lights.count, cutscenes: cutscenes)
        let movedChanged = plan.movedEntities != driverPlan.movedEntities
        drivers = next
        driverPlan = plan
        clearPoseCache()
        if movedChanged { invalidateOcean() }
    }

    /// Remove a property driver by name. Throws if no driver has that name.
    public func removeDriver(_ name: String) throws {
        guard var next = drivers, let i = next.firstIndex(where: { $0.name == name }) else {
            throw TrackError("No property driver named '\(name)'")
        }
        next.remove(at: i)
        let plan = try validateDrivers(next, entities: entities, assets: assets,
                                       lights: environment.lights.count, cutscenes: cutscenes)
        let movedChanged = plan.movedEntities != driverPlan.movedEntities
        drivers = next.isEmpty ? nil : next
        driverPlan = plan
        clearPoseCache()
        if movedChanged { invalidateOcean() }
    }

    /// Names of active drivers in their deterministic topological evaluation order.
    public func driverEvaluationOrder() -> [String] {
        driverPlan.ordered.map(\.driver.name)
    }

    /// Pure inspection: evaluate all (or named) drivers at the current state or
    /// an optional `sequence` and `tick`, returning variable readings and output
    /// values without mutating the scene. Results are ordered by driver name.
    public func evaluateDrivers(names: [String]? = nil, sequence: String? = nil,
                                tick: Int? = nil) throws -> [DriverEvaluation] {
        let all = drivers ?? []
        let filter: Set<String>?
        if let names {
            let known = Set(all.map(\.name))
            for n in names where !known.contains(n) {
                throw TrackError("No property driver named '\(n)'")
            }
            filter = Set(names)
        } else {
            filter = nil
        }
        guard !all.isEmpty else { return [] }
        let clock: PoseClock
        if sequence != nil || tick != nil {
            clock = try evaluationClock(sequence: sequence, tick: tick)
        } else {
            clock = poseClock
        }
        let savedStage = driverStage
        let stage = computeDriverStage(clock: clock, recordEvaluations: true)
        driverStage = savedStage
        var result: [DriverEvaluation] = []
        result.reserveCapacity(filter?.count ?? all.count)
        for driver in all.sorted(by: { $0.name < $1.name }) {
            if let filter, !filter.contains(driver.name) { continue }
            if let eval = stage.evaluations[driver.name] {
                result.append(eval)
            } else {
                result.append(DriverEvaluation(name: driver.name, enabled: false, target: driver.target,
                                               variables: [:], value: 0))
            }
        }
        return result
    }

    func withDriverStage<R>(_ body: () -> R) -> R {
        guard driverStage == nil, !evaluatingDrivers, hasActiveDrivers else { return body() }
        let stage = computeDriverStage(clock: poseClock, recordEvaluations: false)
        driverStage = stage
        defer { driverStage = nil }
        return body()
    }

    func computeDriverStage(clock: PoseClock, recordEvaluations: Bool) -> DriverStage {
        let stage = DriverStage()
        guard !driverPlan.ordered.isEmpty else { return stage }
        let prevEvaluating = evaluatingDrivers
        let prevStage = driverStage
        evaluatingDrivers = true
        driverStage = stage
        defer {
            evaluatingDrivers = prevEvaluating
            driverStage = prevStage
        }

        var baseEntities: [String: Entity] = [:]
        var anyCachedFollow = false
        var baseEnvironment: SceneEnvironment?
        var baseMaterials: [String: VisualMaterial]?
        var baseCamera: Camera?
        var poseCache: [String: (scene: GLTFScene, local: [GLTFPose])] = [:]
        let hasGlobalPlacement = clock.avatar != nil || !clock.loops.isEmpty || clock.shot != nil
        let customClock = clock.shot != nil && clock.playback != playback
        let evalTime = Double(clock.worldTick) + clock.fraction

        func getEntity(_ id: String) -> Entity? {
            if let driven = stage.entities[id] { return driven }
            if let cached = baseEntities[id] { return cached }
            guard var source = entities[id] else { return nil }
            let hasFollow = source.poseStack?.follows.isEmpty == false
            if hasGlobalPlacement || hasFollow {
                clock.place(&source)
                if hasFollow { anyCachedFollow = true }
            }
            baseEntities[id] = source
            return source
        }

        func getEnvironment() -> SceneEnvironment {
            if let driven = stage.environment { return driven }
            if let cached = baseEnvironment { return cached }
            var env: SceneEnvironment
            if customClock, let shot = clock.shot, let pb = clock.playback {
                env = environment
                if let cycle = env.cycle, cycle.duration > 0, !cycle.keys.isEmpty {
                    env = env.applying(cycle.keys.segment(at: clock.worldTick % cycle.duration, loop: cycle.duration))
                }
                for loop in orderedLoops { loop.tracks.apply(to: &env, at: loop.time(at: evalTime)) }
                let st = Double(pb.tick) + clock.fraction
                if let keys = shot.sky { env = env.applying(clock.fraction == 0 ? keys.segment(at: pb.tick) : keys.segment(at: st)) }
                shot.tracks?.apply(to: &env, at: st)
            } else {
                env = authoredEnvironment
            }
            baseEnvironment = env
            return env
        }

        func getMaterials() -> [String: VisualMaterial] {
            if let driven = stage.materials { return driven }
            if let cached = baseMaterials { return cached }
            var lib = assets.materials
            if customClock, let shot = clock.shot, let pb = clock.playback {
                for loop in orderedLoops where loop.tracks.animatesMaterials {
                    loop.tracks.apply(to: &lib, at: loop.time(at: evalTime))
                }
                shot.tracks?.apply(to: &lib, at: Double(pb.tick) + clock.fraction)
            } else if !lib.isEmpty {
                for loop in orderedLoops where loop.tracks.animatesMaterials {
                    loop.tracks.apply(to: &lib, at: loop.time(at: evalTime))
                }
                if let shotTracks = activeCutscene?.tracks, let t = playback?.tick {
                    shotTracks.apply(to: &lib, at: Double(t) + clock.fraction)
                }
            }
            baseMaterials = lib
            return lib
        }

        func getCamera() -> Camera {
            if let driven = stage.camera { return driven }
            if let cached = baseCamera { return cached }
            let cam: Camera
            if customClock, let shot = clock.shot, let pb = clock.playback {
                cam = sequenceCamera(shot, at: pb.tick, pinned: pb.shot, fraction: clock.fraction)
            } else {
                cam = viewCamera
            }
            baseCamera = cam
            return cam
        }

        func getPose(_ id: String) -> (scene: GLTFScene, local: [GLTFPose])? {
            if let cached = poseCache[id] { return cached }
            guard let source = entities[id], let model = assets.models[source.mesh], let scene = model.scene else { return nil }
            let resolved: Entity
            if source.parent == nil {
                resolved = getEntity(id) ?? source
            } else {
                resolved = source.resolved(in: entities, models: assets.models, clock: clock) ?? source
            }
            let local: [GLTFPose]
            if let sample = clock.sample(resolved) {
                let binding = resolved.retarget
                let from = binding.flatMap { assets.models[$0.source] }
                local = (try? model.pose(sample, binding: binding, source: from)) ?? scene.poses
            } else {
                local = scene.poses
            }
            let entry = (scene, local)
            poseCache[id] = entry
            return entry
        }

        func resolveWorld(_ target: PoseTarget) -> ConstraintTransform {
            let offset = target.offset ?? .zero
            if target.camera == true {
                let cam = getCamera()
                let rot = Quaternion(pitch: Double(cam.pitch), yaw: Double(cam.yaw), roll: Double(cam.roll ?? 0)).normalized ?? .identity
                return ConstraintTransform(translation: cam.position + rot.rotate(offset),
                                           quaternion: (rot * target.quaternion).normalized ?? rot)
            }
            guard let id = target.entity, let source = entities[id] else {
                return ConstraintTransform(translation: offset, quaternion: target.quaternion)
            }
            let entity: Entity
            if source.parent == nil {
                entity = getEntity(id) ?? source
            } else {
                entity = source.resolved(in: entities, models: assets.models, clock: clock) ?? source
            }
            var pos = entity.position
            var rot = entity.rotation
            var scale = D3(entity.scale)
            if let joint = target.joint, let (scene, local) = getPose(id),
               let rig = scene.rig, let idx = rig.byName[joint] {
                let frames = PoseFrames(rig, local: local)
                let parts = frames.frames[idx].decomposed
                let scaledT = D3(parts.translation) * D3(entity.scale)
                pos = entity.position + rot.rotate(scaledT)
                let jRot = Quaternion(x: Double(parts.rotation.x), y: Double(parts.rotation.y),
                                      z: Double(parts.rotation.z), w: Double(parts.rotation.w)).normalized ?? .identity
                rot = (rot * jRot).normalized ?? rot
                scale = D3(Double(parts.scale.x * entity.scale.x),
                           Double(parts.scale.y * entity.scale.y),
                           Double(parts.scale.z * entity.scale.z))
            }
            return ConstraintTransform(translation: pos + rot.rotate(offset),
                                       quaternion: (rot * target.quaternion).normalized ?? rot,
                                       scale: scale)
        }

        var slots = [Double](repeating: 0, count: PropertyDriver.maximumVariables)
        let shapeLimit = Double(ShapeKey.valueLimit)

        for entry in driverPlan.ordered {
            let count = entry.variables.count
            for i in 0..<count {
                let raw: Double
                switch entry.variables[i] {
                case .entityProperty(let id, let access, let ch):
                    raw = getEntity(id).flatMap(access.read)?[ch] ?? 0
                case .entityShapeKey(let id, let name, _):
                    if let e = getEntity(id) {
                        if let v = e.shapeKeys?[name] { raw = Double(v) }
                        else { raw = Double(assets.rigging.bindings[e.mesh]?.keys?.first(where: { $0.name == name })?.value ?? 0) }
                    } else { raw = 0 }
                case .lightProperty(let idx, let access, let ch):
                    let env = getEnvironment()
                    raw = env.lights.indices.contains(idx) ? (access.read(env.lights[idx])?[ch] ?? 0) : 0
                case .environmentProperty(let access, let ch):
                    raw = access.read(getEnvironment())?[ch] ?? 0
                case .cameraProperty(let access, let ch):
                    raw = access.read(getCamera())?[ch] ?? 0
                case .materialProperty(let name, let access, let ch):
                    raw = getMaterials()[name].flatMap(access.read)?[ch] ?? 0
                case .jointAngle(let id, let joint, let axis):
                    if let (scene, local) = getPose(id), let rig = scene.rig, let idx = rig.byName[joint] {
                        let node = rig.links[idx].node
                        let rest = scene.poses[node]
                        var posed = local[node]
                        if posed.matrix != nil && rest.matrix == nil { posed.setLocal(posed.transform) }
                        let off = (TrackRotation(rest.rotation).conjugate * TrackRotation(posed.rotation)).normalized
                        if axis == .angle {
                            raw = off.angle
                        } else {
                            let q = Quaternion(x: off.x, y: off.y, z: off.z, w: off.w).normalized ?? .identity
                            let euler = q.euler
                            switch axis {
                            case .yaw, .y: raw = euler.yaw
                            case .pitch, .x: raw = euler.pitch
                            case .roll, .z: raw = euler.roll
                            case .angle: raw = off.angle
                            }
                        }
                    } else {
                        raw = 0
                    }
                case .distance(let a, let b):
                    let wa = resolveWorld(a).translation
                    let wb = resolveWorld(b).translation
                    let d = wb - wa
                    raw = (d * d).sum().squareRoot()
                case .angleBetween(let a, let b, let axA, let axB, let orientation):
                    let ra = resolveWorld(a).quaternion
                    let rb = resolveWorld(b).quaternion
                    if orientation {
                        let ta = TrackRotation(w: ra.w, x: ra.x, y: ra.y, z: ra.z).normalized
                        let tb = TrackRotation(w: rb.w, x: rb.x, y: rb.y, z: rb.z).normalized
                        raw = ta.angle(to: tb)
                    } else {
                        let va = ra.rotate(axA)
                        let vb = rb.rotate(axB)
                        let dotVal = Swift.min(1.0, Swift.max(-1.0, (va * vb).sum()))
                        raw = Foundation.acos(dotVal)
                    }
                }
                slots[i] = raw.isFinite ? (raw == 0 ? 0 : raw) : 0
            }

            var value: Double
            if let expr = entry.expression {
                value = expr.evaluate(slots: slots, remap: entry.slotRemap)
            } else {
                value = slots[0]
            }
            if let curve = entry.driver.curve {
                value = curve.value(at: value)
            }
            if let lo = entry.driver.clampMin { value = Swift.max(lo, value) }
            if let hi = entry.driver.clampMax { value = Swift.min(hi, value) }
            if !value.isFinite { value = 0 }
            if value == 0 { value = 0 }

            let appliedValue: Double
            switch entry.target {
            case .entityProperty(let id, let access, let ch, _):
                guard var entity = getEntity(id) else { continue }
                var vals = access.read(entity) ?? Array(repeating: 0, count: access.property.kind.channels)
                let clamped = Swift.min(access.property.maximum, Swift.max(access.property.minimum, value))
                vals[ch] = clamped
                access.apply(vals, to: &entity)
                stage.entities[id] = entity
                appliedValue = clamped
            case .entityShapeKey(let id, let name):
                guard var entity = getEntity(id) else { continue }
                let clamped = Swift.min(shapeLimit, Swift.max(-shapeLimit, value))
                var keys = entity.shapeKeys ?? [:]
                keys[name] = Float(clamped)
                entity.shapeKeys = keys
                stage.entities[id] = entity
                appliedValue = clamped
            case .entityJoint(let id, let joint, let channel):
                guard entities[id] != nil else { continue }
                let range = channel.valueRange
                let clamped = Swift.min(range.upperBound, Swift.max(range.lowerBound, value))
                var byJoint = stage.joints[id] ?? [:]
                var sample = byJoint[joint] ?? DriverJointSample(joint: joint)
                sample.set(channel, to: clamped)
                byJoint[joint] = sample
                stage.joints[id] = byJoint
                appliedValue = clamped == 0 ? 0 : clamped
            case .lightProperty(let idx, let access, let ch):
                var env = getEnvironment()
                guard env.lights.indices.contains(idx) else { continue }
                var vals = access.read(env.lights[idx]) ?? Array(repeating: 0, count: access.property.kind.channels)
                let clamped = Swift.min(access.property.maximum, Swift.max(access.property.minimum, value))
                vals[ch] = clamped
                access.apply(vals, to: &env.lights[idx])
                stage.environment = env
                appliedValue = clamped
            case .environmentProperty(let access, let ch):
                var env = getEnvironment()
                var vals = access.read(env) ?? Array(repeating: 0, count: access.property.kind.channels)
                let clamped = Swift.min(access.property.maximum, Swift.max(access.property.minimum, value))
                vals[ch] = clamped
                access.apply(vals, to: &env)
                stage.environment = env
                appliedValue = clamped
            case .cameraProperty(let access, let ch, _):
                var cam = getCamera()
                var vals = access.read(cam) ?? Array(repeating: 0, count: access.property.kind.channels)
                let clamped = Swift.min(access.property.maximum, Swift.max(access.property.minimum, value))
                vals[ch] = clamped
                access.apply(vals, to: &cam)
                stage.camera = cam
                appliedValue = clamped
            case .materialProperty(let name, let access, let ch):
                var lib = getMaterials()
                guard var mat = lib[name] else { continue }
                var vals = access.read(mat) ?? Array(repeating: 0, count: access.property.kind.channels)
                let clamped = Swift.min(access.property.maximum, Swift.max(access.property.minimum, value))
                vals[ch] = clamped
                access.apply(vals, to: &mat)
                lib[name] = mat
                stage.materials = lib
                appliedValue = clamped
            }

            if entry.writesTransform || entry.writesJoint {
                if !poseCache.isEmpty { poseCache.removeAll(keepingCapacity: true) }
                if anyCachedFollow {
                    baseEntities = baseEntities.filter { $0.value.poseStack?.follows.isEmpty != false }
                    anyCachedFollow = false
                }
            }

            if recordEvaluations {
                var readings: [String: Double] = [:]
                readings.reserveCapacity(count)
                for i in 0..<count { readings[entry.variableNames[i]] = slots[i] }
                stage.evaluations[entry.driver.name] = DriverEvaluation(
                    name: entry.driver.name, enabled: true, target: entry.driver.target,
                    variables: readings, value: appliedValue)
            }
        }
        return stage
    }

    // MARK: Reference maintenance

    func driversReference(anyOf ids: Set<String>) -> Bool {
        drivers?.contains { $0.references(anyOf: ids) } == true
    }

    func renameDriverTargets(_ old: String, to name: String) {
        guard var list = drivers, !list.isEmpty else { return }
        func mapAnim(_ t: AnimationTarget) -> AnimationTarget { t == .entity(old) ? .entity(name) : t }
        func mapPose(_ t: PoseTarget?) -> PoseTarget? {
            guard var t else { return nil }
            if t.entity == old { t.entity = name }
            return t
        }
        var changed = false
        for i in list.indices {
            switch list[i].target {
            case .property(let t, let path, let ch) where t == .entity(old):
                list[i].target = .property(target: .entity(name), path: path, channel: ch)
                changed = true
            case .shapeKey(let e, let k) where e == old:
                list[i].target = .shapeKey(entity: name, shapeKey: k)
                changed = true
            case .joint(let e, let j, let ch) where e == old:
                list[i].target = .joint(entity: name, joint: j, channel: ch)
                changed = true
            default: break
            }
            for j in list[i].variables.indices {
                if let t = list[i].variables[j].target, t == .entity(old) {
                    list[i].variables[j].target = mapAnim(t)
                    changed = true
                }
                if list[i].variables[j].entity == old {
                    list[i].variables[j].entity = name
                    changed = true
                }
                if list[i].variables[j].a?.entity == old {
                    list[i].variables[j].a = mapPose(list[i].variables[j].a)
                    changed = true
                }
                if list[i].variables[j].b?.entity == old {
                    list[i].variables[j].b = mapPose(list[i].variables[j].b)
                    changed = true
                }
            }
        }
        if changed {
            drivers = list
            rebuildDriverPlan()
        }
    }

    func removeDriverLight(_ index: Int) {
        guard let list = drivers, !list.isEmpty else { return }
        func mapLight(_ t: AnimationTarget) -> AnimationTarget? {
            guard case .light(let i) = t else { return t }
            if i == index { return nil }
            return i > index ? .light(i - 1) : t
        }
        var kept: [PropertyDriver] = []
        for var d in list {
            var drop = false
            if case .property(let t, let path, let ch) = d.target {
                if let nt = mapLight(t) { d.target = .property(target: nt, path: path, channel: ch) } else { drop = true }
            }
            for j in d.variables.indices {
                if let t = d.variables[j].target {
                    if let nt = mapLight(t) { d.variables[j].target = nt } else { drop = true }
                }
            }
            if !drop { kept.append(d) }
        }
        drivers = kept.isEmpty ? nil : kept
        rebuildDriverPlan()
    }

    func renameDriverMaterial(_ old: String, to name: String) {
        guard var list = drivers, !list.isEmpty else { return }
        var changed = false
        for i in list.indices {
            if case .property(let t, let path, let ch) = list[i].target, t == .material(old) {
                list[i].target = .property(target: .material(name), path: path, channel: ch)
                changed = true
            }
            for j in list[i].variables.indices where list[i].variables[j].target == .material(old) {
                list[i].variables[j].target = .material(name)
                changed = true
            }
        }
        if changed {
            drivers = list
            rebuildDriverPlan()
        }
    }

    func removeDriverMaterial(_ name: String) {
        guard let list = drivers, !list.isEmpty else { return }
        let kept = list.filter { d in
            if case .property(let t, _, _) = d.target, t == .material(name) { return false }
            return !d.variables.contains { $0.target == .material(name) }
        }
        if kept.count != list.count {
            drivers = kept.isEmpty ? nil : kept
            rebuildDriverPlan()
        }
    }

    func renameDriverShapeKey(_ old: String, to name: String, onEntities ids: Set<String>) {
        guard var list = drivers, !list.isEmpty else { return }
        let oldPath = AnimationRegistry.shapeKeyPrefix + old
        let newPath = AnimationRegistry.shapeKeyPrefix + name
        var changed = false
        for i in list.indices {
            switch list[i].target {
            case .shapeKey(let e, let k) where ids.contains(e) && k == old:
                list[i].target = .shapeKey(entity: e, shapeKey: name)
                changed = true
            case .property(let t, let path, let ch) where t.entityID.map(ids.contains) == true && path == oldPath:
                list[i].target = .property(target: t, path: newPath, channel: ch)
                changed = true
            default: break
            }
            for j in list[i].variables.indices {
                if let e = list[i].variables[j].entity, ids.contains(e), list[i].variables[j].shapeKey == old {
                    list[i].variables[j].shapeKey = name
                    changed = true
                }
                if list[i].variables[j].target?.entityID.map(ids.contains) == true, list[i].variables[j].path == oldPath {
                    list[i].variables[j].path = newPath
                    changed = true
                }
            }
        }
        if changed {
            drivers = list
            rebuildDriverPlan()
        }
    }
}
