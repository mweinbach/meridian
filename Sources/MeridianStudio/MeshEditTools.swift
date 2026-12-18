#if os(macOS)
import Foundation
import Meridian

/// One entry of the edit-mode tool list. The list is data: a tool joins it by appending to `all`.
@MainActor struct MeshTool: Identifiable {
    enum Group: String, CaseIterable {
        case build = "Build", cut = "Cut", join = "Join", remove = "Remove", normals = "Normals"
        case shading = "Shading", generate = "Generate", modifiers = "Modifiers", uv = "UV", retopology = "Retopology"
    }
    nonisolated let id: String
    let title: String
    let symbol: String
    /// Shortcut shown beside the tool; empty when it has none.
    let keys: String
    let group: Group
    let run: @MainActor (Editor) -> Void

    init(_ id: String, _ title: String, keys: String = "", symbol: String? = nil, in group: Group, run: @escaping @MainActor (Editor) -> Void) {
        self.id = id
        self.title = title
        self.symbol = symbol ?? PolyEdit.symbols[id] ?? "square.dashed"
        self.keys = keys
        self.group = group
        self.run = run
    }

    /// An edit applied at once, with values the adjust panel can change afterwards. `whole`
    /// lets it run with nothing selected, on the whole mesh.
    static func edit(_ kind: String, id: String? = nil, _ title: String? = nil, keys: String = "", in group: Group, whole: Bool = false,
                     _ configure: @escaping @MainActor (inout PolyEdit, MeshEdit) -> Void = { _, _ in }) -> MeshTool {
        MeshTool(id ?? kind, title ?? PolyEdit.titles[kind] ?? kind, keys: keys, symbol: PolyEdit.symbols[kind], in: group) {
            $0.runMeshEdit(kind, needs: whole ? nil : "Select part of the mesh first.", configure)
        }
    }

    /// A tool adjusted in the viewport before it commits.
    static func modal(_ tool: MeshOperation.Tool, keys: String, in group: Group) -> MeshTool {
        MeshTool(tool.kind, tool.rawValue, keys: keys, in: group) { editor in
            editor.focusViewport()
            editor.beginMeshOperation(tool)
        }
    }

    static var all: [MeshTool] = [
        .modal(.extrude, keys: "E", in: .build),
        .modal(.inset, keys: "I", in: .build),
        .modal(.bevel, keys: "⌘B", in: .build),
        .modal(.loopCut, keys: "⌘R", in: .cut),
        .modal(.knife, keys: "K", in: .cut),
        .modal(.bisect, keys: "⇧K", in: .cut),
        .modal(.slide, keys: "G G", in: .cut),
        .edit("subdivideEdges", in: .cut) { edit, _ in edit.count = 1 },
        .edit("rip", keys: "V", in: .cut),
        .edit("split", keys: "Y", in: .cut),
        .edit("fill", keys: "F", in: .join),
        .edit("gridFill", in: .join),
        .edit("bridge", in: .join) { edit, _ in edit.count = 1 },
        .edit("merge", keys: "M", in: .join) { edit, _ in edit.mode = "center" },
        .edit("trisToQuads", in: .join, whole: true),
        .edit("triangulate", keys: "⌘T", in: .join, whole: true),
        .edit("delete", keys: "X", in: .remove),
        .edit("dissolve", keys: "⌃X", in: .remove),
        .edit("flip", keys: "N", in: .normals, whole: true),
        .edit("recalculateNormals", "Recalculate", keys: "⇧N", in: .normals, whole: true) { edit, _ in edit.mode = "outside" },
        .edit("sharp", in: .shading) { edit, _ in edit.mode = "mark" },
        .edit("sharp", id: "sharpClear", "Clear sharp", in: .shading) { edit, _ in edit.mode = "clear" },
        .edit("crease", in: .shading) { edit, _ in edit.amount = 1 },
        .edit("autoSmooth", in: .shading, whole: true) { edit, _ in edit.angle = .pi / 6 },
        .edit("part", in: .shading) { edit, session in edit.part = (session.mesh.parts.max() ?? 0) + 1 },
        .edit("subdivide", in: .generate, whole: true) { edit, _ in edit.count = 1 },
        .edit("mirror", in: .generate, whole: true) { edit, _ in edit.axis = "x" },
        .edit("array", in: .generate, whole: true) { edit, session in
            let bounds = session.mesh.bounds
            edit.count = 2
            edit.offset = V3(max(0.01, bounds.high.x - bounds.low.x), 0, 0)
        },
        .edit("solidify", in: .generate, whole: true) { edit, _ in edit.amount = 0.1 },
    ] + modifiers + uvTools + retopology

    static func named(_ id: String) -> MeshTool? { all.first { $0.id == id } }
}

extension Editor {
    func runMeshTool(_ id: String) {
        guard meshSession?.operation == nil, let tool = MeshTool.named(id) else { return }
        tool.run(self)
    }
}
#endif
