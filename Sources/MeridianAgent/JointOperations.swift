import Foundation
import Meridian

struct BodyJointInfo: Encodable { let name: String; let joint: Joint; let state: JointState? }
struct CouplingInfo: Encodable { let name: String; let coupling: JointCoupling; let state: CouplingState? }
struct RagdollInfo: Encodable { let entity: String; let ragdoll: Ragdoll; let state: RagdollState? }

struct JointReport: Encodable {
    let tick: Int
    /// Largest drift of any joint from its locked and limited axes, in meters and radians.
    let error, angularError: Double
    let joints: [String: JointState]
    let couplings: [String: CouplingState]
    let broken: [String]
    let unsupportedFragments: [String]
}

private extension Arguments {
    /// The fields an operation was given besides its envelope and its subject.
    func given(besides subject: String) -> Set<String> { Set(fields.keys).subtracting(["id", "op", subject]) }

    func choice<T: RawRepresentable & CaseIterable>(_ key: String) throws -> T? where T.RawValue == String {
        guard let value = fields[key] else { return nil }
        return try T.named(value, key)
    }

    func nullable(_ key: String, keeping current: Double?) throws -> Double? {
        guard let value = fields[key] else { return current }
        if value == .null { return nil }
        guard let number = value.number, number.isFinite else { throw Fault("\(key) must be a number or null") }
        return number
    }
}

private extension RawRepresentable where Self: CaseIterable, RawValue == String {
    static func named(_ value: JSON, _ path: String) throws -> Self {
        guard case .string(let name) = value, let match = Self(rawValue: name) else {
            throw Fault("\(path) must be one of " + allCases.map(\.rawValue).joined(separator: ", "))
        }
        return match
    }
}

