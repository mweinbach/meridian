import Foundation

extension GeometryGraph {
    /// Resolve a snapshot of this graph to ordinary editable polygons. No random
    /// stream or evaluation cache survives a call, a scene save or an undo.
    public func evaluate() throws -> PolyMesh {
        try validate()
        var budget = GeometryBudget()
        return try evaluate(library: groups ?? [:], input: nil, parameter: 1, budget: &budget)
    }

    fileprivate func evaluate(library: [String: GeometryGraph], input: PolyMesh?, parameter: Float,
                              budget: inout GeometryBudget) throws -> PolyMesh {
        var cache = [String: GeometryValue]()
        func read(_ name: String) throws -> GeometryValue {
            if let hit = cache[name] { return hit }
            guard budget.steps > 0 else { throw ModelingError("Geometry exceeds 512 expanded nodes") }
            budget.steps -= 1
            let node = nodes[name]! // Structure, types and acyclicity were checked together.
            do {
                var inputs = GeometryInputs()
                for port in node.kind.ports {
                    if let source = node.inputs[port.name] {
                        switch try read(source) {
                        case .mesh(let mesh): inputs.meshes[port.name] = mesh
                        case .number(let number):
                            try port.check(number)
                            inputs.numbers[port.name] = number
                        case .selection(let selection): inputs.selection = selection
                        case .points(let points): inputs.points = points
                        }
                    } else if let value = node.values[port.name] ?? port.defaultValue {
                        inputs.numbers[port.name] = value
                    }
                }
                let result: GeometryValue
                switch node.kind {
                case .group:
                    let definition = library[node.group!]!
                    result = .mesh(try definition.evaluate(library: library, input: inputs.meshes["mesh"],
                                                           parameter: inputs.number("value"), budget: &budget))
                case .input: result = .mesh(input!)
                case .parameter: result = .number(parameter)
                default: result = try inputs.run(node, budget: budget)
                }
                switch result {
                case .mesh(let mesh):
                    try budget.check(mesh.triangleCount)
                    budget.triangles -= mesh.triangleCount
                case .number(let value): guard value.isFinite else { throw ModelingError("Non-finite number") }
                case .points(let points):
                    guard points.count <= budget.points else { throw ModelingError("Geometry exceeds total point budget") }
                    budget.points -= points.count
                case .selection: break
                }
                cache[name] = result
                return result
            } catch {
                throw ModelingError("Geometry node '\(name)' (\(node.kind.rawValue)): \(error)")
            }
        }
        guard case .mesh(let mesh) = try read(output), mesh.faceCount > 0 else { throw ModelingError("Geometry output is empty") }
        return mesh
    }
}

private enum GeometryValue {
    case mesh(PolyMesh), number(Float), points([V3]), selection(PolySelector)
}

private struct GeometryBudget {
    var triangles = 4 * GeometryGraph.maximumTriangles
    var points = 4 * GeometryGraph.maximumPoints
    var steps = 512

    func check(_ count: Int) throws {
        guard count <= GeometryGraph.maximumTriangles, count <= triangles else {
            throw ModelingError("Geometry exceeds triangle budget (\(GeometryGraph.maximumTriangles) per node, \(triangles) remaining)")
        }
    }
}

private struct GeometryInputs {
    var meshes = [String: PolyMesh]()
    var numbers = [String: Float]()
    var selection: PolySelector?
    var points = [V3]()

    // Every number port is populated from its wire, literal or schema default.
    func number(_ name: String) -> Float { numbers[name]! }
    func count(_ name: String) -> Int { Int(number(name)) }
    func vector(_ prefix: String) -> V3 { V3(number(prefix + "x"), number(prefix + "y"), number(prefix + "z")) }

