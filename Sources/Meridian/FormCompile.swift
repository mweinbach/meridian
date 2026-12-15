import Foundation

/// A material slot of a generated form: every surface nearest a node that
/// names this part.
public struct FormPart: Sendable, Equatable {
    public var name: String
    public var color: V3?
    public var metallic, roughness: Float?
}

/// Turns recipe nodes into fields, checking every value on the way.
struct FormCompiler {
    /// Looks up a registered height map by key.
    var texture: (String) -> Texture2D? = { _ in nil }
    /// Cell size the mesh will be built at, for choosing a height map level.
    var detail: Float = 0.01
    /// Mixed into every noise seed, so one number reshuffles a whole recipe.
    var seed: UInt32 = 0
    private(set) var parts: [FormPart] = []
    /// Leave out noise, maps and strata: the form as designed, before relief roughens it.
    var plain = false
    /// The amplitudes of every relief node met, added up: the most the surface moves from the plain form.
    var relief: Float = 0

    static let lengths: ClosedRange<Float> = 0.0001...100_000

    func fail(_ node: FormNode, _ message: String) -> ModelingError {
        ModelingError("\(node.kind): \(message)")
    }

    func measure(_ node: FormNode, _ name: String, _ value: Float?, default fallback: Float,
                        in range: ClosedRange<Float> = FormCompiler.lengths) throws -> Float {
        let v = value ?? fallback
        guard range.contains(v) else { throw fail(node, "\(name) must be within \(range.lowerBound)...\(range.upperBound)") }
        return v
    }

    func axis(_ node: FormNode, _ name: String?, default fallback: Int) throws -> Int {
        switch name {
        case nil: return fallback
        case "x": return 0
        case "y": return 1
        case "z": return 2
        default: throw fail(node, "an axis is x, y or z")
        }
    }

    func vector(_ node: FormNode, _ name: String, _ value: FormValues?, default fallback: V3,
                        in range: ClosedRange<Float> = FormCompiler.lengths) throws -> V3 {
        guard let v = value?.values else { return fallback }
        guard v.count == 1 || v.count == 3, v.allSatisfy(range.contains) else {
            throw fail(node, "\(name) takes one number or three, each within \(range.lowerBound)...\(range.upperBound)")
        }
        return v.count == 1 ? V3(repeating: v[0]) : V3(v[0], v[1], v[2])
    }

    func point(_ node: FormNode, _ name: String, _ value: V3?, default fallback: V3) throws -> V3 {
        let v = value ?? fallback
        guard (0..<3).allSatisfy({ Swift.abs(v[$0]) <= 100_000 }) else { throw fail(node, "\(name) must be within ±100000 metres") }
        return v
    }

    func outline(_ node: FormNode, _ name: String, _ points: [V2]?, radial: Bool) throws -> FormOutline {
        guard let points, (3...FormNode.maximumPoints).contains(points.count),
              points.allSatisfy({ Swift.abs($0.x) <= 100_000 && Swift.abs($0.y) <= 100_000 }) else {
            throw fail(node, "\(name) needs 3...\(FormNode.maximumPoints) points within ±100000 metres")
        }
        guard !radial || points.allSatisfy({ $0.x >= 0 }) else { throw fail(node, "\(name) radii must not be negative") }
        do {
            try ProjectedCorner.validate(points.enumerated().map {
                ProjectedCorner(x: Double($0.element.x), y: Double($0.element.y), index: UInt32($0.offset))
            })
        } catch { throw fail(node, "\(name) must be a simple outline. \(error.description)") }
        return FormOutline(points)
    }

    mutating func children(_ node: FormNode, blend: Float = 0) throws -> FormField {
        guard let list = node.children, !list.isEmpty else { throw fail(node, "needs one or more children") }
        let fields = try list.map { try compile($0) }
        return fields.count == 1 ? fields[0] : FormCombine(.union, fields, blend: blend)
    }

