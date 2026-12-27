import Foundation
import Meridian

extension Catalog {
    static let sketchGuide = """
        Sketch kind: {unit:mm|cm|m|in|ft,plane:xy|xz|yz,points:[[u,v],...],feature:extrude|revolve|sweep,constraints:[],
        path?:[point indices],size?:depth or sweep radius,hole?:{center:point index,radius:string},segments?:12...256}.
        Dimensions are strings such as "2 in". A constraint is {kind,points:[indices],value?}: fixed (1 point),
        coincident/horizontal/vertical/length (2, length needs value), parallel/perpendicular (4). See Docs/Sketches.md.
        """
    static let sketchInput = Operation(sketchGuide, required: ["unit", "plane", "points", "feature", "constraints"], [
        "unit": "coordinate unit", "plane": "local plane", "points": "2…64 coordinate pairs",
        "feature": "solid operation", "constraints": "driving constraints", "size": "depth or sweep radius",
        "hole": "circular through-hole", "path": "ordered point indices", "segments": "round section resolution"
    ])
    static let sketchInfo = Operation("Read seeds, solved points, constraint status, instances and final solid topology in meters. Optionally test a snap.", required: ["name"], [
        "name": "sketch shape key", "snap": "{position:[u,v],grid:string,tolerance:string,excluding?:point index} in sketch units"
    ])
    static let sketchEdit = Operation("Regenerate one shared sketch, preserving downstream edits and placements. Give a dimension and value, or a replacement sketch. Read sketchInfo first.",
                                      required: ["name"], [
        "name": "sketch shape key", "dimension": "size, radius, or a zero-based length constraint index as a string",
        "value": "new dimension, e.g. 0.25 in", "sketch": sketchGuide
    ])
    static let exportSTL = Operation("Write a checked watertight, outward-oriented mesh in local coordinates as binary STL. Choose the same units in the slicer.",
                                     required: ["name", "path"], [
        "name": "mesh or shape key", "path": "*.stl", "unit": "mm (default), cm, m, in or ft"
    ])

    static func sketchParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        let type: String
        switch (operation, name) {
        case ("shape", "sketch"), ("sketchEdit", "sketch"), ("sketchInfo", "snap"): type = "object"
        case ("sketchEdit", "value"), ("sketchEdit", "dimension"), ("exportSTL", "unit"): type = "string"
        default: return nil
        }
        return .object(["type": .string(type), "description": .string(description)])
    }
}

extension AgentSession {
    func sketchCommand(_ op: String, _ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        if op == "exportSTL" {
            guard let unit = try SketchUnit(rawValue: a.string("unit", default: "mm")) else { throw Fault("Choose mm, cm, m, in or ft") }
            guard let mesh = game.mesh(name) else { throw Fault("No mesh named \(name)", code: "notFound") }
            let path = try a.string("path"), url = try file(path, suffix: ".stl")
            let data = try mesh.exportSTL(unit: unit)
            try data.write(to: url, options: .atomic)
            return ["path": path, "unit": unit.rawValue]
        }
        var recipe = try editedShape(name)
        guard var sketch = recipe.sketch else { throw Fault("\(name) has no live sketch") }
        if op == "sketchEdit" {
            if let replacement: SolidSketch = try a.patch("sketch", nil, schema: Catalog.sketchInput) {
                guard a.fields["dimension"] == nil, a.fields["value"] == nil else { throw Fault("Supply sketch or dimension and value") }
                sketch = replacement
            } else {
                let dimension = try a.string("dimension"), value = try a.string("value")
                switch dimension {
                case "size" where sketch.feature != .revolve: sketch.size = value
                case "radius" where sketch.hole != nil: sketch.hole?.radius = value
                default:
                    guard let index = Int(dimension), sketch.constraints.indices.contains(index),
                          sketch.constraints[index].kind == .length else {
                        throw Fault("Choose size, an existing hole's radius or a length constraint index from sketchInfo")
                    }
                    sketch.constraints[index].value = value
                }
            }
            recipe.sketch = sketch
            try game.modelShape(recipe, as: name)
            return changed(sketch)
        }
        struct Query: Decodable {
            let position: V2
            let grid, tolerance: String
            let excluding: Int?
        }
        struct Hit: Encodable {
            let point: V2
            let target: SolidSketch.Snap
        }
        struct Report: Encodable {
            let sketch: SolidSketch
            let solved: SketchSolution
            let status: String
            let users: [String]
            let topology: MeshRepairReport
            let snap: Hit?
        }
        var hit: Hit?
        if let query: Query = try a.patch("snap", nil) {
            let grid = Float(try sketch.unit.dimension(query.grid))
            let tolerance = Float(try sketch.unit.dimension(query.tolerance))
            let result = try sketch.snap(query.position, grid: grid, tolerance: tolerance, excluding: query.excluding)
            hit = Hit(point: result.point, target: result.target)
        }
        guard let mesh = game.mesh(name) else { throw Fault("No mesh named \(name)", code: "notFound") }
        let solved = try sketch.solve()
        return Report(sketch: sketch, solved: solved, status: solved.status, users: game.meshUsers(of: name),
                      topology: try mesh.checkWatertight(), snap: hit)
    }
}
