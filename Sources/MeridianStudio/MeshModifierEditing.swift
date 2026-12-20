#if os(macOS)
import Foundation
import Meridian

extension MeshEdit {
    /// Why an entry is skipped, or why the last change to it was refused.
    func problem(_ index: Int) -> String? {
        problems[index] ?? refused.flatMap { $0.index == index ? $0.message : nil }
    }

    /// Where the selection sits, which way its faces point and how big it is; the whole mesh
    /// when nothing is selected. Modifier tools place their first values from it.
    var selectionFrame: (center: V3, normal: V3, size: Float) {
        let faces = selection.isEmpty ? [] : mesh.converting(selection, to: .face).indices
        let vertices = selection.isEmpty ? Array(0..<mesh.vertexCount) : mesh.converting(selection, to: .vertex).indices
        let points = vertices.map { mesh.positions[$0] }
        guard !points.isEmpty else { return (.zero, V3(0, 1, 0), 1) }
        let low = points.reduce(points[0]) { pointwiseMin($0, $1) }, high = points.reduce(points[0]) { pointwiseMax($0, $1) }
        let sum = faces.reduce(V3.zero) { $0 + mesh.faceNormal($1) }
        let size = max(high.x - low.x, high.y - low.y, high.z - low.z)
        return (points.reduce(.zero, +) / Float(points.count), length(sum) > 1e-6 ? normalized(sum) : V3(0, 1, 0), size > 0 ? size : 1)
    }
}

extension Editor {
    /// Assets a boolean in `key`'s stack may read: shapes, meshes and models, never `key`
    /// itself nor a shape that already reads it, since either would close a cycle.
    func meshOperands(for key: String) -> [String] {
        let readers = Set(game.shapeDependants(of: key))
        return game.meshNames.filter { name in
            name != key && !readers.contains(name) && game.groom(name) == nil && game.shapes[name]?.kind != "hair"
        }
    }

    /// The mesh a recipe shows in edit mode. When the stack fails, each entry runs on its own:
    /// one that throws is skipped and keeps the core's message, so the rest still shows.
    /// Only a base shape that cannot build fails the whole preview.
    func meshPreview(_ recipe: ShapeRecipe, upTo count: Int? = nil) throws -> (mesh: PolyMesh, problems: [Int: String]) {
        if let mesh = try? game.polygons(of: recipe, upTo: count) { return (mesh, [:]) }
        var base = recipe
        base.edits = []
        var mesh = try game.polygons(of: base), problems = [Int: String]()
        for (index, edit) in (recipe.edits ?? []).prefix(count ?? .max).enumerated() {
            var single = base
            single.edits = [edit]
            do { mesh = try mesh.applying(edit, inputs: game.modifierInputs(of: single)) }
            catch { problems[index] = Self.entryMessage(error) }
        }
        return (mesh, problems)
    }

    /// The core's message without the "Edit 3 (boolean): " prefix the row already shows.
    static func entryMessage(_ error: Error) -> String {
        entryMessage((error as? LocalizedError)?.errorDescription ?? String(describing: error))
    }

