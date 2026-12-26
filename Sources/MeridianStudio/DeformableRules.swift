#if os(macOS)
import Foundation
import Meridian

/// The rules behind the inspector's cloth, rope and soft body section, kept
/// out of the view so they can be tested: which settings a kind takes, their
/// units and defaults, why the engine would refuse a change, and what the
/// report says.
enum DeformableRules {
    typealias Kind = Deformable.Kind

    /// One number setting: how the panel labels it, the engine's default for
    /// each kind, the range the engine accepts, and where it is stored.
    struct Field {
        let key: String
        let label: String
        let help: String
        let range: ClosedRange<Double>
        let whole: Bool
        let defaults: (Kind) -> Double
        let path: WritableKeyPath<Deformable, Double?>?
        let clearAtDefault: Bool

        init(key: String, label: String, help: String, range: ClosedRange<Double>, whole: Bool,
             defaults: @escaping (Kind) -> Double, path: WritableKeyPath<Deformable, Double?>?,
             clearAtDefault: Bool = true) {
            self.key = key
            self.label = label
            self.help = help
            self.range = range
            self.whole = whole
            self.defaults = defaults
            self.path = path
            self.clearAtDefault = clearAtDefault
        }

        func value(_ settings: Deformable) -> Double? {
            if let path { return settings[keyPath: path] }
            return (key == "particleBudget" ? settings.particleBudget : settings.substeps).map(Double.init)
        }

        func setting(_ settings: Deformable, to value: Double?) -> Deformable {
            var next = settings
            // A value equal to the default is stored as absent, so the saved scene stays small.
            let stored = (clearAtDefault && value == defaults(settings.kind)) ? nil : value
            if let path { next[keyPath: path] = stored }
            else if key == "particleBudget" { next.particleBudget = stored.map { Int($0) } }
            else { next.substeps = stored.map { Int($0) } }
            return next
        }
    }

    static func title(_ kind: Kind?) -> String {
        switch kind {
        case nil: "Plain object"
        case .cloth: "Cloth"
        case .rope: "Rope"
        case .soft: "Soft body"
        }
    }

    static func density(_ kind: Kind) -> Field {
        Field(key: "density", label: kind == .cloth ? "Density · kg/m²" : kind == .rope ? "Density · kg/m" : "Density · kg/m³",
              help: "Mass, shared among the particles by the area, length or volume each stands for.",
              range: 1e-4...1e5, whole: false, defaults: { $0 == .cloth ? 0.3 : $0 == .rope ? 0.1 : 400 }, path: \.density)
    }

    static func thickness(_ kind: Kind) -> Field {
        Field(key: "thickness", label: kind == .rope ? "Radius · m" : "Thickness · m",
              help: kind == .rope ? "How thick the rope is drawn and how far it keeps from what it touches."
                  : "How far each particle keeps from what it touches.",
              range: 1e-4...10, whole: false, defaults: { $0 == .rope ? 0.02 : 0.01 }, path: \.thickness)
    }

