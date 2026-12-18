import Foundation
import Meridian

extension Catalog {
    static let polyEditGuide = "polygon modeling steps, each {kind, select?, ...}; kinds " + PolyEdit.kinds.joined(separator: ", ")
        + ". select is a PolySelector {kind, element?, ...}: " + PolySelector.kinds.joined(separator: ", ")
        + ". disabled: true keeps an entry in place but skips it. Field meanings per kind are in Docs/PolygonModeling.md."
    static let shapeEdits = Operation("Change the polygon modeling stack of a shape and rebuild it. Returns the stack length and topology.",
                                      required: ["name", "action"], [
        "name": "shape key", "action": "set | append | insert | replace | remove | clear | disable | enable | apply",
        "edits": polyEditGuide, "index": "zero-based stack position for insert, replace, remove, disable and enable",
        "count": "edits to remove from index, default 1",
        "upTo": "apply: entries to apply from the start, default all. Their result becomes the shape's base polygons, losslessly, and they leave the stack."
    ])
    static let stackActions = ["set", "append", "insert", "replace", "remove", "clear", "disable", "enable", "apply"]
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
    func editedShape(_ name: String) throws -> ShapeRecipe {
        guard let recipe = game.shapes[name] else {
            if game.model(name) != nil || game.mesh(name) != nil {
                throw Fault("\(name) is a model or mesh asset, not a shape. Polygon edits and texture layouts work on shapes: make one with "
                    + "{\"op\":\"shape\",\"name\":\"\(name)Shape\",\"kind\":\"mesh\",\"source\":\"\(name)\"} and use that name", code: "notFound")
            }
            throw Fault("No shape named \(name)", code: "notFound")
        }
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
        if action == "apply" { return try applyShapeEdits(name, a) }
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
        case "disable", "enable":
            let i = try position(0...max(0, stack.count - 1))
            guard i < stack.count else { throw Fault("The stack is empty") }
            stack[i].disabled = action == "disable"
        default: throw Fault("Use " + Catalog.stackActions.joined(separator: ", "))
        }
        recipe.edits = stack.isEmpty && recipe.kind != "mesh" && action == "clear" ? nil : stack
        try game.modelShape(recipe, as: name)
        let mesh = try game.shapePolygons(name)
        struct UVSummary: Encodable {
            let islands: Int
            let stretch: Double
            let coverage: Double
            let overlap: Double
            let flipped: Int
            let outside: Int
        }
        struct Result: Encodable {
            let edits: Int
            let topology: PolyStats
            var uv: UVSummary?
        }
        var result = Result(edits: stack.count, topology: PolyStats(mesh))
        if let unwrap = given.last(where: { $0.kind == "uvUnwrap" || $0.kind == "unwrap" }),
           let metrics = try? mesh.uvLayout(resolution: unwrap.modifier.resolution ?? 1024) {
            result.uv = UVSummary(islands: metrics.islands, stretch: metrics.stretch, coverage: metrics.coverage,
                                  overlap: metrics.overlap, flipped: metrics.flipped, outside: metrics.outside)
        }
        return changed(result)
    }

    /// Bake the first `upTo` entries into the shape's base polygons.
    private func applyShapeEdits(_ name: String, _ a: Arguments) throws -> any Encodable {
        let recipe = try editedShape(name), total = recipe.edits?.count ?? 0
        let upTo = try a.integer("upTo", default: total)
        guard (0...total).contains(upTo) else { throw Fault("upTo must be within 0...\(total)") }
        do { try game.applyShapeEdits(name, upTo: upTo) } catch let error as ModelingError { throw Fault(error.description) }
        struct Result: Encodable {
            let edits, applied: Int
            let topology: PolyStats
        }
        return changed(Result(edits: total - upTo, applied: upTo, topology: PolyStats(try game.shapePolygons(name))))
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
        let name = try a.string("name"), recipe = try editedShape(name)
        let total = recipe.edits?.count ?? 0, upTo = try a.integer("upTo", default: total)
        let limit = try a.integer("limit", default: 64)
        guard (0...4096).contains(limit) else { throw Fault("limit must be within 0...4096") }
        let mesh: PolyMesh
        do { mesh = try game.shapePolygons(name, upTo: upTo) }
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
        let name = try a.string("name")
        _ = try editedShape(name)
        guard a.fields["part"] == nil, a.fields["animation"] == nil, a.fields["retarget"] == nil,
              a.fields["time"] == nil, a.fields["reach"] == nil else {
            throw Fault("polygons exports a shape as modeled; part, animation, retarget, reach and time do not apply")
        }
        do { return try game.shapePolygons(name).exportOBJ() }
        catch let error as ModelingError { throw Fault(error.description) }
    }
}
