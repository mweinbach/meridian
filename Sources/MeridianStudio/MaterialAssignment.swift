#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// The object's shared material and the per-object overrides layered on it.
/// Without a material, the Inspector's inline Material panel applies instead.
struct MaterialAssignmentPanel: View {
    @ObservedObject var editor: Editor
    let item: Entity

    var body: some View {
        GroupPanel("Shared material", "circle.hexagongrid", expanded: item.visualMaterial != nil) {
            HStack(spacing: 6) {
                if let key = item.visualMaterial { editor.swatch(key, size: 25) }
                choice("Material", value: item.visualMaterial, options: editor.materialChoices, fallback: "None · own surface") { key in
                    editor.assignMaterial(key, to: editor.selectedIDs.isEmpty ? [item.id] : editor.selectedIDs)
                }
            }
            if let key = item.visualMaterial { bound(key) } else {
                HStack {
                    Text("Drag a material from the library, or share this surface.").font(.system(size: 11)).foregroundStyle(Ink.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Save as material") { editor.openMaterial(editor.saveSelectionAsMaterial()) }.controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder private func bound(_ key: String) -> some View {
        let shared = editor.game.visualMaterialUsers(key).count
        let preset = editor.game.visualMaterials[key] == nil
        let resolved = editor.game.appearance(of: item)
        let id = AnimationTarget.entity(item.id)
        HStack(spacing: 6) {
            Text(preset ? "Built-in preset" : shared == 1 ? "Only this object" : "Shared by \(shared) objects")
                .font(.system(size: 11)).foregroundStyle(Ink.muted)
            Spacer()
            Button(preset ? "Copy to library" : "Edit") {
                if preset { editor.openMaterial(editor.makeMaterialUnique()) } else { editor.openMaterial(key) }
            }.help(preset ? "Copy the preset into the library, bound to this selection" : "Open \(key) in the material library")
            Menu {
                Button("Make Unique") { editor.openMaterial(editor.makeMaterialUnique()) }
                    .help("Give the selection its own copy, so edits no longer affect other objects")
                Button("Save as New Material") { editor.openMaterial(editor.saveSelectionAsMaterial()) }
                    .help("Fold this object's overrides into a new material and bind the selection to it")
                Divider()
                Button("Clear All Overrides") { editor.clearAllOverrides(on: editor.selectedIDs) }
                    .disabled(!MaterialField.allCases.contains { $0.isSet(on: item) })
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
        }.controlSize(.small)
        if let model = editor.game.model(item.mesh), model.parts.count > 1 {
            PartMaterials(editor: editor, item: item, model: model)
        }
        Text("Overrides").panelHeading().padding(.top, 4)
        overridden(.shading, item) {
            choice("Shader", value: item.shading?.rawValue, options: ShadingModel.allCases.map(\.rawValue),
                   fallback: "Material · \(resolved.shading?.rawValue ?? "standard")") { name in
                editor.modify { $0.shading = name.flatMap(ShadingModel.init(rawValue:)) }
            }
        }
        overridden(.color, item) {
            colorWell("Tint × material", item.color) { color in editor.modify { $0.color = color } }.keyable(editor, id, "color")
        }
        overridden(.metallic, item) {
            factorSlider(editor, "Metallic", resolved.metallic, label: "Set metallic") { editor.setPinned(.metallic, $0) }
                .keyable(editor, id, "metallic")
        }
        overridden(.roughness, item) {
            factorSlider(editor, "Roughness", resolved.roughness, label: "Set roughness") { editor.setPinned(.roughness, $0) }
                .keyable(editor, id, "roughness")
        }
        overridden(.emission, item) {
            vector("Added emission · linear RGB", D3(item.emission), ["R", "G", "B"]) { axis, value in
                editor.modify { $0.emission[axis] = Float(max(0, value)) }
            }.keyable(editor, id, "emission")
        }
        overridden(.emissionStrength, item) {
            factorSlider(editor, "Emission strength", resolved.emissionStrength ?? 1, maximum: 32, label: "Set emission strength") { v in
                editor.modify { $0.emissionStrength = v }
            }.keyable(editor, id, "emissionStrength")
        }
        ForEach([MaterialField.texture, .normalMap, .orm, .emissionMap], id: \.self) { field in
            overridden(field, item) { mapChoice(field, resolved: resolved) }
        }
        if resolved.texture != nil || editor.game.model(item.mesh) != nil {
            overridden(.alphaCutoff, item) {
                factorSlider(editor, "Cutout", resolved.alphaCutoff ?? 0, label: "Set cutout") { v in editor.modify { $0.alphaCutoff = v } }
                    .keyable(editor, id, "alphaCutoff")
            }
        }
        ForEach([MaterialField.uv, .physicalMaterial], id: \.self) { field in
            if field.isSet(on: item) {
                overridden(field, item) {
                    Text(field == .uv ? "Own UV mapping · see UV mapping" : "Own physical material · \(item.physicalMaterial ?? "")")
                        .font(.system(size: 11)).foregroundStyle(Ink.text).lineLimit(1)
                }
            }
        }
    }

    private func mapChoice(_ field: MaterialField, resolved: Entity) -> some View {
        let (label, kind, own, inherited): (String, String, String?, String?) = switch field {
        case .texture: ("Albedo", "texture", item.texture, editor.game.visualMaterial(named: item.visualMaterial ?? "")?.texture)
        case .normalMap: ("Normal", "normal", item.normalMap, editor.game.visualMaterial(named: item.visualMaterial ?? "")?.normalMap)
        case .orm: ("ORM", "orm", item.orm, editor.game.visualMaterial(named: item.visualMaterial ?? "")?.orm)
        case .emissionMap: ("Emission", "texture", item.emissionMap, editor.game.visualMaterial(named: item.visualMaterial ?? "")?.emissionMap)
        default: ("", "", nil, nil)
        }
        return choice(label, value: own, options: editor.game.meridianAssets.filter { $0.value.kind == kind }.keys.sorted(),
                      fallback: "Material · \(inherited ?? "none")") { key in
            editor.modify { e in
                switch field {
                case .texture: e.texture = key
                case .normalMap: e.normalMap = key
                case .orm: e.orm = key
                case .emissionMap: e.emissionMap = key
                default: break
                }
            }
        }
    }

    /// A field with a gold mark when it overrides the material and a button to clear it.
    private func overridden(_ field: MaterialField, _ item: Entity, @ViewBuilder _ content: () -> some View) -> some View {
        let set = field.isSet(on: item)
        return HStack(spacing: 4) {
            Circle().fill(set ? Ink.gold : .clear).frame(width: 5, height: 5)
                .help(set ? "Overrides the material" : "Follows the material")
            content()
            Button { editor.clearOverride(field, on: editor.selectedIDs.isEmpty ? [item.id] : editor.selectedIDs) } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Ink.muted.opacity(set ? 1 : 0.25))
            }.buttonStyle(.plain).disabled(!set).help("Clear the \(field.title.lowercased()) override")
                .accessibilityLabel("Clear \(field.title) override")
        }
    }
}

/// Assignment for several selected objects at once.
struct MultiMaterialPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let ids = editor.selectedIDs
        let common = editor.shared(\.visualMaterial)
        let mixed = ids.compactMap { editor.game.entities[$0]?.visualMaterial }.count > 0 && common == nil
        GroupPanel("Shared material", "circle.hexagongrid") {
            HStack(spacing: 6) {
                if let key = common ?? nil { editor.swatch(key, size: 25) }
                choice("Material", value: mixed ? "Mixed" : common ?? nil, options: editor.materialChoices,
                       fallback: "None · own surface") { key in editor.assignMaterial(key, to: ids) }
            }
            HStack {
                Spacer()
                Menu {
                    Button("Make Unique") { editor.openMaterial(editor.makeMaterialUnique()) }
                        .disabled(editor.entity?.visualMaterial == nil)
                        .help("One new copy shared by the selected objects that use the active object's material")
                    Button("Save Active as New Material") { editor.openMaterial(editor.saveSelectionAsMaterial()) }
                        .help("Make a material from the active object's look and bind the whole selection to it")
                    Divider()
                    Button("Clear All Overrides") { editor.clearAllOverrides(on: ids) }
                } label: {
                    Label("Material actions", systemImage: "ellipsis.circle")
                }.menuStyle(.button).controlSize(.small).fixedSize()
            }
        }
    }
}

extension Editor {
    /// Show a material in the library tab.
    func openMaterial(_ name: String?) {
        guard let name else { return }
        materialStudio.focused = name
        showingMission = false
        showingMaterials = true
    }