    static var stretch: Field { Field(key: "stretch", label: "Stretch · m/N", help: "How far an edge gives per newton of pull. 0 does not stretch.",
                               range: 0...1e3, whole: false, defaults: { $0 == .soft ? 1e-4 : 0 }, path: \.stretchCompliance) }
    static var bend: Field { Field(key: "bend", label: "Bend give · m/N", help: "How freely it folds or kinks. Larger drapes more softly.",
                            range: 0...1e6, whole: false, defaults: { $0 == .cloth ? 0.5 : $0 == .rope ? 0.02 : 0.001 },
                            path: \.bendCompliance) }
    static var pressure: Field { Field(key: "pressure", label: "Volume held · ×", help: "The volume it keeps, as a multiple of its rest volume. Above 1 inflates it.",
                                range: 0...10, whole: false, defaults: { _ in 1 }, path: \.pressure) }
    static var volumeGive: Field { Field(key: "volume", label: "Volume give · m³/Pa", help: "How readily the enclosed volume changes under a load. 0 keeps it.",
                                  range: 0...1e3, whole: false, defaults: { _ in 0 }, path: \.volumeCompliance) }
    static var firmness: Field { Field(key: "stiffness", label: "Firmness", help: "How much of the way back to its rest shape it goes each tick: low wobbles, high is firm.",
                                range: 0...1, whole: false, defaults: { _ in 0.25 }, path: \.stiffness) }
    static var damping: Field { Field(key: "damping", label: "Air damping · /s", help: "Share of its speed lost to the air each second.",
                               range: 0...100, whole: false, defaults: { $0 == .cloth ? 0.6 : 0.3 }, path: \.damping) }
    static var friction: Field { Field(key: "friction", label: "Friction", help: "Grip against colliders and terrain, combined with theirs.",
                                range: 0...4, whole: false, defaults: { _ in 0.5 }, path: \.friction) }
    static var gravity: Field { Field(key: "gravity", label: "Gravity · × world", help: "Multiple of the world's gravity.",
                               range: -10...10, whole: false, defaults: { _ in 1 }, path: \.gravity) }
    static var wind: Field { Field(key: "wind", label: "Wind response · ×", help: "Multiple of the wind's force. 0 also removes air drag.",
                            range: 0...10, whole: false, defaults: { _ in 1 }, path: \.windResponse) }
    static var particleBudget: Field {
        Field(key: "particleBudget", label: "Particle budget", help: "Maximum welded particles including tears. Dense meshes can be slow in live play.",
              range: 1...Double(Deformable.maximumParticles), whole: true,
              defaults: { _ in Double(Deformable.defaultParticleBudget) }, path: nil)
    }
    static var substeps: Field { Field(key: "substeps", label: "Substeps per tick", help: "Solver steps in each 60 Hz tick. More holds shape better and costs more.",
                                range: 1...64, whole: true, defaults: { _ in 8 }, path: nil) }
    static var shapeCompliance: Field { Field(key: "shapeCompliance", label: "Shape give · m/N", help: "Mass- and substep-independent XPBD shape compliance. Replaces firmness while enabled.",
                                       range: 0...1e6, whole: false, defaults: { _ in 1e-4 }, path: \.shapeCompliance, clearAtDefault: false) }
    static var wobbleDamping: Field { Field(key: "wobbleDamping", label: "Wobble damping · /s", help: "Fraction of internal wobble lost each second.",
                                     range: 0...100, whole: false, defaults: { _ in 4 }, path: \.wobbleDamping) }
    static var rollResistance: Field { Field(key: "rollResistance", label: "Roll resist · ×", help: "Rolling resistance as a share of weight where touching.",
                                      range: 0...2, whole: false, defaults: { _ in 0.05 }, path: \.rollResistance) }
    static var slideGrip: Field { Field(key: "slideGrip", label: "Slide grip · ×", help: "Sliding grip as a share of weight where touching.",
                                 range: 0...2, whole: false, defaults: { _ in 0.1 }, path: \.slideGrip) }
    static var plasticYield: Field { Field(key: "plasticYield", label: "Yield strain", help: "Strain above which permanent deformation begins.",
                                    range: 0...2, whole: false, defaults: { _ in 0.05 }, path: \.plasticYield, clearAtDefault: false) }
    static var plasticRate: Field { Field(key: "plasticRate", label: "Yield rate · /tick", help: "Share of excess strain absorbed into the rest shape each 60 Hz tick.",
                                   range: 0...1, whole: false, defaults: { _ in 0.25 }, path: \.plasticRate) }
    static var plasticLimit: Field { Field(key: "plasticLimit", label: "Plastic limit", help: "Maximum cumulative permanent strain from the original rest shape.",
                                    range: 0...5, whole: false, defaults: { _ in 0.5 }, path: \.plasticLimit) }
    static var tearStrain: Field { Field(key: "tearStrain", label: "Tear strain", help: "Tensile strain above which stretched edges or rope links tear.",
                                  range: 0.01...10, whole: false, defaults: { _ in 0.5 }, path: \.tearStrain, clearAtDefault: false) }

