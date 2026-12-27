#if os(macOS)
import AppKit
import Meridian
import SwiftUI

struct HUDPanel: View {
    @ObservedObject var editor: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String?
    @State private var format = 0
    @State private var showAll = true

    private var display: HUDViewport {
        switch format {
        case 1: HUDViewport(size: V2(1024, 768))
        case 2: HUDViewport(size: V2(390, 844), topLeft: V2(0, 48), bottomRight: V2(0, 32))
        default: HUDViewport(size: V2(1152, 648))
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Game HUD").font(.headline)
                Button("Undo", action: editor.undo).disabled(!editor.canUndo)
                Button("Redo", action: editor.redo).disabled(!editor.canRedo)
                Spacer()
                Picker("Preview", selection: $format) {
                    Text("16:9").tag(0)
                    Text("4:3").tag(1)
                    Text("Phone").tag(2)
                }.pickerStyle(.segmented).frame(width: 225)
                Toggle("Show all layers", isOn: $showAll)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Divider()
            HStack(spacing: 14) {
                layers.frame(width: 145)
                HUDCanvas(editor: editor, selection: $selection, viewport: display, showAll: showAll)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let hud = editor.game.hud {
                            Text("Safe area").panelHeading()
                            number("Margin", Double(hud.margin)) { n in editor.editHUD("HUD margin") { $0.margin = Float(n) } }
                            number("Scale", Double(hud.scale)) { n in editor.editHUD("HUD scale") { $0.scale = Float(n) } }
                            if let layer = hud.widgets.first(where: { $0.id == selection }) {
                                Divider()
                                HUDInspector(editor: editor, layer: layer, selection: $selection).id(layer.id)
                            } else {
                                Text("Select a layer in the list or canvas.").foregroundStyle(Ink.muted)
                            }
                        }
                    }.padding(.trailing, 6)
                }.frame(width: 233)
            }
            if let message = editor.message {
                Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(3)
            }
            Text("Drag to position. The dotted line marks the safe area. Close this window and press Play to test input.")
                .foregroundStyle(Ink.muted).font(.callout)
        }
        .padding(16)
        .frame(minWidth: 830, idealWidth: 990, minHeight: 520, idealHeight: 590)
        .onAppear { selection = editor.game.hud?.widgets.first?.id }
        .disabled(editor.playing)
    }

    private var layers: some View {
        let widgets = editor.game.hud?.widgets ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Menu("Add layer") {
                if widgets.isEmpty {
                    Button("Objective card and prompts") {
                        editor.addObjectiveHUD()
                        selection = editor.game.hud?.widgets.first?.id
                    }.disabled(editor.game.mission == nil)
                    Divider()
                }
                ForEach(HUDWidget.Kind.allCases, id: \.self) { kind in
                    Button(kind.rawValue.capitalized) { selection = editor.addHUDWidget(kind) ?? selection }
                        .disabled((kind == .menu && widgets.contains { $0.kind == .menu }) ||
                            (kind == .image && (editor.game.textureNames.isEmpty ||
                                               widgets.filter { $0.kind == .image }.count == 8)))
                }
            }.disabled(widgets.count == 64)
            List(selection: $selection) {
                ForEach(widgets) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.id).lineLimit(1)
                        Text(item.kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                    }.tag(item.id)
                }
            }.listStyle(.plain)
            if let i = widgets.firstIndex(where: { $0.id == selection }) {
                HStack {
                    Button { move(i, -1) } label: { Image(systemName: "arrow.up") }.disabled(i == 0)
                    Button { move(i, 1) } label: { Image(systemName: "arrow.down") }.disabled(i + 1 == widgets.count)
                    Spacer()
                    Button(role: .destructive) {
                        editor.editHUD("Remove HUD layer") { $0.widgets.removeAll { $0.id == selection } }
                        selection = editor.game.hud?.widgets.first?.id
                    } label: { Image(systemName: "trash") }
                }
            }
            if !widgets.isEmpty {
                Button("Use built-in HUD") {
                    editor.editHUD("Restore built-in HUD") { $0.widgets.removeAll() }
                    selection = nil
                }
            }
            Text("Images use scene textures. The menu draws above all other layers. Add a prompt bound to openMenu to reopen it by touch.")
                .foregroundStyle(Ink.muted).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func move(_ i: Int, _ by: Int) {
        editor.editHUD("Reorder HUD") { $0.widgets.swapAt(i, i + by) }
    }
}