    static func entryMessage(_ text: String) -> String {
        guard let range = text.range(of: #"^Edit \d+ \([A-Za-z]+\): "#, options: .regularExpression) else { return text }
        return String(text[range.upperBound...])
    }

    /// Append a boolean that reads the first shape, mesh or model it may, placed at the
    /// mesh's top corner at half its size so the cut shows at once. With nothing to read it
    /// says so and the stack is left alone; a boolean is never added without an operand.
    func addMeshBoolean() {
        guard let session = meshSession, session.operation == nil else { return }
        let choices = meshOperands(for: session.key)
        guard let operand = choices.first(where: { game.shapes[$0] != nil }) ?? choices.first else {
            message = "A boolean needs another shape, mesh or model in the scene to combine with."
            return
        }
        var edit = PolyEdit(kind: "boolean")
        edit.modifier.operand = operand
        let own = session.mesh.bounds, other = operandBounds(operand)
        let extent = { (b: (low: V3, high: V3)) in max(b.high.x - b.low.x, b.high.y - b.low.y, b.high.z - b.low.z) }
        let ratio = 0.5 * extent(own) / max(1e-3, extent(other))
        edit.offset = own.high - (other.low + other.high) / 2 * ratio
        if abs(ratio - 1) > 1e-4 { edit.scale = V3(repeating: min(1e6, max(1e-3, ratio))) }
        applyMeshEdit(edit)
    }

    /// A shrinkwrap onto the built-in sphere when it can be read, else the first other mesh,
    /// placed over the mesh at its size so the wrap visibly rounds it.
    func addMeshShrinkwrap() {
        guard let session = meshSession, session.operation == nil else { return }
        let choices = meshOperands(for: session.key)
        guard let operand = choices.contains("sphere") ? "sphere" : choices.first else {
            message = "A shrinkwrap needs another shape, mesh or model in the scene to wrap onto."
            return
        }
        let own = session.mesh.bounds, other = operandBounds(operand)
        let extent = { (b: (low: V3, high: V3)) in max(b.high.x - b.low.x, b.high.y - b.low.y, b.high.z - b.low.z) }
        let ratio = min(1e6, max(1e-3, extent(own) / max(1e-3, extent(other))))
        runMeshEdit("shrinkwrap", needs: nil) { edit, _ in
            edit.modifier.operand = operand
            edit.offset = (own.low + own.high) / 2 - (other.low + other.high) / 2 * ratio
            if abs(ratio - 1) > 1e-4 { edit.scale = V3(repeating: ratio) }
        }
    }

    /// A multires entry that reads the first multires sculpt whose cage has this mesh's topology,
    /// so the detail sculpted on it rides on the shape. Without one it says how to make one.
    func addMeshMultires() {
        guard let session = meshSession, session.operation == nil else { return }
        let mesh = session.mesh
        guard let name = game.multiresSculpts.keys.sorted().first(where: { name in
            let cage = game.multiresSculpts[name]!.cage
            return cage.vertexCount == mesh.vertexCount && cage.faceStart == mesh.faceStart && cage.corners == mesh.corners
        }) else {
            message = "A multires entry needs a multires sculpt made from this mesh; subdivide one in Sculpt mode first."
            return
        }
        var edit = PolyEdit(kind: "multires")
        edit.modifier.sculpt = name
        applyMeshEdit(edit)
    }

    func meshCurves(for key: String) -> [String] {
        let readers = Set(game.shapeDependants(of: key))
        return game.shapes.keys.sorted().filter { name in
            name != key && !readers.contains(name) && game.shapes[name]?.kind == "curve"
        }
    }

    func addMeshExtrudeAlongPath() {
        guard let session = meshSession, session.operation == nil else { return }
        guard let curve = meshCurves(for: session.key).first else {
            message = "Extrude along curve needs a curve shape in the scene."
            return
        }
        runMeshEdit("extrudeAlongPath", needs: "Select faces to extrude along the curve.") { edit, _ in
            edit.modifier.curve = curve
            edit.modifier.steps = 16
        }
    }

    private func operandBounds(_ name: String) -> (low: V3, high: V3) {
        let points = (game.mesh(name).map { [$0] } ?? game.model(name)?.parts.map(\.mesh) ?? []).flatMap { $0.vertices.map(\.position) }
        guard let first = points.first else { return (V3(repeating: -0.5), V3(repeating: 0.5)) }
        return points.reduce((first, first)) { (pointwiseMin($0.0, $1), pointwiseMax($0.1, $1)) }
    }

    /// Unwrap seams from the selected edges, as vertex pairs of the mesh the unwrap reads.
    /// Unwrapping keeps every vertex number, so the mesh shown right before or right after
    /// the unwrap numbers its vertices the same; from any other point it says how to get there.
    func setUnwrapSeams(_ index: Int) {
        guard let session = meshSession, session.edits.indices.contains(index), session.edits[index].kind == "unwrap" else { return }
        guard session.shown == index || session.shown == index + 1 else {
            message = "Roll back to this unwrap to pick its seams on the mesh it reads."
            return
        }
        let edges = session.mesh.converting(session.selection, to: .edge).indices
        guard session.element == .edge, !edges.isEmpty else { message = "Select the seam edges first."; return }
        let pairs = edges.map { session.mesh.edgeVertices($0) }.map { [$0.0, $0.1] }
        changeMeshEdit(index) { $0.modifier.seams = pairs }
    }
}
#endif

#if os(macOS)
extension MeshTool {
    /// The modifier kinds, each with first values that validate and visibly change a plain box.
    /// Spin and extrude along need a selection; deform, displace and limited dissolve act on
    /// the selection or else the whole mesh; the rest always act on the whole mesh.
    static let modifiers: [MeshTool] = [
        MeshTool("boolean", PolyEdit.titles["boolean"]!, in: .modifiers) { $0.addMeshBoolean() },
        .edit("decimate", in: .modifiers, whole: true) { edit, _ in edit.modifier.ratio = 0.5 },
        .edit("repair", in: .modifiers, whole: true),
        .edit("voxelRemesh", in: .modifiers, whole: true) { edit, _ in edit.modifier.resolution = 32 },
        .edit("unwrap", in: .modifiers, whole: true) { edit, session in
            // Selected edges become seams; a face or vertex selection says nothing about seams.
            edit.select = session.element == .edge ? session.selector : nil
        },
        .edit("limitedDissolve", in: .modifiers, whole: true),
        // Selected edges become guide lines; selected faces or vertices get finer quads.
        .edit("quadRemesh", in: .modifiers, whole: true) { edit, session in
            edit.count = 600
            if edit.select != nil, session.element != .edge { edit.amount = 2 }
        },
        .edit("spin", in: .modifiers) { edit, session in
            // A quarter turn about an axis in the faces' plane, just past the selection's side.
            let frame = session.selectionFrame, n = frame.normal
            let axis = abs(n.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0)
            let side = normalized(cross(axis - n * dot(axis, n), n))
            edit.normal = normalized(axis - n * dot(axis, n))
            edit.pivot = frame.center + side * frame.size
            edit.modifier.sweep = .pi / 2
            edit.count = 8
        },
        .edit("extrudeAlong", in: .modifiers) { edit, session in
            let frame = session.selectionFrame, n = frame.normal
            let across = normalized(cross(n, abs(n.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0)))
            edit.modifier.path = [.zero, n * frame.size, n * (frame.size * 1.5) + across * (frame.size * 0.5)]
        },
        MeshTool("extrudeAlongPath", PolyEdit.titles["extrudeAlongPath"]!, symbol: PolyEdit.symbols["extrudeAlongPath"], in: .modifiers) {
            $0.addMeshExtrudeAlongPath()
        },
        .edit("deform", in: .modifiers, whole: true) { edit, _ in
            edit.mode = "twist"
            edit.axis = "y"
            edit.modifier.sweep = .pi / 4
        },
        .edit("displace", in: .modifiers, whole: true) { edit, session in
            let size = session.selectionFrame.size
            edit.amount = 0.1 * size
            edit.modifier.size = 0.5 * size
        },
        MeshTool("shrinkwrap", PolyEdit.titles["shrinkwrap"]!, symbol: PolyEdit.symbols["shrinkwrap"], in: .modifiers) {
            $0.addMeshShrinkwrap()
        },
        MeshTool("multires", PolyEdit.titles["multires"]!, symbol: PolyEdit.symbols["multires"], in: .modifiers) {
            $0.addMeshMultires()
        },
        .edit("smooth", in: .modifiers, whole: true) { edit, _ in edit.count = 4 },
        .edit("lattice", in: .modifiers, whole: true) { edit, session in
            // Pull the top four of eight control points in by a quarter: a taper.
            let size = session.selectionFrame.size * 0.25
            edit.modifier.grid = [2, 2, 2]
            edit.modifier.offsets = (0..<8).map { n in
                let i = n % 2, j = n / 2 % 2, k = n / 4
                return j == 0 ? .zero : V3(i == 0 ? size : -size, 0, k == 0 ? size : -size)
            }
        },
        .edit("curveDeform", in: .modifiers, whole: true) { edit, session in
            let frame = session.selectionFrame, s = frame.size
            edit.modifier.path = [frame.center - V3(s, 0, 0), frame.center + V3(0, 0.5 * s, 0), frame.center + V3(s, 0, 0)]
        },
        .edit("cast", in: .modifiers, whole: true) { edit, _ in edit.mode = "sphere" },
        .edit("wireframe", in: .modifiers, whole: true) { edit, session in edit.amount = 0.04 * session.selectionFrame.size },
        .edit("weld", in: .modifiers, whole: true),
        .edit("screw", in: .modifiers) { edit, session in
            // One turn about an axis in the faces' plane, just past the selection's side, rising its size.
            let frame = session.selectionFrame, n = frame.normal
            let axis = abs(n.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0)
            let side = normalized(cross(axis - n * dot(axis, n), n))
            edit.normal = normalized(axis - n * dot(axis, n))
            edit.pivot = frame.center + side * frame.size
            edit.amount = frame.size * 2
            edit.count = 24
        },
        .edit("weightedNormals", in: .modifiers, whole: true),
        .edit("edgeSplit", in: .modifiers, whole: true),
        .edit("mask", in: .modifiers),
        .edit("selection", in: .modifiers) { edit, session in edit.modifier.name = "Selection \(session.edits.count + 1)" },
    ]
}
#endif