    /// The soft-body damping settings shown in the collapsible damping group.
    static var softDampingFields: [Field] { [wobbleDamping, rollResistance, slideGrip] }

    /// The plasticity settings that apply to cloth and soft bodies.
    static func plasticityFields(_ kind: Kind) -> [Field] {
        kind == .rope ? [] : [plasticYield, plasticRate, plasticLimit]
    }

    /// The number settings that apply to a kind, in the order the panel lists them.
    static func fields(_ kind: Kind) -> [Field] {
        var list = [density(kind), thickness(kind), stretch, bend]
        if kind == .soft { list += [firmness, pressure, volumeGive] }
        list += [damping, friction, gravity, wind, substeps]
        if kind != .rope { list.append(particleBudget) }
        return list
    }

    /// Whether a value would be accepted for a field, with the reason when not.
    static func check(_ field: Field, _ value: Double) -> String? {
        guard value.isFinite, field.range.contains(value) else {
            return "\(field.label.components(separatedBy: " · ").first ?? field.label) takes \(shown(field.range.lowerBound)) to \(shown(field.range.upperBound))."
        }
        if field.whole && value.rounded() != value {
            let label = field.key == "substeps" ? "Substeps" : field.label
            return "\(label) is a whole number from \(Int(field.range.lowerBound)) to \(Int(field.range.upperBound))."
        }
        return nil
    }

    static func shown(_ value: Double) -> String {
        abs(value) >= 1000 ? value.formatted(.number.grouping(.automatic)) : String(format: "%.6g", value)
    }

    /// Can this entity be made a cloth or a soft body at all: a single mesh,
    /// not a model, or one that already is a deformable.
    static func offered(_ item: Entity, in game: Game) -> Bool {
        if item.deformable != nil { return true }
        return game.mesh(item.mesh) != nil && game.model(item.mesh) == nil && !item.isFluid
    }

    /// The entity made into another kind, or back into a plain object. The
    /// settings both kinds share are kept; those of the old kind alone are dropped.
    static func changing(_ item: Entity, to kind: Kind?) -> Entity {
        var next = item
        guard let kind else { next.deformable = nil; return next }
        guard let old = item.deformable else { next.deformable = Deformable(kind: kind); return next }
        guard old.kind != kind else { return next }
        var settings = old
        settings.kind = kind
        if kind != .soft {
            settings.stiffness = nil
            settings.shapeCompliance = nil
            settings.wobbleDamping = nil
            settings.rollResistance = nil
            settings.slideGrip = nil
            settings.pressure = nil
            settings.volumeCompliance = nil
        }
        if kind == .rope {
            settings.particleBudget = nil
            settings.plasticYield = nil
            settings.plasticRate = nil
            settings.plasticLimit = nil
        } else {
            settings.rope = nil
        }
        if kind == .soft { settings.tearStrain = nil }
        // Density, thickness and bending mean different amounts in another kind.
        settings.density = nil
        settings.thickness = nil
        settings.bendCompliance = nil
        settings.stretchCompliance = nil
        next.deformable = settings
        return next
    }

    /// Why the engine would refuse this entity, in plain words, or nil.
    static func refusal(_ item: Entity, in game: Game) -> String? {
        guard let settings = item.deformable else { return nil }
        if !settings.isValid, (settings.pins?.count ?? 0) > Deformable.maximumPins {
            return "A cloth, rope or soft body takes at most \(Deformable.maximumPins) pins. Release some first."
        }
        guard let fault = game.deformableFault(for: item) else { return nil }
        return words(fault, kind: settings.kind)
    }