    func run(_ node: GeometryNode, budget: GeometryBudget) throws -> GeometryValue {
        switch node.kind {
        case .box, .plane, .cylinder, .cone, .sphere, .torus:
            let recipe = ShapeRecipe(kind: node.kind.rawValue, radius: number("radius"), height: numbers["height"] ?? 1,
                                     thickness: numbers["thickness"] ?? 0.1, segments: Int(numbers["segments"] ?? 12))
            let primitive = try recipe.build()
            try budget.check(primitive.indices.count / 3)
            return .mesh(try PolyMesh(primitive))
        case .number: return .number(number("value"))
        case .add: return .number(number("a") + number("b"))
        case .multiply: return .number(number("a") * number("b"))
        case .normal:
            let selector = PolySelector.faces(facing: vector(""), within: number("angle"))
            try selector.validate()
            return .selection(selector)
        case .selection: return .selection(node.selector!)
        case .partSelection: return .selection(PolySelector(kind: "part", part: count("part")))
        case .grid:
            let columns = count("columns"), rows = count("rows")
            guard columns * rows <= GeometryGraph.maximumPoints else { throw ModelingError("Grid exceeds point budget") }
            let spacing = number("spacing")
            return .points((0..<(rows * columns)).map { i in
                let x = Float(i % columns) - Float(columns - 1) / 2
                let z = Float(i / columns) - Float(rows - 1) / 2
                return V3(x * spacing, 0, z * spacing)
            })
        case .join:
            let a = meshes["a"]!, b = meshes["b"]!
            try budget.check(a.triangleCount + b.triangleCount)
            var builder = PolyBuilder(positions: [])
            builder.appendGeometry(a) { $0 }
            builder.appendGeometry(b) { $0 }
            return .mesh(try builder.build())
        case .instance:
            let mesh = meshes["mesh"]!
            try budget.check(mesh.triangleCount * points.count)
            var builder = PolyBuilder(positions: []), random = SceneryRandom(UInt32(count("seed")))
            for point in points {
                let scale = number("scale") * (1 + random.signed() * number("variation"))
                let yaw = random.signed() * number("yaw")
                builder.appendGeometry(mesh) { point + rotate($0 * scale, by: V3(0, yaw, 0)) }
            }
            return .mesh(try builder.build())
        case .scatter:
            let mesh = meshes["mesh"]!
            let faces = try selection.map { mesh.converting(try mesh.select($0), to: .face).mask }
            return .points(try mesh.geometrySamples(faces: faces, count: count("count"), seed: UInt32(count("seed"))))
        case .transform, .extrude, .inset, .delete, .setPart, .subdivide, .solidify:
            return .mesh(try edit(node.kind, meshes["mesh"]!, budget: budget))
        case .group, .input, .parameter: throw ModelingError("Group call needs an evaluation scope")
        }
    }

    private func edit(_ kind: GeometryKind, _ mesh: PolyMesh, budget: GeometryBudget) throws -> PolyMesh {
        let edit: PolyEdit
        switch kind {
        case .transform:
            edit = PolyEdit(kind: "transform", select: selection, offset: vector(""), scale: vector("s"),
                            rotation: vector("r"), pivot: .zero)
        case .subdivide:
            let levels = count("levels")
            try budget.check(mesh.cornerCount * 2 * (1 << (2 * (levels - 1))))
            edit = PolyEdit(kind: "subdivide", count: levels)
        case .setPart: edit = PolyEdit(kind: "part", select: selection, part: count("part"))
        case .delete: edit = PolyEdit(kind: "delete", select: selection)
        case .solidify:
            try budget.check(mesh.triangleCount * 2 + mesh.edgeCount * 2)
            edit = PolyEdit(kind: "solidify", amount: number("amount"))
        default:
            try budget.check(mesh.triangleCount + 2 * mesh.cornerCount)
            edit = PolyEdit(kind: kind.rawValue, select: selection, amount: number("amount"))
        }
        return try mesh.applying(edit)
    }
}

extension PolyBuilder {
    /// Keep each component's topology independent, even when positions coincide.
    /// Copies UVs, face parts, sharp edges, seams and creases without welding.
    mutating func appendGeometry(_ mesh: PolyMesh, transform: (V3) -> V3) {
        let base = positions.count
        positions += mesh.positions.map(transform)
        for e in 0..<mesh.edgeCount where mesh.creases[e] != 0 || mesh.sharp[e] || mesh.seams[e] {
            let (a, b) = mesh.edgeVertices(e)
            setFlag(base + a, base + b, mesh.edgeFlags(e))
        }
        for f in 0..<mesh.faceCount { copy(f, of: mesh) { base + $0 } }
    }
}

extension PolyMesh {
    /// Sample triangles with probability proportional to their area, then sample
    /// uniformly inside each chosen triangle. Stable face order breaks ties.
    func geometrySamples(faces: [Bool]?, count: Int, seed: UInt32) throws -> [V3] {
        let list = triangles()
        var distribution = [(area: Double, triangle: Int)](), area: Double = 0
        func point(_ i: Int, _ j: Int) -> V3 { positions[Int(list.vertices[3 * i + j])] }
        for i in 0..<list.count where faces?[Int(list.faces[i])] != false {
            let a = point(i, 0), weight = Double(length(cross(point(i, 1) - a, point(i, 2) - a)))
            guard weight > 0 else { continue }
            area += weight
            distribution.append((area, i))
        }
        guard area > 0, area.isFinite else { throw ModelingError("Scatter needs a selection with positive area") }
        var random = SceneryRandom(seed)
        return (0..<count).map { _ in
            let pick = Double(random.unit()) * area
            var lo = 0, hi = distribution.count - 1
            while lo < hi {
                let mid = (lo + hi) / 2
                if pick < distribution[mid].area { hi = mid } else { lo = mid + 1 }
            }
            let i = distribution[lo].triangle
            let u = sqrtf(random.unit()), v = random.unit()
            let a = point(i, 0) * (1 - u), b = point(i, 1) * (u * (1 - v)), c = point(i, 2) * (u * v)
            return a + b + c
        }
    }
}
