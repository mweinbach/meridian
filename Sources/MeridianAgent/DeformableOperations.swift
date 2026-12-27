import Foundation
import Meridian

/// What the deformable operations answer with: the settings as stored, the
/// state in numbers, and the particles when asked for.
struct DeformableReading: Encodable {
    let name: String
    let settings: Deformable
    let state: DeformableReport
    let points: [D3]?
}

extension AgentSession {
    func deformableOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        switch op {
        case "deformableReport":
            guard game.entities[name] != nil else { throw Fault("No entity named \(name)", code: "notFound") }
            return try reading(name, points: a.bool("points", default: false))
        case "deformablePins":
            guard let entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
            guard entity.deformable != nil else { throw Fault("\(name) is not a cloth, a rope or a soft body") }
            try store(entity, pins: a.array("pins"))
        case "rope":
            if try rope(name, a) { return changed(["removed": name]) }
        default:
            guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
            if try stripped(&entity, a) { return changed(["removed": name]) }
            let kind: Deformable.Kind = op == "clothBody" ? .cloth : .soft
            var settings = entity.deformable?.kind == kind ? entity.deformable! : Deformable(kind: kind)
            try material(&settings, a)
            if let value = a.fields["particleBudget"] {
                settings.particleBudget = value == .null ? nil : try a.integer("particleBudget", default: 0)
                guard settings.particleBudget.map((1...Deformable.maximumParticles).contains) != false else {
                    throw Fault("particleBudget must be 1...\(Deformable.maximumParticles)")
                }
            }
            settings.plasticYield = try setting(a, "plasticYield", settings.plasticYield, 0...2)
            settings.plasticRate = try setting(a, "plasticRate", settings.plasticRate, 0...1)
            settings.plasticLimit = try setting(a, "plasticLimit", settings.plasticLimit, 0...5)
            if kind == .cloth {
                settings.tearStrain = try setting(a, "tearStrain", settings.tearStrain, 0.01...10)
            }
            if kind == .soft {
                settings.stiffness = try setting(a, "stiffness", settings.stiffness, 0...1)
                settings.shapeCompliance = try setting(a, "shapeCompliance", settings.shapeCompliance, 0...1e6)
                settings.wobbleDamping = try setting(a, "wobbleDamping", settings.wobbleDamping, 0...100)
                settings.rollResistance = try setting(a, "rollResistance", settings.rollResistance, 0...2)
                settings.slideGrip = try setting(a, "slideGrip", settings.slideGrip, 0...2)
                settings.pressure = try setting(a, "pressure", settings.pressure, 0...10)
                settings.volumeCompliance = try setting(a, "volumeCompliance", settings.volumeCompliance, 0...1e3)
            }
            entity.deformable = settings
            try store(entity, pins: a.fields["pins"] == nil ? nil : a.array("pins"))
        }
        return changed(try reading(name, points: false))
    }

    private func reading(_ name: String, points: Bool) throws -> DeformableReading {
        guard let settings = game.entities[name]?.deformable, let state = game.deformableReport(name) else {
            throw Fault("\(name) is not a cloth, a rope or a soft body")
        }
        return DeformableReading(name: name, settings: settings, state: state,
                                 points: points ? game.deformableParticles(name) : nil)
    }

    /// `remove: true` takes the deformable off and nothing else.
    private func stripped(_ entity: inout Entity, _ a: Arguments) throws -> Bool {
        guard try a.bool("remove", default: false) else { return false }
        guard Set(a.fields.keys).subtracting(["id", "op", "name"]) == ["remove"] else { throw Fault("remove takes only name") }
        guard entity.deformable != nil else { throw Fault("\(entity.id) is not a cloth, a rope or a soft body") }
        entity.deformable = nil
        try game.upsert(entity)
        return true
    }

    private func setting(_ a: Arguments, _ key: String, _ current: Double?, _ range: ClosedRange<Double>) throws -> Double? {
        guard let value = a.fields[key] else { return current }
        if value == .null { return nil }
        guard let n = value.number, range.contains(n) else {
            throw Fault("\(key) must be a number in \(range.lowerBound)...\(range.upperBound), or null for its default")
        }
        return n
    }

    private func flag(_ a: Arguments, _ key: String, _ current: Bool?) throws -> Bool? {
        guard let value = a.fields[key] else { return current }
        return value == .null ? nil : try a.bool(key, default: false)
    }

    private func material(_ settings: inout Deformable, _ a: Arguments) throws {
        settings.density = try setting(a, "density", settings.density, 1e-4...1e5)
        settings.thickness = try setting(a, "thickness", settings.thickness, 1e-4...10)
        settings.stretchCompliance = try setting(a, "stretchCompliance", settings.stretchCompliance, 0...1e3)
        settings.bendCompliance = try setting(a, "bendCompliance", settings.bendCompliance, 0...1e6)
        settings.damping = try setting(a, "damping", settings.damping, 0...100)
        settings.friction = try setting(a, "friction", settings.friction, 0...4)
        settings.gravity = try setting(a, "gravity", settings.gravity, -10...10)
        settings.windResponse = try setting(a, "windResponse", settings.windResponse, 0...10)
        if let value = a.fields["substeps"] {
            settings.substeps = value == .null ? nil : try a.integer("substeps", default: 0)
            guard settings.substeps.map(Deformable.substepRange.contains) != false else { throw Fault("substeps must be 1...64") }
        }
        settings.collisions = try flag(a, "collisions", settings.collisions)
        settings.selfCollision = try flag(a, "selfCollision", settings.selfCollision)
        settings.collideOthers = try flag(a, "collideOthers", settings.collideOthers)
    }

    /// Store the entity, then its pins: a pin's box is read against the
    /// particles, which exist only once the deformable does. A refusal
    /// leaves the scene as it was.
    private func store(_ entity: Entity, pins: [JSON]?) throws {
        let before = game.entities[entity.id]
        if let fault = game.deformableFault(for: entity) { throw Fault(fault.message) }
        try game.upsert(entity)
        guard let pins else { return }
        do {
            var pinned = entity
            pinned.deformable?.pins = try parsed(pins, on: entity.id)
            if pinned.deformable?.pins?.isEmpty == true { pinned.deformable?.pins = nil }
            if let fault = game.deformableFault(for: pinned) { throw Fault(fault.message) }
            try game.upsert(pinned)
        } catch {
            if let before { try game.upsert(before) } else { game.remove(entity.id) }
            throw error
        }
    }

    private func parsed(_ pins: [JSON], on name: String) throws -> [DeformablePin] {
        guard pins.count <= Deformable.maximumPins else { throw Fault("A deformable takes at most \(Deformable.maximumPins) pins") }
        return try Catalog.deformablePin.decode(pins, at: "pins") { p in
            var vertices = [Int]()
            if p.fields["vertices"] != nil {
                vertices = try p.array("vertices").map {
                    guard case .integer(let index) = $0, index >= 0 else { throw Fault("vertices must be whole numbers from 0") }
                    return index
                }
            }
            if p.fields["box"] != nil {
                let corners: [D3] = try p.vectors("box")
                guard corners.count == 2 else { throw Fault("box needs two corners") }
                let inside = game.deformableSelection(name, low: pointwiseMin(corners[0], corners[1]),
                                                      high: pointwiseMax(corners[0], corners[1])) ?? []
                guard !inside.isEmpty else { throw Fault("box holds no particle of \(name)") }
                vertices += inside.filter { !vertices.contains($0) }
            }
            guard !vertices.isEmpty, Set(vertices).count == vertices.count else {
                throw Fault("give vertices, each once, or a box")
            }
            let to = try p.optionalString("to"), joint = try p.optionalString("joint")
            let attach = try p.bool("attach", default: false)
            guard to != nil || (joint == nil && !attach) else { throw Fault("joint and attach need to") }
            guard joint == nil || !attach else { throw Fault("attach ties to a body, not to a joint") }
            return DeformablePin(vertices: vertices, to: to, joint: joint, attach: attach ? true : nil)
        }
    }

    /// Make or change a rope. True when it was removed instead.
    private func rope(_ name: String, _ a: Arguments) throws -> Bool {
        var entity = game.entities[name]
        if var existing = entity, try stripped(&existing, a) { return true }
        var path = entity?.deformable?.rope
        if a.fields["points"] != nil {
            let points: [D3] = try a.vectors("points")
            guard (2...64).contains(points.count) else { throw Fault("points needs 2...64 points") }
            // The path is kept in the entity's axes, so the entity stands unturned at the first point.
            var placed = entity ?? Entity(id: name, position: points[0])
            guard placed.parent == nil else { throw Fault("A rope's entity must be at the root of the scene") }
            placed.position = points[0]
            placed.orientation = nil
            placed.yaw = 0
            placed.pitch = nil
            placed.roll = nil
            placed.scale = V3(repeating: 1)
            entity = placed
            path = DeformableRope(points: points.map { $0 - points[0] }, segments: path?.segments ?? 24,
                                  length: path?.length, sides: path?.sides)
        }
        guard var entity, var path else { throw Fault("points is needed to make a rope") }
        path.segments = try a.integer("segments", default: path.segments)
        path.length = try setting(a, "length", path.length, 1e-6...8e5)
        if let value = a.fields["sides"] { path.sides = value == .null ? nil : try a.integer("sides", default: 0) }
        guard path.isValid else {
            throw Fault("A rope needs distinct points, 1...2048 segments, 3...32 sides and a length from its path's up to 8 times it")
        }
        var settings = entity.deformable?.kind == .rope ? entity.deformable! : Deformable(kind: .rope)
        settings.rope = path
        try material(&settings, a)
        settings.tearStrain = try setting(a, "tearStrain", settings.tearStrain, 0.01...10)
        if a.fields["radius"] != nil {
            guard a.fields["thickness"] == nil else { throw Fault("Give radius or thickness, not both") }
            settings.thickness = try setting(a, "radius", settings.thickness, 1e-4...10)
        }
        let ends = ["pinStart", "startTo", "startAttach", "pinEnd", "endTo", "endAttach"]
        var pins = a.fields["pins"] == nil ? nil : try a.array("pins")
        if ends.contains(where: { a.fields[$0] != nil }) {
            settings.pins = try [("pinStart", "startTo", "startAttach", 0), ("pinEnd", "endTo", "endAttach", path.segments)]
                .compactMap { hold, to, attach, particle -> DeformablePin? in
                    let target = try a.optionalString(to), tied = try a.bool(attach, default: false)
                    guard target != nil || !tied else { throw Fault("\(attach) needs \(to)") }
                    guard try target != nil || a.bool(hold, default: false) else { return nil }
                    return DeformablePin(vertices: [particle], to: target, attach: tied ? true : nil)
                }
            // Pins given beside the ends are added to them.
            if let extra = pins {
                entity.deformable = settings
                if let fault = game.deformableFault(for: entity) { throw Fault(fault.message) }
                let before = game.entities[name]
                try game.upsert(entity)
                do { settings.pins = (settings.pins ?? []) + (try parsed(extra, on: name)) } catch {
                    if let before { try game.upsert(before) } else { game.remove(name) }
                    throw error
                }
                pins = nil
            }
            if settings.pins?.isEmpty == true { settings.pins = nil }
        }
        entity.deformable = settings
        try store(entity, pins: pins)
        return false
    }
}
