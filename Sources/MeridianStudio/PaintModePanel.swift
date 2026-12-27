#if os(macOS)
import Meridian
import SwiftUI

/// The right column in paint mode: the document, what the viewport shows,
/// the brush, and the layer stack with the selected layer's settings.
struct PaintModePanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let mode = editor.painting
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "paintbrush").foregroundStyle(Ink.mint)
                Text(mode?.entity ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Done") { editor.leavePaintMode() }.controlSize(.small)
            }.padding(.horizontal, 12).frame(height: 42)
            if let mode {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        GroupPanel("Document", "doc.richtext") { PaintDocumentFields(editor: editor, mode: mode) }
                        if let document = editor.paintDocument {
                            GroupPanel("Brush", "paintbrush.pointed") { PaintBrushFields(editor: editor, mode: mode) }
                            GroupPanel("Stroke", "scribble.variable") { PaintStrokeFields(editor: editor, mode: mode) }
                            GroupPanel("Layers", "square.3.layers.3d") { PaintLayerList(editor: editor, mode: mode, document: document) }
                            if let name = mode.layer, let layer = document.layer(name) {
                                GroupPanel("Layer", "slider.horizontal.3") { PaintLayerFields(editor: editor, mode: mode, layer: layer) }
                                if layer.kind == .fill { GroupPanel("Fill", "drop") { PaintFillFields(editor: editor, layer: layer) } }
                                GroupPanel("Mask", "circle.lefthalf.striped.horizontal") { PaintMaskFields(editor: editor, mode: mode, layer: layer) }
                            }
                            GroupPanel("View", "eye") { PaintViewFields(editor: editor, mode: mode, document: document) }
                        }
                    }.padding(.bottom, 14)
                }
            }
        }
    }
}

/// A labelled slider with a number beside it, in the panel's style.
@MainActor func paintSlider(_ title: String, _ value: Float, _ range: ClosedRange<Float>, width: CGFloat = 66,
                            update: @escaping (Float) -> Void) -> some View {
    HStack(spacing: 7) {
        Text(title).lineLimit(1).minimumScaleFactor(0.8).frame(width: width, alignment: .leading).foregroundStyle(Ink.muted)
        Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: update), in: range)
            .controlSize(.small).accessibilityLabel(title)
        NumberField(value: Double(value), fieldLabel: title) { update(min(max(Float($0), range.lowerBound), range.upperBound)) }
            .frame(width: NumberField.sliderWidth(for: Double(value), min: 56))
    }
}

private struct PaintDocumentFields: View {
    @ObservedObject var editor: Editor
    let mode: PaintMode
    @State private var making = false

    var body: some View {
        if !mode.documents.isEmpty {
            choice("Document", value: mode.document, options: mode.documents, optional: false, labelWidth: 66) { picked in
                if let picked { editor.openPaintDocument(picked) }
            }
        }
        if mode.document == nil || making {
            newDocument
        } else {
            HStack(spacing: 6) {
                Button("New…") { making = true }
                Button("Write maps") { editor.flattenPaint([]) }.help("Write color, normal and ORM maps beside the document and register them")
                Button("Use maps") { editor.usePaintMaps() }.help("Draw the object with the registered maps")
                    .disabled(editor.game.texture((mode.document ?? "") + "/color") == nil)
            }.controlSize(.small)
            if let document = editor.paintDocument {
                Text("\(document.width) × \(document.height) · \(document.source)" + (document.part.map { " · part \($0)" } ?? ""))
                    .font(.system(size: 11)).foregroundStyle(Ink.muted)
            }
        }
    }