    mutating func solid(_ node: FormNode) throws -> FormField {
        let blend = try measure(node, "blend", node.blend, default: 0, in: 0...100_000)
        switch node.kind {
        case "sphere": return FormSphere(radius: try measure(node, "radius", node.radius, default: 0.5))
        case "ellipsoid":
            guard let r = node.radii, r.count == 3, r.allSatisfy(FormCompiler.lengths.contains),
                  r.max()! / r.min()! <= 64 else {
                throw fail(node, "radii takes three lengths, the longest at most 64 times the shortest")
            }
            return FormEllipsoid(radii: V3(r[0], r[1], r[2]))
        case "box", "wedge":
            let size = try vector(node, "size", node.size, default: V3(repeating: 1))
            if node.kind == "wedge" { return FormWedge(size: size) }
            let round = try measure(node, "round", node.round, default: 0, in: 0...min(size.x, size.y, size.z) * 0.5)
            return FormBox(size: size, round: round)
        case "capsule":
            let radius = try measure(node, "radius", node.radius, default: 0.25)
            return FormCapsule(from: try point(node, "from", node.from, default: V3(0, -0.25, 0)),
                               to: try point(node, "to", node.to, default: V3(0, 0.25, 0)), radius: radius,
                               radius2: try measure(node, "radius2", node.radius2, default: radius))
        case "cylinder", "cone":
            let radius = try measure(node, "radius", node.radius, default: 0.5)
            let top = node.kind == "cylinder" ? radius : try measure(node, "radius2", node.radius2, default: 0, in: 0...100_000)
            var height = try measure(node, "height", node.height, default: 1)
            var place: (position: V3, rotation: FormRotation)?
            if node.from != nil || node.to != nil {
                guard let a = node.from, let b = node.to, node.height == nil, length(a - b) >= 0.0001 else {
                    throw fail(node, "give both from and to, apart, and no height")
                }
                height = length(try point(node, "from", a, default: .zero) - (try point(node, "to", b, default: .zero)))
                place = ((a + b) * 0.5, FormRotation(aligningY: b - a))
            }
            let round = try measure(node, "round", node.round, default: 0, in: 0...min(max(radius, top), height * 0.5))
            let cone = FormCone(radius: radius, radius2: top, height: height, round: round)
            guard let place else { return cone }
            return FormTransform(child: cone, position: place.position, rotation: place.rotation, scale: V3(repeating: 1))
        case "torus":
            let radius = try measure(node, "radius", node.radius, default: 0.5)
            return FormTorus(radius: radius, tube: try measure(node, "tubeRadius", node.tubeRadius, default: 0.1, in: 0.0001...radius))
        case "plane":
            let normal = node.normal ?? V3(0, 1, 0)
            guard length(normal) > 1e-6 else { throw fail(node, "normal must not be zero") }
            return FormPlane(normal: normal, offset: try measure(node, "offset", node.offset, default: 0, in: -100_000...100_000))
        case "prism":
            let sides = node.sides ?? 6, radius = try measure(node, "radius", node.radius, default: 0.5)
            guard (3...64).contains(sides) else { throw fail(node, "sides must be within 3...64") }
            let height = try measure(node, "height", node.height, default: 1)
            let apothem = radius * cosf(.pi / Float(sides))
            return FormPrism(sides: sides, radius: radius, height: height,
                             round: try measure(node, "round", node.round, default: 0, in: 0...min(apothem, height * 0.5)))
        case "tube":
            guard let points = node.points, (2...FormNode.maximumPoints).contains(points.count) else {
                throw fail(node, "points needs 2...\(FormNode.maximumPoints) positions")
            }
            let one = try measure(node, "radius", node.radius, default: 0.1)
            let radii = node.radii ?? [Float](repeating: one, count: points.count)
            guard radii.count == points.count, radii.allSatisfy(FormCompiler.lengths.contains), node.radius == nil || node.radii == nil else {
                throw fail(node, "give radius, or radii with one length per point")
            }
            var pieces: [FormField] = []
            for i in 1..<points.count {
                let a = try point(node, "points", points[i - 1], default: .zero), b = try point(node, "points", points[i], default: .zero)
                guard length(a - b) > 1e-6 else { throw fail(node, "neighbouring points must differ") }
                pieces.append(FormCapsule(from: a, to: b, radius: radii[i - 1], radius2: radii[i]))
            }
            return pieces.count == 1 ? pieces[0] : FormCombine(.union, pieces, blend: blend)
        case "revolve": return FormRevolution(outline: try outline(node, "profile", node.profile, radial: true))
        case "extrude":
            return FormExtrusion(outline: try outline(node, "outline", node.outline, radial: false),
                                 height: try measure(node, "height", node.height, default: 1))
        case "union", "intersect", "subtract":
            guard let list = node.children, list.count >= (node.kind == "subtract" ? 2 : 1) else {
                throw fail(node, node.kind == "subtract" ? "needs the solid to cut and one or more tools" : "needs one or more children")
            }
            let mode: FormCombine.Mode = node.kind == "union" ? .union : node.kind == "intersect" ? .intersection : .difference
            return FormCombine(mode, try list.map { try compile($0) }, blend: blend)
        default: return try modifier(node, blend: blend)
        }
    }

    /// One node and everything under it, placed in its parent.
    mutating func compile(_ node: FormNode) throws -> FormField {
        var field = try solid(node)
        if node.part != nil || node.color != nil || node.metallic != nil || node.roughness != nil {
            let name = node.part ?? "part \(parts.count + 1)"
            guard !name.isEmpty, name.count <= 64 else { throw fail(node, "part names have 1...64 characters") }
            for value in [node.metallic, node.roughness] where value.map({ !(0...1).contains($0) }) == true {
                throw fail(node, "metallic and roughness must be within 0...1")
            }
            if let c = node.color, !(0..<3).allSatisfy({ (0...1).contains(c[$0]) }) { throw fail(node, "color must be within 0...1") }
            let entry = FormPart(name: name, color: node.color, metallic: node.metallic, roughness: node.roughness)
            let index: Int
            if let at = parts.firstIndex(where: { $0.name == name }) {
                index = at
                if parts[at].color == nil { parts[at].color = entry.color }
                if parts[at].metallic == nil { parts[at].metallic = entry.metallic }
                if parts[at].roughness == nil { parts[at].roughness = entry.roughness }
            } else {
                guard parts.count < 64 else { throw fail(node, "a form has at most 64 parts") }
                index = parts.count
                parts.append(entry)
            }
            // A field shared with no other node can carry the tag itself.
            if field.part >= 0 { field = FormRound(child: field, radius: 0) }
            field.part = Int32(index)
        }
        let scale = try vector(node, "scale", node.scale, default: V3(repeating: 1), in: 0.001...1000)
        let position = try point(node, "position", node.position, default: .zero)
        let angles = [node.yaw ?? 0, node.pitch ?? 0, node.roll ?? 0]
        guard angles.allSatisfy({ Swift.abs($0) <= 1000 }) else { throw fail(node, "yaw, pitch and roll must be within ±1000 radians") }
        if scale == V3(repeating: 1), position == .zero, angles == [0, 0, 0] { return field }
        return FormTransform(child: field, position: position,
                             rotation: FormRotation(yaw: angles[0], pitch: angles[1], roll: angles[2]), scale: scale)
    }
}