private struct HUDInspector: View {
    @ObservedObject var editor: Editor
    let layer: HUDWidget
    @Binding var selection: String?

    private func value<T>(_ key: WritableKeyPath<HUDWidget, T>) -> Binding<T> {
        Binding(get: { layer[keyPath: key] }, set: { next in
            editor.editHUDWidget(layer.id) { $0[keyPath: key] = next }
        })
    }

    private func field(_ label: String, _ text: String, set: @escaping (String) -> Void) -> some View {
        HStack {
            Text(label).foregroundStyle(Ink.muted)
            Entry(value: text, numeric: false, fieldLabel: label, submit: set)
                .padding(6).well()
        }
    }

    private func options<T: CaseIterable & RawRepresentable & Hashable>(_ label: String, _ selection: Binding<T>) -> some View
        where T.RawValue == String {
        Picker(label, selection: selection) {
            ForEach(Array(T.allCases), id: \.self) { Text($0.rawValue).tag($0) }
        }
    }

    var body: some View {
        Group {
            Text(layer.kind.rawValue.capitalized).panelHeading()
            field("ID", layer.id) { name in
                editor.editHUDWidget(layer.id) { $0.id = name }
                if editor.game.hud?.widgets.contains(where: { $0.id == layer.id }) == false { selection = name }
            }
            options("Anchor", value(\.anchor))
            options("Show", value(\.visibility))
            number("X", Double(layer.offset.x)) { n in editor.editHUDWidget(layer.id) { $0.offset.x = Float(n) } }
            number("Y", Double(layer.offset.y)) { n in editor.editHUDWidget(layer.id) { $0.offset.y = Float(n) } }
            number("Width", Double(layer.size.x)) { n in editor.editHUDWidget(layer.id) { $0.size.x = Float(n) } }
            number("Height", Double(layer.size.y)) { n in editor.editHUDWidget(layer.id) { $0.size.y = Float(n) } }
        }
        HStack {
            ColorPicker("Tint", selection: tint, supportsOpacity: true)
            Button("Reset") { editor.editHUDWidget(layer.id) { $0.color = nil } }.disabled(layer.color == nil)
        }
        if [.label, .prompt, .menu].contains(layer.kind) {
            field("Text", layer.text) { text in editor.editHUDWidget(layer.id) { $0.text = text } }
            if layer.kind != .menu {
                Picker("Append", selection: value(\.binding)) {
                    ForEach(HUDBinding.allCases, id: \.self) { binding in
                        Text(binding.rawValue).tag(binding)
                            .disabled(binding == .openMenu && (layer.kind != .prompt ||
                                      editor.game.hud?.widgets.contains(where: { $0.kind == .menu }) != true))
                    }
                }
            }
        }
        if layer.kind == .image {
            Picker("Texture", selection: value(\.texture)) {
                ForEach(editor.game.textureNames, id: \.self) { Text($0).tag(Optional($0)) }
            }
        }
        if layer.kind == .menu { choices }
    }

    private var tint: Binding<Color> {
        Binding(get: {
            let rgb = layer.color ?? V4(repeating: 1)
            return Color(.sRGB, red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z), opacity: Double(rgb.w))
        }, set: { value in
            guard let c = NSColor(value).usingColorSpace(.sRGB) else { return }
            let rgba = V4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), Float(c.alphaComponent))
            editor.editHUDWidget(layer.id) { $0.color = rgba }
        })
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choices").panelHeading()
            ForEach(layer.choices.indices, id: \.self) { i in
                let choice = layer.choices[i]
                field("\(i + 1)", choice.title) { title in
                    editor.editHUDWidget(layer.id) { $0.choices[i].title = title }
                }
                HStack {
                    options("Action", Binding(get: { choice.action }, set: { action in
                        editor.editHUDWidget(layer.id) { $0.choices[i].action = action }
                    }))
                    Button {
                        editor.editHUDWidget(layer.id) { $0.choices.remove(at: i) }
                    } label: { Image(systemName: "minus.circle") }.disabled(layer.choices.count == 1)
                }
            }
            Button("Add choice") {
                editor.editHUDWidget(layer.id) { $0.choices.append(HUDChoice("Continue", action: .dismiss)) }
            }.disabled(layer.choices.count == 8)
            Text("The menu takes focus when visible. Esc closes it. Tab reopens it.").font(.caption).foregroundStyle(Ink.muted)
        }
    }
}
#endif
