#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    /// Single meshes. Models have their own submenu to pick the primitive explicitly.
    var editableMeshSources: [String] {
        ["cube", "sphere"] + game.meridianAssets.filter { $0.value.kind == "mesh" }.keys.sorted()
    }

    /// Other shapes `key` may start from: the boolean operand rules, so a shape that reads `key`
    /// is never offered and no cycle can form.
    func shapeSources(for key: String) -> [String] {
        meshOperands(for: key).filter { game.shapes[$0] != nil && game.model($0) == nil }
    }

    /// A polygon-editable shape built from a mesh asset or primitive, placed as a new object.
    func createEditableMesh(from source: String, part: Int? = nil) {
        guard !playing, editableMeshSources.contains(source) || game.model(source) != nil else { return }
        let base = source.split(separator: "/").last.map(String.init) ?? source
        let key = name("Editable " + (base.prefix(1).uppercased() + base.dropFirst()), asset: true)
        edit("Add \(key)") { game in
            let recipe = game.model(source) == nil ? ShapeRecipe(kind: "mesh", source: source)
                : .modelPart(source, part: .index(part ?? 0))
            try game.modelShape(recipe, as: key)
            try insert(mesh: key)
        }
    }

    func setShape(_ key: String, _ recipe: ShapeRecipe) {
        edit { game in
            do { try game.modelShape(recipe, as: key) }
            catch let error as ModelingError { throw StudioError.message(error.description) }
        }
    }
}

/// The hierarchy's “Editable Mesh” submenu.
struct EditableMeshMenu: View {
    @ObservedObject var editor: Editor

    var body: some View {
        Menu("Editable Mesh") {
            ForEach(editor.editableMeshSources, id: \.self) { source in
                Button(source == "cube" || source == "sphere" ? source.capitalized : source) { editor.createEditableMesh(from: source) }
            }
            ForEach(editor.game.meshNames.filter { editor.game.model($0) != nil }, id: \.self) { source in
                if let model = editor.game.model(source) {
                    Menu(source) {
                        ForEach(model.parts.indices, id: \.self) { index in
                            let part = model.parts[index]
                            Button("\(index) · \(part.nodeName ?? part.materialName ?? "Unnamed")") {
                                editor.createEditableMesh(from: source, part: index)
                            }
                        }
                    }
                }
            }
        }.help("A shape that starts from a mesh and can carry a polygon edit stack")
    }
}

/// The source of a `"mesh"` shape recipe.
struct MeshSourceFields: View {
    let editor: Editor
    let key: String
    let recipe: ShapeRecipe

    var body: some View {
        if recipe.preserveModel == true, let source = recipe.source, let model = editor.game.model(source) {
            let part = try? recipe.modelPart(in: model)
            Text("\(source) · Part \(part ?? 0)").help("Use the part menu in edit mode to start a stack on a different part.")
        } else {
            choice("Source", value: recipe.source, options: editor.editableMeshSources + editor.shapeSources(for: key), optional: false) { source in
                guard let source, source != recipe.source else { return }
                var next = recipe
                next.source = source
                next.sourcePart = nil
                editor.setShape(key, next)
            }.help("Built-in cube or sphere, an OBJ mesh in the project, or another shape. The shape rebuilds when its source changes.")
        }
        if let edits = recipe.edits, !edits.isEmpty {
            Text("\(edits.count) polygon edit\(edits.count == 1 ? "" : "s") run on this source.")
                .font(.system(size: 10)).foregroundStyle(Ink.muted)
        }
    }
}

/// Auto-smooth angle: faces bent more than this meet at a hard edge.
struct SmoothingField: View {
    let editor: Editor
    let key: String
    let recipe: ShapeRecipe

    var body: some View {
        HStack {
            number("Smoothing · °", Double(recipe.smoothing ?? .pi / 6) * 180 / .pi) { degrees in
                guard (0...180).contains(degrees) else { editor.message = "Use a smoothing angle from 0° to 180°."; return }
                var next = recipe
                next.smoothing = Float(degrees * .pi / 180)
                editor.setShape(key, next)
            }
            GlyphButton("arrow.uturn.backward", "Restore the default 30° and, without edits, the original primitive") {
                var next = recipe
                next.smoothing = nil
                editor.setShape(key, next)
            }.disabled(recipe.smoothing == nil)
        }.help("Edges bent more than this angle render sharp. Setting it rebuilds a primitive as polygons; the default is 30°.")
    }
}
#endif