extension AgentSession {
    func jointOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "bodyJoint": return try bodyJoint(a)
        case "coupling": return try coupling(a)
        case "jointReport":
            let named = try a.optionalString("name")
            var joints = [String: JointState](), couplings = [String: CouplingState]()
            for name in named.map({ [$0] }) ?? game.jointNames {
                if let state = game.jointState(named: name) { joints[name] = state }
                else if let state = game.couplingState(named: name) { couplings[name] = state }
            }
            if let named, joints.isEmpty, couplings.isEmpty {
                throw Fault("No six-axis joint or coupling named \(named)", code: "notFound")
            }
            let worst = named == nil ? game.jointError : (joints[named!]?.error ?? 0, joints[named!]?.angularError ?? 0)
            return JointReport(tick: game.tick, error: worst.0, angularError: worst.1, joints: joints, couplings: couplings,
                               broken: game.brokenJoints, unsupportedFragments: game.unsupportedFragments)
        case "ragdoll": return try ragdoll(a)
        default:
            let name = try a.string("model")
            guard let model = game.model(name) else { throw Fault("No model named \(name)", code: "notFound") }
            guard try a.string("preset", default: "humanoid") == "humanoid" else { throw Fault("preset must be humanoid") }
            return try model.humanoidRagdoll(mass: a.double("mass", default: 70, in: 0.001...1e9))
        }
    }

    private func bodyJoint(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name"), given = a.given(besides: "name")
        if given.contains("cutBond") || given.contains("resetBond") {
            guard given.count == 1 else { throw Fault("cutBond or resetBond takes only name") }
            guard let key = given.first, try a.bool(key, default: false) else { throw Fault("Use true for cutBond or resetBond") }
            if key == "cutBond" { try game.cutBond(named: name) }
            else { try game.resetBond(named: name) }
            return changed(game.jointState(named: name))
        }
        if try a.bool("remove", default: false) {
            guard given == ["remove"] else { throw Fault("remove takes only name") }
            guard game.bodyJoints[name] != nil else { throw Fault("No joint named \(name)", code: "notFound") }
            try game.setBodyJoint(nil, named: name)
            return changed(["removed": name])
        }
        guard !given.subtracting(["remove"]).isEmpty else {
            guard let joint = game.bodyJoints[name] else { throw Fault("No joint named \(name)", code: "notFound") }
            return BodyJointInfo(name: name, joint: joint, state: game.jointState(named: name))
        }
        try Catalog.checkJoint(a.fields, "bodyJoint", at: "")
        var joint: Joint
        if let kind: Joint.Kind = try a.choice("kind") {
            let first = try a.string("a"), second = a.fields["b"] == .null ? nil : try a.optionalString("b")
            if a.fields["anchor"] != nil {
                guard a.fields["frameA"] == nil, a.fields["frameB"] == nil
                else { throw Fault("Place the joint by anchor, or by frameA and frameB, not both") }
                joint = try game.joint(kind, a: first, b: second, anchor: a.vector("anchor", default: D3.zero),
                                       axis: a.vector("axis", default: D3(1, 0, 0)), up: a.fields["up"]?.vector("up"))
            } else {
                guard a.fields["axis"] == nil, a.fields["up"] == nil else { throw Fault("axis and up orient a joint placed by anchor") }
                joint = Joint(kind, a: first, b: second)
            }
        } else {
            guard let existing = game.bodyJoints[name]
            else { throw Fault("No joint named \(name); give kind and a to make one", code: "notFound") }
            for key in ["a", "b", "anchor", "axis", "up"] where a.fields[key] != nil {
                throw Fault("\(key) places a new joint; give kind as well to make \(name) anew")
            }
            joint = existing
        }
        if let frame = a.fields["frameA"] { joint.frameA = try Catalog.decodeJoint(frame, at: "frameA") }
        if let frame = a.fields["frameB"] { joint.frameB = try Catalog.decodeJoint(frame, at: "frameB") }
        for (group, names) in [("linear", Joint.linearNames), ("angular", Joint.angularNames)] {
            guard case .object(let axes) = a.fields[group] else { continue }
            for label in names {
                guard let change = axes[label], let axis = joint[axis: label] else { continue }
                joint[axis: label] = try Self.patched(axis, with: change, at: "\(group).\(label)")
            }
        }
        if let drive = a.fields["drive"] { joint.drive = drive == .null ? nil : try Catalog.decodeJoint(drive, at: "drive") }
        joint.breakForce = try a.nullable("breakForce", keeping: joint.breakForce)
        joint.breakTorque = try a.nullable("breakTorque", keeping: joint.breakTorque)
        joint.bond = try a.fluidPatch("bond", joint.bond, schema: Catalog.bondMaterial)
        joint.collideConnected = try a.bool("collideConnected", default: joint.collideConnected)
        try game.setBodyJoint(joint, named: name)
        return changed(BodyJointInfo(name: name, joint: joint, state: game.jointState(named: name)))
    }

    /// Lay the fields given over an axis. A limit alone makes it limited, and
    /// taking the limit away frees it again.
    private static func patched(_ axis: Joint.Axis, with change: JSON, at path: String) throws -> Joint.Axis {
        guard case .object(let changes) = change,
              case .object(var merged) = try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(axis))
        else { throw Fault("\(path) must be a jointAxis") }
        for (key, value) in changes { merged[key] = value == .null ? nil : value }
        if changes["motion"] == nil, let limit = changes["limit"] {
            if limit != .null { merged["motion"] = .string(Joint.Motion.limited.rawValue) }
            else if axis.motion == .limited { merged["motion"] = .string(Joint.Motion.free.rawValue) }
        }
        return try Catalog.decodeJoint(.object(merged), at: path)
    }

    private func coupling(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name"), given = a.given(besides: "name")
        if try a.bool("remove", default: false) {
            guard given == ["remove"] else { throw Fault("remove takes only name") }
            guard game.couplings[name] != nil else { throw Fault("No coupling named \(name)", code: "notFound") }
            try game.setCoupling(nil, named: name)
            return changed(["removed": name])
        }
        let old = game.couplings[name]
        guard !given.subtracting(["remove"]).isEmpty else {
            guard let old else { throw Fault("No coupling named \(name)", code: "notFound") }
            return CouplingInfo(name: name, coupling: old, state: game.couplingState(named: name))
        }
        guard old != nil || (a.fields["a"] != nil && a.fields["b"] != nil)
        else { throw Fault("No coupling named \(name); give the joints a and b to make one", code: "notFound") }
        var coupling = try old ?? JointCoupling(a: a.string("a"), b: a.string("b"))
        coupling.kind = try a.choice("kind") ?? coupling.kind
        coupling.a = try a.string("a", default: coupling.a)
        coupling.b = try a.string("b", default: coupling.b)
        coupling.axisA = try a.string("axisA", default: coupling.axisA)
        coupling.axisB = try a.string("axisB", default: coupling.axisB)
        coupling.ratio = try a.double("ratio", default: coupling.ratio, in: -1e6...1e6)
        coupling.length = try a.nullable("length", keeping: coupling.kind == .gear && a.fields["kind"] != nil ? nil : coupling.length)
        try game.setCoupling(coupling, named: name)
        return changed(CouplingInfo(name: name, coupling: coupling, state: game.couplingState(named: name)))
    }

    private func ragdoll(_ a: Arguments) throws -> any Encodable {
        let id = try a.string("entity"), given = a.given(besides: "entity")
        let missing = Fault("\(id) has no ragdoll; build one with preset: humanoid or a description", code: "notFound")
        if try a.bool("remove", default: false) {
            guard given == ["remove"] else { throw Fault("remove takes only entity") }
            guard game.ragdolls[id] != nil else { throw missing }
            game.removeRagdoll(id)
            return changed(["removed": id])
        }
        guard !given.subtracting(["remove"]).isEmpty else {
            guard let ragdoll = game.ragdolls[id] else { throw missing }
            return RagdollInfo(entity: id, ragdoll: ragdoll, state: game.ragdollState(id))
        }
        try Catalog.checkJoint(a.fields, "ragdoll", at: "")
        // Everything is read and checked before anything is built or changed.
        var description: RagdollDescription?
        switch (a.fields["preset"], a.fields["description"]) {
        case (.some, .some): throw Fault("Give preset or description, not both")
        case (.some, nil):
            guard try a.string("preset") == "humanoid" else { throw Fault("preset must be humanoid") }
            guard let entity = game.entities[id] else { throw Fault("No entity named \(id)", code: "notFound") }
            guard let model = game.model(entity.mesh) else { throw Fault("\(id) has no skinned model") }
            description = try model.humanoidRagdoll(mass: a.double("mass", default: 70, in: 0.001...1e9))
        case (nil, .some(let value)):
            var authored: RagdollDescription = try Catalog.decodeJoint(value, at: "description")
            if a.fields["mass"] != nil { authored.mass = try a.double("mass", default: 70, in: 0.001...1e9) }
            description = authored
        case (nil, nil):
            guard a.fields["mass"] == nil else { throw Fault("mass applies to a build; give preset or description with it") }
        }
        guard let joints = description?.bones.map(\.joint) ?? game.ragdolls[id]?.bones.map(\.joint) else { throw missing }
        let weight = a.fields["weight"] == nil ? nil : try a.double("weight", default: 0, in: 0...1)
        let power = a.fields["power"] == nil ? nil : try a.double("power", default: 1, in: 0...1)
        let mode: Ragdoll.Mode? = try a.choice("mode")
        var modes = [(joint: String, mode: Ragdoll.Mode?)]()
        if let value = a.fields["modes"] {
            guard case .object(let table) = value else { throw Fault("modes must be an object of rig joint name to mode") }
            for joint in table.keys.sorted() {
                guard joints.contains(joint)
                else { throw Fault("modes: no bone on joint \(joint); the bones are " + joints.joined(separator: ", ")) }
                modes.append((joint, table[joint]! == .null ? nil : try Ragdoll.Mode.named(table[joint]!, "modes.\(joint)")))
            }
        }
        let drive: Joint.Spring? = try a.fields["drive"].map { try Catalog.decodeJoint($0, at: "drive") }
        let follow = a.fields["follow"] == nil ? nil : try a.bool("follow", default: true)
        func keyed(_ key: String) throws -> Curve?? {
            guard let value = a.fields[key] else { return nil }
            return value == .null ? .some(nil) : try Catalog.decodeChannels(.array([value]), at: key)[0]
        }
        let weightKeys = try keyed("weightKeys"), powerKeys = try keyed("powerKeys")
        let clock = try a.string("sequence", default: "")
        if a.fields["sequence"] != nil {
            guard weightKeys != nil || powerKeys != nil
            else { throw Fault("sequence names the clock of weightKeys and powerKeys; give one of them") }
            guard game.cutscenes[clock] != nil else { throw Fault("No sequence named \(clock)", code: "notFound") }
        }
        var balance = description == nil ? game.ragdolls[id]?.balance : nil
        if let field = a.fields["balance"] {
            switch field {
            case .null: balance = nil
            case .object(let table):
                let patch = Arguments(fields: table)
                var config = balance ?? Ragdoll.Balance()
                if table["feet"] != nil {
                    config.feet = try patch.array("feet").map {
                        guard case .string(let name) = $0 else { throw Fault("balance.feet needs joint names") }
                        return name
                    }
                }
                config.fallSpeed = try patch.double("fallSpeed", default: config.fallSpeed, in: 0.2...10)
                config.settleTicks = try patch.integer("settleTicks", default: config.settleTicks)
                config.riseTicks = try patch.integer("riseTicks", default: config.riseTicks)
                if let recovery = table["recovery"] {
                    config.recovery = try Ragdoll.Balance.Recovery.named(recovery, "balance.recovery")
                }
                balance = config
            default: throw Fault("balance takes an object or null")
            }
        }
        let hit: Ragdoll.Hit? = try a.fields["hit"].flatMap { value in
            guard value != .null else { return nil }
            guard description == nil else { throw Fault("hit applies to an existing ragdoll; build it first") }
            return try Catalog.decodeJoint(value, at: "hit")
        }
        if let description { try game.buildRagdoll(id, description, balance: balance) }
        try game.updateRagdoll(id) { ragdoll in
            ragdoll.weight = weight ?? ragdoll.weight
            ragdoll.power = power ?? ragdoll.power
            ragdoll.mode = mode ?? ragdoll.mode
            ragdoll.drive = drive ?? ragdoll.drive
            ragdoll.follow = follow ?? ragdoll.follow
            ragdoll.balance = balance
            if a.fields["hit"] != nil { ragdoll.hit = hit }
            for entry in modes {
                if let index = ragdoll.bones.firstIndex(where: { $0.joint == entry.joint }) { ragdoll.bones[index].mode = entry.mode }
            }
            guard weightKeys != nil || powerKeys != nil else { return }
            var keys = ragdoll.keys ?? [:], entry = keys[clock] ?? Ragdoll.Keys()
            if let weightKeys { entry.weight = weightKeys }
            if let powerKeys { entry.power = powerKeys }
            keys[clock] = entry.weight == nil && entry.power == nil ? nil : entry
            ragdoll.keys = keys.isEmpty ? nil : keys
        }
        return changed(RagdollInfo(entity: id, ragdoll: game.ragdolls[id]!, state: game.ragdollState(id)))
    }
}