    /// Accept material and Asset Browser drags in the viewport. AppKit needs the view registered once.
    func enableMaterialDrops() {
        guard let viewport, MaterialDrop.editors.object(forKey: viewport) == nil else { return }
        MaterialDrop.editors.setObject(self, forKey: viewport)
        viewport.registerForDraggedTypes([.string, AssetDragPayload.pasteboardType])
    }

    /// Assign a dropped material to the object under a viewport point, in view coordinates.
    @discardableResult func dropMaterial(_ payload: String, at point: CGPoint, in size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let uv = V2(Float(point.x / size.width), Float(point.y / size.height))
        return dropMaterial(payload, on: game.pick(uv: uv, aspect: Float(size.width / size.height)))
    }
}

@MainActor enum MaterialDrop {
    static let editors = NSMapTable<StageView, Editor>.weakToWeakObjects()
}

extension StageView {
    private func materialPayload(_ info: NSDraggingInfo) -> String? {
        info.draggingPasteboard.string(forType: .string).flatMap { $0.hasPrefix(Editor.materialDragPrefix) ? $0 : nil }
    }

    private func assetPayload(_ info: NSDraggingInfo) -> AssetDragPayload? {
        AssetDragPayload.decode(from: info.draggingPasteboard)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let editor = MaterialDrop.editors.object(forKey: self), !editor.playing else { return [] }
        return (materialPayload(sender) != nil || assetPayload(sender) != nil) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let editor = MaterialDrop.editors.object(forKey: self) else { return false }
        let point = convert(sender.draggingLocation, from: nil)
        if let payload = materialPayload(sender) {
            return editor.dropMaterial(payload, at: point, in: bounds.size)
        }
        if let payload = assetPayload(sender) {
            return editor.dropAsset(payload, at: point, in: bounds.size)
        }
        return false
    }
}

extension View {
    /// Accept a material or Asset Browser payload dragged onto this object's row.
    func materialDrop(_ editor: Editor, id: String?) -> some View { modifier(MaterialRowDrop(editor: editor, id: id)) }
}

private struct MaterialRowDrop: ViewModifier {
    let editor: Editor
    let id: String?
    @State private var targeted = false

    func body(content: Content) -> some View {
        if let id {
            content
                .dropDestination(for: String.self) { items, _ in
                    items.contains { raw in
                        if editor.dropMaterial(raw, on: id) { return true }
                        if let payload = AssetDragPayload.decode(from: raw) {
                            return editor.dropAssetOnEntity(payload, entityID: id)
                        }
                        return false
                    }
                } isTargeted: { targeted = $0 }
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.mint, lineWidth: targeted ? 1.5 : 0))
        } else { content }
    }
}
#endif
