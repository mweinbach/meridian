#if os(macOS)
import Foundation
import Meridian
import SwiftUI

/// Drafts use exactly the objects accepted by sculptForm.form and sculptMask.mask.selector.
/// Keep the incomplete text outside the scene, including while previewing a valid draft.
enum SculptRecipes {
    static let union = """
    {"kind":"union","children":[
      {"kind":"sphere","radius":0.4},
      {"kind":"box","size":[0.5,0.5,0.5],"position":[0.3,0,0]}
    ]}
    """

    static let bore = """
    {"kind":"subtract","children":[
      {"kind":"box","size":1},
      {"kind":"cylinder","radius":0.22,"height":1.5}
    ]}
    """

    static func mask(_ text: String, combine: SculptMask.Combine, invert: Bool) throws -> SculptAction {
        let selector = try JSONDecoder().decode(PolySelector.self, from: Data(text.utf8))
        try selector.validate()
        return .mask(SculptMask(.select, combine: combine, invert: invert, selector: selector))
    }
}

struct SculptRecipeText: View {
    @Binding var source: String
    let label: String

    var body: some View {
        TextEditor(text: $source)
            .font(.system(size: 11, design: .monospaced))
            .frame(minHeight: 98, maxHeight: 160)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Ink.muted.opacity(0.35)))
            .accessibilityLabel(label)
    }
}

struct SculptFormTreeSection: View {
    @ObservedObject var editor: Editor
    let draft: SculptFormDraft
    let tree: String

    var body: some View {
        HStack {
            Menu("Examples") {
                Button("Joined solids") { change(SculptRecipes.union) }
                Button("Box with a bore") { change(SculptRecipes.bore) }
            }
            Menu("Combine with shape") {
                ForEach(FormNode.groups, id: \.self) { kind in
                    Button(kind.capitalized) { append(kind) }
                }
            }
        }.controlSize(.small)
        SculptRecipeText(source: Binding(get: { tree }, set: { change($0) }), label: "Form node tree JSON")
        sculptNote("Choose a shape below to combine with this tree, or paste a FormNode. Child positions are local. The gizmo places the whole tree.")
    }

    private func change(_ text: String) {
        editor.endSculptPreview(apply: false)
        editor.changeSculptMode(store: false) { $0.form.tree = text }
    }

    private func append(_ kind: String) {
        do {
            let existing = try JSONDecoder().decode(FormNode.self, from: Data(tree.utf8))
            var other = draft.primitiveNode()
            other.position = V3(0.3, 0, 0)
            var group = FormNode(kind: kind)
            group.children = [existing, other]
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            change(String(decoding: try encoder.encode(group), as: UTF8.self))
        } catch { editor.report(error) }
    }
}

struct SculptSelectorSection: View {
    @ObservedObject var editor: Editor
    @State private var source = #"{"kind":"normal","direction":[0,1,0],"angle":0.8}"#
    @State private var combine = SculptMask.Combine.replace
    @State private var invert = false

    var body: some View {
        DisclosureGroup("Polygon selection") {
            VStack(alignment: .leading, spacing: 6) {
                Menu("Selector examples") {
                    Button("Upward faces") { source = #"{"kind":"normal","direction":[0,1,0],"angle":0.8}"# }
                    Button("Boundary") { source = #"{"kind":"boundary"}"# }
                    Button("Nearest vertices") { source = #"{"kind":"nearest","element":"vertex","point":[0,0,0],"count":8}"# }
                    Button("Grow selection") { source = #"{"kind":"grow","steps":2,"of":[{"kind":"boundary"}]}"# }
                }
                SculptRecipeText(source: $source, label: "PolySelector JSON")
                Picker("Combine", selection: $combine) {
                    ForEach(SculptMask.Combine.allCases, id: \.rawValue) { Text($0.rawValue.capitalized).tag($0) }
                }
                Toggle("Invert selection", isOn: $invert).toggleStyle(.checkbox)
                HStack {
                    Button("Preview") { run(preview: true) }
                    Button("Cancel") { editor.endSculptPreview(apply: false) }
                    Button("Apply") { run(preview: false) }
                }
                sculptNote("Edit or paste a PolySelector. Indices refer to the current level.")
            }.controlSize(.small)
        }
    }

    private func run(preview: Bool) {
        do {
            editor.endSculptPreview(apply: false)
            let action = try SculptRecipes.mask(source, combine: combine, invert: invert)
            if preview { editor.previewSculpt(action) }
            else { editor.sculptEdit("Mask polygon selection", action) }
        } catch { editor.report(error) }
    }
}
#endif