    @ViewBuilder private var newDocument: some View {
        let draft = mode.draft
        Text(mode.documents.isEmpty ? "This object has no paint document yet." : "A new paint document for this object.")
            .font(.system(size: 11)).foregroundStyle(Ink.muted)
        HStack {
            Text("Name").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            TextField("Name", text: Binding(get: { draft.name }, set: { v in editor.changePaint { $0.draft.name = v } }))
                .textFieldStyle(.roundedBorder).controlSize(.small)
        }
        choice("Size", value: "\(draft.size)", options: PaintDraft.sizes.map(String.init), optional: false, labelWidth: 66) { picked in
            if let size = picked.flatMap(Int.init) { editor.changePaint { $0.draft.size = size } }
        }
        if let item = editor.game.entities[mode.entity], let model = editor.game.model(item.mesh), model.parts.count > 1 {
            choice("Part", value: draft.part.map { "\($0)" }, options: model.parts.indices.map(String.init), fallback: "All",
                   labelWidth: 66) { picked in editor.changePaint { $0.draft.part = picked.flatMap(Int.init) } }
        }
        colorWell("Base color", draft.color) { v in editor.changePaint { $0.draft.color = v } }
        paintSlider("Roughness", draft.roughness, 0...1) { v in editor.changePaint { $0.draft.roughness = v } }
        paintSlider("Metallic", draft.metallic, 0...1) { v in editor.changePaint { $0.draft.metallic = v } }
        if editor.paintNeedsUnwrap {
            Label("The mesh has no texture layout. Making the document unwraps a copy of it first.", systemImage: "square.dashed")
                .font(.system(size: 11)).foregroundStyle(Ink.gold).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Make document") { making = false; editor.createPaintDocument() }.keyboardShortcut(.defaultAction)
            if mode.document != nil { Button("Cancel") { making = false } }
        }.controlSize(.small)
    }
}

private struct PaintBrushFields: View {
    @ObservedObject var editor: Editor
    let mode: PaintMode

    private func change(_ update: @escaping (inout PaintBrush) -> Void) { editor.changePaint { update(&$0.brush) } }