    static func words(_ fault: DeformableFault, kind: Kind) -> String {
        let thing = title(kind).lowercased()
        switch fault {
        case .noMesh: return "A \(thing) is made from a single mesh. A model with parts or bones cannot be one."
        case .noTriangles: return "This mesh has no triangle with any area to make a \(thing) from."
        case .tooManyParticles(let n):
            return "This mesh has \(n.formatted()) distinct points. Raise the particle budget or use a simpler mesh (maximum \(Deformable.maximumParticles.formatted()))."
        case .open:
            return "A soft body needs a closed mesh that encloses a volume, and this one has holes or loose edges. Use cloth for an open mesh."
        case .pinOutOfRange: return "A pin holds a point the mesh no longer has. Release that pin first."
        case .pinnedTwice: return "A point is held by two pins. Release it from one of them."
        case .missingTarget(let id): return "A pin follows \(id), which is not in the scene any more. Remove that pin."
        case .missingJoint(let name): return "The pin's target has no joint named \(name)."
        case .notDynamic(let id):
            return "\(id) is not a dynamic body, so nothing can be attached to it. Pin to it instead: the points then follow it without pulling on it."
        case .ownTarget: return "A \(thing) cannot be pinned to itself. Pin in place to hold points where they are."
        case .settings: return "A setting is out of range for a \(thing)."
        case .conflict(let what):
            if what.contains("body") {
                return "A \(thing) moves by itself, so it cannot also have a body or be solid. Set Body to None and turn off Solid box first."
            }
            return "A \(thing) moves by itself, so it cannot also have \(what). Turn those off first."
        }
    }

    /// Plain words for an engine error that names a deformable, such as a
    /// mesh edit refused because a cloth made from the mesh could not follow.
    static func explain(_ error: Error, in game: Game) -> String? {
        guard case SceneError.invalidEntity(let id, _) = error, let settings = game.entities[id]?.deformable else { return nil }
        let thing = title(settings.kind).lowercased(), pinned = !(settings.pins ?? []).isEmpty
        var reason = "\(id) is a \(thing) made from this mesh, and the change would "
        reason += settings.kind == .soft ? "open the closed shape it needs" : "leave a mesh it cannot be made from"
        if pinned { reason += " or take away a point one of its pins holds" }
        return reason + ". Nothing was changed."
    }

    /// The report as the panel shows it, one line each.
    static func summary(_ id: String, in game: Game) -> [String] {
        guard let report = game.deformableReport(id) else { return [] }
        let constraints = game.deformableLayout(id)?.constraints ?? 0
        var lines = ["\(report.particles.formatted()) particles · \(constraints.formatted()) constraints"]
        var held = "\(report.pinned.formatted()) pinned"
        if report.attached > 0 { held += " · \(report.attached.formatted()) attached to a body" }
        lines.append(held + String(format: " · %.3g kg", report.mass))
        lines.append(String(format: "Stretched at most %.2f%% · on average %.2f%%", report.maxStrain * 100, report.meanStrain * 100))
        if let area = report.area, let rest = report.restArea { lines.append(String(format: "Area %.4g m² · at rest %.4g m²", area, rest)) }
        if let length = report.length, let rest = report.restLength { lines.append(String(format: "Length %.4g m · at rest %.4g m", length, rest)) }
        if let volume = report.volume, let rest = report.restVolume { lines.append(String(format: "Volume %.4g m³ · at rest %.4g m³", volume, rest)) }
        if report.tornCount > 0 {
            let unit = report.kind == .rope ? (report.tornCount == 1 ? "segment" : "segments") : (report.tornCount == 1 ? "split" : "splits")
            lines.append("Torn · \(report.tornCount.formatted()) \(unit)")
        }
        if report.maxPlasticStrain > 0 {
            lines.append(String(format: "Permanent strain at most %.2f%% · mean %.2f%%",
                                report.maxPlasticStrain * 100, report.meanPlasticStrain * 100))
        }
        lines.append(report.atRest ? "Asleep: at rest, and not being stepped"
                     : report.peakSpeed < 1e-9 ? "Still" : String(format: "Moving · fastest point %.3g m/s", report.peakSpeed))
        return lines
    }
}
#endif
