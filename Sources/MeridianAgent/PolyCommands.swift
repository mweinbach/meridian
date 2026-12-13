import Foundation
import Meridian

extension Catalog {
    static let polyEditGuide = "polygon modeling steps, each {kind, select?, ...}; kinds " + PolyEdit.kinds.joined(separator: ", ")
        + ". select is a PolySelector {kind, element?, ...}: " + PolySelector.kinds.joined(separator: ", ")
        + ". Field meanings per kind are in Docs/PolygonModeling.md."
    static let shapeEdits = Operation("Change the polygon modeling stack of a shape and rebuild it. Returns the stack length and topology.",
                                      required: ["name", "action"], [
        "name": "shape key", "action": "set | append | insert | replace | remove | clear",
        "edits": polyEditGuide, "index": "zero-based stack position for insert, replace and remove",
        "count": "edits to remove from index, default 1"
    ])
    static let shapeTopology = Operation("Inspect a shape's polygon mesh after its whole stack or its first upTo edits, and resolve a selection on it.",
                                         required: ["name"], [
        "name": "shape key", "upTo": "edits to apply, default all",
        "select": "optional PolySelector, e.g. {\"kind\":\"normal\",\"direction\":[0,1,0]}",
        "limit": "listed selected elements, 0...4096, default 64"
    ])
}

struct PolyStats: Encodable {
    let vertices, edges, faces, triangles, euler, shells, boundaryEdges, sharpEdges, creasedEdges: Int
    let closed: Bool
    let bounds: [V3]
    let area, volume: Float
    let parts: [Int]

    init(_ mesh: PolyMesh) {
        vertices = mesh.vertexCount
        edges = mesh.edgeCount
        faces = mesh.faceCount
        triangles = mesh.triangleCount
        euler = mesh.eulerCharacteristic
        shells = Set(mesh.shells()).count
        boundaryEdges = (0..<mesh.edgeCount).filter(mesh.isBoundary(edge:)).count
        sharpEdges = mesh.sharp.filter { $0 }.count
        creasedEdges = mesh.creases.filter { $0 > 0 }.count
        closed = mesh.isClosed
        bounds = mesh.faceCount == 0 ? [] : [mesh.bounds.low, mesh.bounds.high]
        area = mesh.area
        volume = mesh.isClosed ? mesh.volume : 0
        parts = Set(mesh.parts).sorted()
    }
}

extension AgentSession {
    func shapeSource(_ recipe: ShapeRecipe) throws -> Mesh? {
        guard let name = recipe.source else { return nil }
        guard let mesh = game.mesh(name) else { throw Fault("No mesh named \(name)", code: "notFound") }
        return mesh
    }

    func editedShape(_ name: String) throws -> ShapeRecipe {
        guard let recipe = game.shapes[name] else { throw Fault("No shape named \(name)", code: "notFound") }
        return recipe
    }

    func shapeEdits(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name"), action = try a.string("action")
        var recipe = try editedShape(name), stack = recipe.edits ?? []
        let given: [PolyEdit] = try a.patch("edits", nil) ?? []
        let index = try a.integer("index", default: action == "insert" ? stack.count : -1)
        func position(_ range: ClosedRange<Int>) throws -> Int {
            guard range.contains(index) else { throw Fault("index must be within \(range.lowerBound)...\(range.upperBound)") }
            return index
        }
        guard ["set", "append", "insert", "replace"].contains(action) == !given.isEmpty || action == "set" else {
            throw Fault(given.isEmpty ? "\(action) needs edits" : "\(action) takes no edits")
        }
        switch action {
        case "set": stack = given
        case "append": stack += given
        case "insert": stack.insert(contentsOf: given, at: try position(0...stack.count))
        case "replace":
            let i = try position(0...max(0, stack.count - 1))
            guard i < stack.count else { throw Fault("The stack is empty") }
            stack.replaceSubrange(i...i, with: given)
        case "remove":
            let i = try position(0...max(0, stack.count - 1)), count = try a.integer("count", default: 1)
            guard i < stack.count, count >= 1, i + count <= stack.count else { throw Fault("Nothing to remove there") }
            stack.removeSubrange(i..<i + count)
        case "clear": stack = []
        default: throw Fault("Use set, append, insert, replace, remove or clear")
        }
        recipe.edits = stack.isEmpty && recipe.kind != "mesh" && action == "clear" ? nil : stack
        try game.modelShape(recipe, as: name)
        let mesh = try recipe.polygons(source: shapeSource(recipe))
        struct Result: Encodable {
            let edits: Int
            let topology: PolyStats
        }
        return changed(Result(edits: stack.count, topology: PolyStats(mesh)))
    }

    func shapeTopology(_ a: Arguments) throws -> any Encodable {
        struct Picked: Encodable {
            let element: String
            let count: Int
            let indices: [Int]
            let positions: [V3]
            let bounds: [V3]
        }
        struct Report: Encodable {
            let edits: Int
            let applied: Int
            let topology: PolyStats
            let selection: Picked?
        }
        let recipe = try editedShape(a.string("name"))
        let total = recipe.edits?.count ?? 0, upTo = try a.integer("upTo", default: total)
        let limit = try a.integer("limit", default: 64)
        guard (0...4096).contains(limit) else { throw Fault("limit must be within 0...4096") }
        let mesh: PolyMesh
        do { mesh = try recipe.polygons(source: shapeSource(recipe), upTo: upTo) }
        catch let error as ModelingError { throw Fault(error.description) }
        var picked: Picked?
        if let selector: PolySelector = try a.patch("select", nil) {
            let s: PolySelection
            do { s = try mesh.select(selector) } catch let error as ModelingError { throw Fault(error.description) }
            let all = s.indices, points = all.map { mesh.position(of: s.element, $0) }
            let low = points.reduce(V3(repeating: .infinity)) { pointwiseMin($0, $1) }
            let high = points.reduce(V3(repeating: -.infinity)) { pointwiseMax($0, $1) }
            picked = Picked(element: s.element.rawValue, count: all.count, indices: Array(all.prefix(limit)),
                            positions: Array(points.prefix(limit)), bounds: points.isEmpty ? [] : [low, high])
        }
        return Report(edits: total, applied: upTo, topology: PolyStats(mesh), selection: picked)
    }

    /// N-gon OBJ of a shape's polygon mesh, with `g part<n>` groups.
    func polygonOBJ(_ a: Arguments) throws -> String {
        let recipe = try editedShape(a.string("name"))
        guard a.fields["part"] == nil, a.fields["animation"] == nil, a.fields["retarget"] == nil,
              a.fields["time"] == nil, a.fields["reach"] == nil else {
            throw Fault("polygons exports a shape as modeled; part, animation, retarget, reach and time do not apply")
        }
        do { return try recipe.polygons(source: shapeSource(recipe)).exportOBJ() }
        catch let error as ModelingError { throw Fault(error.description) }
    }
}