    var body: some View {
        let brush = mode.brush
        Picker("Tool", selection: Binding(get: { brush.tool }, set: { t in change { $0.tool = t } })) {
            ForEach(PaintTool.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
        if brush.tool == .clone {
            Text(mode.cloneSource == nil ? "Command-click the surface to choose where to copy from." : "Copying from the marked point; Command-click to move it.")
                .font(.system(size: 11)).foregroundStyle(Ink.muted)
        }
        if mode.onMask {
            paintSlider("Mask value", brush.maskValue, 0...1) { v in change { $0.maskValue = v } }
        } else if brush.tool == .paint {
            HStack {
                Button { editor.changePaint { $0.picking.toggle() } } label: { Label("Pick", systemImage: "eyedropper") }
                    .controlSize(.small).help("Click the surface to take the values shown there; I picks under the pointer")
                if mode.picking { Text("Click the surface").font(.system(size: 11)).foregroundStyle(Ink.mint) }
            }
            channel(.color) { colorWell("Color", brush.color) { v in change { $0.color = v } } }
            channel(.roughness) { paintSlider("Roughness", brush.roughness, 0...1) { v in change { $0.roughness = v } } }
            channel(.metallic) { paintSlider("Metallic", brush.metallic, 0...1) { v in change { $0.metallic = v } } }
            channel(.height) { paintSlider("Height", brush.height, -1...1) { v in change { $0.height = v } } }
            channel(.occlusion) { paintSlider("Occlusion", brush.occlusion, 0...1) { v in change { $0.occlusion = v } } }
            channel(.emission) { colorWell("Emission", brush.emission) { v in change { $0.emission = v } } }
        }
    }

    /// A channel's switch and its value, greyed while it is off.
    private func channel(_ c: PaintChannel, @ViewBuilder _ field: () -> some View) -> some View {
        let on = mode.brush.channels.contains(c)
        return HStack(spacing: 4) {
            Toggle("", isOn: Binding(get: { on }, set: { v in change { if v { $0.channels.insert(c) } else { $0.channels.remove(c) } } }))
                .toggleStyle(.checkbox).labelsHidden().help("Paint \(c.rawValue)")
            field().opacity(on ? 1 : 0.45)
        }
    }
}

private struct PaintStrokeFields: View {
    @ObservedObject var editor: Editor
    let mode: PaintMode

    private func change(_ update: @escaping (inout PaintBrush) -> Void) { editor.changePaint { update(&$0.brush) } }

    var body: some View {
        let brush = mode.brush
        paintSlider("Radius · m", brush.radius, 0.001...1) { v in change { $0.radius = v } }
        paintSlider("Strength", brush.strength, 0...1) { v in change { $0.strength = v } }
        paintSlider("Opacity", brush.opacity, 0...1) { v in change { $0.opacity = v } }
        paintSlider("Hardness", brush.hardness, 0...0.99) { v in change { $0.hardness = v } }
        HStack(spacing: 6) {
            Text("Method").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            Picker("Method", selection: Binding(get: { brush.dots }, set: { dots in
                change {
                    $0.dots = dots
                    if dots && $0.spacing < 2 { $0.spacing = 3 }
                    else if !dots && $0.spacing > 2 { $0.spacing = 0.2 }
                }
            })) {
                Text("Free").tag(false)
                Text("Dots").tag(true)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                .help("Free connects samples continuously; Dots lays separate dabs without painting between them")
        }
        paintSlider("Spacing", brush.spacing, brush.dots ? 0.5...20 : 0.02...2) { v in change { $0.spacing = v } }
        HStack(spacing: 6) {
            Toggle("Paint through", isOn: Binding(get: { brush.paintThrough }, set: { on in change { $0.paintThrough = on } }))
                .toggleStyle(.checkbox).controlSize(.small)
                .help("Also paint the far side of a thin part behind the brush within Depth, stopping before surfaces further behind")
            Spacer()
        }
        if brush.paintThrough {
            paintSlider("Depth · m", brush.depth, 0...1) { v in change { $0.depth = max(0, v) } }
                .help("Maximum distance behind the brush to paint through; 0 uses twice the radius")
        }
        choice("Falloff", value: brush.falloff.rawValue, options: BrushFalloff.allCases.map(\.rawValue), optional: false,
               labelWidth: 66) { picked in change { $0.falloff = picked.flatMap(BrushFalloff.init(rawValue:)) ?? .smooth } }
        paintSlider("Pen → size", brush.pressureRadius, 0...1) { v in change { $0.pressureRadius = v } }
        paintSlider("Pen → flow", brush.pressureStrength, 0...1) { v in change { $0.pressureStrength = v } }
        choice("Stamp", value: brush.stamp, options: editor.paintTextureKeys, labelWidth: 66) { picked in change { $0.stamp = picked } }
        HStack(spacing: 6) {
            Text("Mirror").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            ForEach(["x", "y", "z"], id: \.self) { axis in
                Toggle(axis.uppercased(), isOn: Binding(get: { brush.mirror.contains(axis) }, set: { on in
                    change { $0.mirror = on ? ($0.mirror + [axis]).sorted() : $0.mirror.filter { $0 != axis } }
                })).toggleStyle(.checkbox).controlSize(.small)
            }
        }
        HStack(spacing: 6) {
            Text("Radial").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            Stepper("\(brush.radial)", value: Binding(get: { brush.radial }, set: { v in change { $0.radial = min(max(v, 1), 64) } }), in: 1...64)
                .controlSize(.small)
            Picker("Axis", selection: Binding(get: { brush.axis }, set: { v in change { $0.axis = v } })) {
                ForEach(["x", "y", "z"], id: \.self) { Text($0.uppercased()).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 90)
        }
        Text("[ ] change the radius, Shift-[ ] the strength. Hold F and move to size the brush, Shift-F for strength. E swaps paint and erase.")
            .font(.system(size: 10)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
    }
}

private struct PaintLayerList: View {
    @ObservedObject var editor: Editor
    let mode: PaintMode
    let document: SurfacePaint

    var body: some View {
        VStack(spacing: 1) {
            ForEach(document.listed, id: \.layer.name) { row in rowView(row.layer, depth: row.depth) }
        }
        HStack(spacing: 4) {
            Menu {
                Button("Paint layer") { editor.addPaintLayer(.paint) }
                Button("Fill layer") { editor.addPaintLayer(.fill) }
                Button("Group") { editor.addPaintLayer(.group) }
            } label: { Image(systemName: "plus") }.menuStyle(.borderlessButton).fixedSize().help("Add a layer")
            if let name = mode.layer {
                GlyphButton("plus.square.on.square", "Duplicate \(name)") { editor.duplicatePaintLayer(name) }
                GlyphButton("trash", "Delete \(name)") { editor.deletePaintLayer(name) }
                GlyphButton("arrow.up", "Move \(name) up") { editor.stepPaintLayer(name, up: true) }
                GlyphButton("arrow.down", "Move \(name) down") { editor.stepPaintLayer(name, up: false) }
                GlyphButton("square.stack.3d.down.forward", "Flatten \(name) into tiles") { editor.flattenPaint([name]) }
                    .disabled(document.layer(name)?.kind == .fill)
            }
        }
    }

    private func rowView(_ layer: PaintLayer, depth: Int) -> some View {
        let selected = layer.name == mode.layer
        let icon = layer.kind == .paint ? "paintbrush" : layer.kind == .fill ? "drop.fill" : "folder"
        return HStack(spacing: 5) {
            Button {
                editor.changePaintLayer(layer.name, layer.visible == false ? "Show \(layer.name)" : "Hide \(layer.name)") {
                    $0.visible = $0.visible == false ? nil : false
                }
            } label: { Image(systemName: layer.visible == false ? "eye.slash" : "eye").frame(width: 16) }
                .buttonStyle(.plain).foregroundStyle(Ink.muted)
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(Ink.muted).padding(.leading, CGFloat(depth) * 12)
            Text(layer.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if layer.mask != nil {
                Button { editor.changePaint { $0.layer = layer.name; $0.onMask = true } } label: {
                    Image(systemName: "circle.lefthalf.striped.horizontal")
                        .foregroundStyle(selected && mode.onMask ? Ink.mint : Ink.muted)
                }.buttonStyle(.plain).help("Paint on the mask of \(layer.name)")
            }
            Text(String(format: "%.0f%%", (layer.opacity ?? 1) * 100)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
        }
        .padding(.horizontal, 6).frame(height: 24)
        .background(selected ? Ink.mint.opacity(mode.onMask ? 0.1 : 0.22) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onTapGesture { editor.changePaint { $0.layer = layer.name; $0.onMask = false } }
        .draggable(layer.name)
        .dropDestination(for: String.self) { names, _ in
            guard let name = names.first else { return false }
            editor.dropPaintLayer(name, onto: layer.name)
            return true
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PaintLayerFields: View {
    @ObservedObject var editor: Editor
    let mode: PaintMode
    let layer: PaintLayer
    @State private var name = ""

    var body: some View {
        HStack {
            Text("Name").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).controlSize(.small)
                .onSubmit { editor.renamePaintLayer(layer.name, to: name) }
        }.onAppear { name = layer.name }.onChange(of: layer.name) { _, new in name = new }
        paintSlider("Opacity", layer.opacity ?? 1, 0...1) { v in
            editor.changePaintLayer(layer.name, "Set \(layer.name) opacity", coalesce: "opacity") { $0.opacity = v == 1 ? nil : v }
        }
        choice("Blend", value: (layer.blend ?? .normal).rawValue, options: PaintBlend.allCases.map(\.rawValue), optional: false,
               labelWidth: 66) { picked in
            editor.changePaintLayer(layer.name, "Set \(layer.name) blend") { $0.blend = picked.flatMap(PaintBlend.init(rawValue:)) }
        }
        if layer.kind != .group {
            let channels = Set(layer.channels ?? [])
            VStack(alignment: .leading, spacing: 3) {
                Text(layer.channels == nil ? "Channels: what it holds" : "Channels").font(.system(size: 11)).foregroundStyle(Ink.muted)
                HStack(spacing: 6) {
                    ForEach(PaintChannel.allCases, id: \.self) { c in
                        Toggle(String(c.rawValue.prefix(4)), isOn: Binding(get: { channels.contains(c) }, set: { on in
                            editor.changePaintLayer(layer.name, "Set \(layer.name) channels") {
                                var set = Set($0.channels ?? [])
                                if on { set.insert(c) } else { set.remove(c) }
                                $0.channels = set.isEmpty ? nil : set.sorted()
                            }
                        })).toggleStyle(.checkbox).controlSize(.mini).help(c.rawValue)
                    }
                }
            }
        }
        if layer.kind == .paint {
            Text("\(layer.strokes?.count ?? 0) strokes" + (layer.pixels.map { " · tiles " + $0 } ?? ""))
                .font(.system(size: 11)).foregroundStyle(Ink.muted)
        }
    }
}

private struct PaintFillFields: View {
    @ObservedObject var editor: Editor
    let layer: PaintLayer
    @State private var graphEditor: TextureGraphEditorState?

    private func change(_ label: String, coalesce: String? = nil, _ update: @escaping (inout PaintFill) -> Void) {
        editor.changePaintLayer(layer.name, label, coalesce: coalesce) { l in
            var fill = l.fill ?? PaintFill()
            update(&fill)
            l.fill = fill
        }
    }

    var body: some View {
        let fill = layer.fill ?? PaintFill()
        let values = fill.values ?? PaintValues()
        HStack(spacing: 4) {
            Toggle("", isOn: Binding(get: { values.color != nil }, set: { on in
                change("Fill color") { $0.values = Self.set($0.values) { $0.color = on ? V3(repeating: 0.5) : nil } }
            })).toggleStyle(.checkbox).labelsHidden()
            colorWell("Color", values.color ?? V3(repeating: 0.5)) { v in
                change("Fill color", coalesce: "color") { $0.values = Self.set($0.values) { $0.color = v } }
            }.opacity(values.color == nil ? 0.45 : 1)
        }
        ForEach([("Roughness", \PaintValues.roughness), ("Metallic", \PaintValues.metallic), ("Occlusion", \PaintValues.occlusion)],
                id: \.0) { title, key in
            HStack(spacing: 4) {
                Toggle("", isOn: Binding(get: { values[keyPath: key] != nil }, set: { on in
                    change("Fill \(title.lowercased())") { $0.values = Self.set($0.values) { $0[keyPath: key] = on ? 0.5 : nil } }
                })).toggleStyle(.checkbox).labelsHidden()
                paintSlider(title, values[keyPath: key] ?? 0.5, 0...1) { v in
                    change("Fill \(title.lowercased())", coalesce: title) { $0.values = Self.set($0.values) { $0[keyPath: key] = v } }
                }.opacity(values[keyPath: key] == nil ? 0.45 : 1)
            }
        }
        if let graph = fill.graph {
            Button("Edit Texture Graph…") {
                graphEditor = TextureGraphEditorState(editor: editor, paintLayer: layer.name)
            }
            .sheet(item: $graphEditor) { state in
                TextureGraphEditorPanel(state: state).frame(minWidth: 980, minHeight: 620)
            }
            Text("Outputs · " + graph.outputs.keys.sorted().joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(Ink.muted)
        } else {
            choice("Material", value: fill.material, options: editor.paintMaterialSets, labelWidth: 66) { picked in
                change("Fill material") { $0.material = picked }
            }
        }
        choice("Projection", value: (fill.projection ?? .uv).rawValue, options: PaintFill.Projection.allCases.map(\.rawValue),
               optional: false, labelWidth: 66) { picked in
            change("Fill projection") {
                $0.projection = picked.flatMap(PaintFill.Projection.init(rawValue:))
                if $0.projection != .box { $0.blend = nil }
            }
        }
        paintSlider("Scale", fill.scale ?? 1, 0.01...100) { v in change("Fill scale", coalesce: "scale") { $0.scale = v } }
        paintSlider("Rotation", fill.rotation ?? 0, -3.1416...3.1416) { v in change("Fill rotation", coalesce: "rotation") { $0.rotation = v } }
        if fill.projection == .box {
            paintSlider("Blend", fill.blend ?? 0, UVMapping.blendRange) { v in
                change("Fill blend", coalesce: "blend") { $0.blend = v > 0 ? v : nil }
            }.help(UVMapping.blendHelp)
            paintSlider("Sharpness", fill.sharpness ?? 8, 1...64) { v in change("Fill sharpness", coalesce: "sharpness") { $0.sharpness = v } }
                .disabled(fill.blend != nil).opacity(fill.blend != nil ? 0.45 : 1)
        }
    }

    private static func set(_ values: PaintValues?, _ update: (inout PaintValues) -> Void) -> PaintValues? {
        var v = values ?? PaintValues()
        update(&v)
        return v.channels.isEmpty ? nil : v
    }
}

private struct PaintMaskFields: View {
    @ObservedObject var editor: Editor
    let mode: PaintMode
    let layer: PaintLayer

    private func change(_ label: String, coalesce: String? = nil, _ update: @escaping (inout PaintMask) -> Void) {
        editor.changePaintLayer(layer.name, label, coalesce: coalesce) { l in
            var mask = l.mask ?? PaintMask()
            update(&mask)
            l.mask = mask
        }
    }

    var body: some View {
        if let mask = layer.mask {
            Picker("Paint on", selection: Binding(get: { mode.onMask }, set: { on in editor.changePaint { $0.onMask = on } })) {
                Text("Layer").tag(false)
                Text("Mask").tag(true)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.small).disabled(layer.kind != .paint)
            paintSlider("Base", mask.base ?? 1, 0...1) { v in change("Mask base", coalesce: "base") { $0.base = v } }
            ForEach(Array((mask.generators ?? []).enumerated()), id: \.offset) { i, g in generator(i, g) }
            HStack(spacing: 6) {
                Menu("Add generator") {
                    ForEach(PaintMaskGenerator.Kind.allCases, id: \.self) { kind in
                        Button(kind.rawValue.capitalized) {
                            change("Add \(kind.rawValue) mask") { $0.generators = ($0.generators ?? []) + [PaintMaskGenerator(kind: kind)] }
                        }
                    }
                }.menuStyle(.borderlessButton).fixedSize()
                Spacer()
                Button("Remove mask") { editor.changePaintLayer(layer.name, "Remove \(layer.name) mask") { $0.mask = nil } }
                    .controlSize(.small)
            }
        } else {
            Button("Add mask") { editor.changePaintLayer(layer.name, "Add \(layer.name) mask") { $0.mask = PaintMask(base: 1) } }
                .controlSize(.small)
        }
    }

    private func edit(_ i: Int, _ label: String, coalesce: String? = nil, _ update: @escaping (inout PaintMaskGenerator) -> Void) {
        change(label, coalesce: coalesce.map { "\(i) \($0)" }) { mask in
            guard var list = mask.generators, list.indices.contains(i) else { return }
            update(&list[i])
            mask.generators = list
        }
    }

    @ViewBuilder private func generator(_ i: Int, _ g: PaintMaskGenerator) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(g.kind.rawValue.capitalized).font(.system(size: 11, weight: .semibold))
                choice("", value: (g.combine ?? .multiply).rawValue, options: PaintMaskGenerator.Combine.allCases.map(\.rawValue),
                       optional: false, labelWidth: 0) { picked in edit(i, "Mask combine") { $0.combine = picked.flatMap(PaintMaskGenerator.Combine.init(rawValue:)) } }
                Toggle("Invert", isOn: Binding(get: { g.invert == true }, set: { on in edit(i, "Invert mask") { $0.invert = on ? true : nil } }))
                    .toggleStyle(.checkbox).controlSize(.small)
                Button { change("Remove mask generator") { $0.generators?.remove(at: i); if $0.generators?.isEmpty == true { $0.generators = nil } } } label: {
                    Image(systemName: "minus.circle")
                }.buttonStyle(.plain).foregroundStyle(Ink.muted)
            }
            if [.curvature, .cavity, .occlusion].contains(g.kind) {
                paintSlider("Radius · m", g.radius ?? 0.02, 0.0005...1) { v in edit(i, "Mask radius", coalesce: "radius") { $0.radius = v } }
            }
            if g.kind == .noise {
                paintSlider("Scale", g.scale ?? 4, 0.01...200) { v in edit(i, "Mask scale", coalesce: "scale") { $0.scale = v } }
            }
            if g.kind == .part {
                paintSlider("Part", Float(g.part ?? 0), 0...63) { v in edit(i, "Mask part", coalesce: "part") { $0.part = Int(v.rounded()) } }
            }
            if g.kind == .map {
                choice("Texture", value: g.map, options: editor.paintTextureKeys, labelWidth: 66) { picked in edit(i, "Mask map") { $0.map = picked } }
            }
            let levels = g.levels ?? V2(0, 1)
            paintSlider("Low", levels.x, 0...1) { v in edit(i, "Mask levels", coalesce: "low") { $0.levels = V2(min(v, levels.y - 0.001), levels.y) } }
            paintSlider("High", levels.y, 0...1) { v in edit(i, "Mask levels", coalesce: "high") { $0.levels = V2(levels.x, max(v, levels.x + 0.001)) } }
        }.padding(6).background(Ink.inset.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
    }
}

private struct PaintViewFields: View {
    @ObservedObject var editor: Editor
    let mode: PaintMode
    let document: SurfacePaint

    var body: some View {
        let names = ["material", "color", "roughness", "metallic", "occlusion", "height", "emission", "normal"]
            + document.allLayers.filter { $0.mask != nil }.map { "mask:" + $0.name }
        choice("Show", value: mode.shown?.name ?? "material", options: names, optional: false, labelWidth: 66) { picked in
            let map = picked.flatMap(PaintShownMap.init(name:))
            editor.changePaint { $0.shown = map }
            editor.openPaint?.display.show(map)
            editor.invalidate()
        }
        Text("One channel shows flat, as its values; the material view shows the maps lit by the scene.")
            .font(.system(size: 10)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
    }
}
#endif
