#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import UniformTypeIdentifiers

/// Reusable dark-theme controls shared by the sculpt mode panel sections.
@MainActor func sculptSlider(_ title: String, _ value: Float, _ range: ClosedRange<Float>, width: CGFloat = 66,
                             editing: ((Bool) -> Void)? = nil, update: @escaping (Float) -> Void) -> some View {
    HStack(spacing: 7) {
        Text(title).lineLimit(1).frame(width: width, alignment: .leading).foregroundStyle(Ink.muted)
        Slider(value: Binding(get: { value }, set: update), in: range, onEditingChanged: { editing?($0) })
            .controlSize(.small).accessibilityLabel(title)
        NumberField(value: Double(value), fieldLabel: title) { update(min(max(Float($0), range.lowerBound), range.upperBound)) }
            .frame(width: NumberField.sliderWidth(for: Double(value)))
    }
}

@MainActor func sculptToggle(_ title: String, _ on: Bool, hint: String, update: @escaping (Bool) -> Void) -> some View {
    Toggle(title, isOn: Binding(get: { on }, set: update)).toggleStyle(.checkbox).controlSize(.small).help(hint)
}

@MainActor func sculptNote(_ text: String) -> some View {
    Text(text).font(.system(size: 10.5)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
}

/// The right column in sculpt mode: the palette of tools with their keys,
/// the brush, symmetry, masks, face groups, filters, the transform, remesh
/// and reference pictures. Every button is one engine call; see Docs/Sculpting.md.
struct SculptModePanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let mode = editor.sculptMode
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "hand.draw").foregroundStyle(Ink.mint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(mode?.entity ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    if let sculpt = mode.flatMap({ editor.game.sculpt($0.name) }) {
                        let prefix = mode.flatMap({ editor.game.multires($0.name) }).map { "Level \($0.activeLevel)/\($0.maxLevel) · " } ?? ""
                        Text("\(prefix)\(sculpt.vertexCount.formatted()) vertices · \(sculpt.faceCount.formatted()) faces")
                            .font(.system(size: 10)).foregroundStyle(Ink.muted)
                    }
                }
                Spacer()
                Button("Done") { editor.leaveSculptMode() }.controlSize(.small).help("Leave sculpt mode  ⇧Tab")
            }.padding(.horizontal, 12).frame(height: 46)
            if let mode {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        palette(mode).padding(.horizontal, 10).padding(.bottom, 8)
                        HStack(spacing: 4) {
                            Text("Shading").foregroundStyle(Ink.muted)
                            Spacer()
                            ModelingViewBar(editor: editor)
                        }.font(.system(size: 11)).padding(.horizontal, 12).padding(.bottom, 6)
                        if mode.tool == .form { GroupPanel("Form", "cube.transparent", expanded: true) { SculptFormSection(editor: editor, mode: mode) } }
                        if mode.tool == .landmark { GroupPanel("Landmarks", "mappin", expanded: true) { SculptLandmarksSection(editor: editor, mode: mode) } }
                        if mode.tool == .measure { GroupPanel("Measure", "ruler", expanded: true) { SculptMeasureSection(editor: editor, mode: mode) } }
                        if mode.tool.brush != nil || mode.tool == .boxMask || mode.tool == .lassoMask {
                            GroupPanel("Brush", "paintbrush.pointed") { brush(mode) }
                            GroupPanel("Stroke", "scribble") { strokeOptions(mode) }
                        }
                        GroupPanel("Alpha", "circle.dotted", expanded: mode.current.alpha != nil) { alpha(mode) }
                        GroupPanel("Symmetry", "arrow.left.and.right.righttriangle.left.righttriangle.right") { symmetry(mode) }
                        GroupPanel("Mask", "theatermasks") { masks(mode) }
                        GroupPanel("Face groups", "square.grid.2x2") { groups(mode) }
                        GroupPanel("Filter", "slider.horizontal.3", expanded: false) { filter(mode) }
                        GroupPanel("Transform", "move.3d", expanded: mode.tool == .transform) { transform(mode) }
                        GroupPanel("Multiresolution", "square.3.layers.3d", expanded: editor.game.multires(mode.name) != nil) {
                            SculptMultiresPanel(editor: editor, mode: mode)
                        }
                        GroupPanel("Dynamic topology", "triangle", expanded: mode.detail.enabled || mode.tool == .brush(.simplify)) { dynamicTopology(mode) }
                        GroupPanel("Trim", "scissors", expanded: mode.tool.isTrim) { trim(mode) }
                        if mode.tool != .form { GroupPanel("Form", "cube.transparent", expanded: false) { SculptFormSection(editor: editor, mode: mode) } }
                        GroupPanel("Remesh", "square.grid.3x3.square", expanded: false) { SculptRemeshSection(editor: editor, mode: mode) }
                        if mode.tool != .landmark { GroupPanel("Landmarks", "mappin", expanded: !editor.game.sculptNotes(mode.name).landmarks.isEmpty) { SculptLandmarksSection(editor: editor, mode: mode) } }
                        GroupPanel("Checkpoints", "bookmark", expanded: !editor.sculptCheckpoints.isEmpty) { SculptCheckpointsSection(editor: editor, mode: mode) }
                        if mode.tool != .measure { GroupPanel("Measure", "ruler", expanded: false) { SculptMeasureSection(editor: editor, mode: mode) } }
                        GroupPanel("Reference pictures", "photo.on.rectangle", expanded: !mode.references.isEmpty) { references(mode) }
                    }.padding(.bottom, 14)
                }
            }
        }
    }

    // MARK: Helpers

    private func change(store: Bool = true, _ update: (inout SculptMode) -> Void) { editor.changeSculptMode(store: store, update) }

    /// Change the settings of the brush in hand, or the mask brush's for the outline tools.
    private func changeBrush(_ mode: SculptMode, _ update: @escaping (inout SculptBrushSettings) -> Void) {
        let brush = mode.tool.brush ?? .mask
        change { mode in
            var settings = mode.settings(brush)
            update(&settings)
            mode.brushes[brush] = settings
        }
    }

    private func slider(_ title: String, _ value: Float, _ range: ClosedRange<Float>, width: CGFloat = 66,
                        editing: ((Bool) -> Void)? = nil, update: @escaping (Float) -> Void) -> some View {
        sculptSlider(title, value, range, width: width, editing: editing, update: update)
    }

    private func toggle(_ title: String, _ on: Bool, hint: String, update: @escaping (Bool) -> Void) -> some View {
        sculptToggle(title, on, hint: hint, update: update)
    }

    private func note(_ text: String) -> some View { sculptNote(text) }

    // MARK: Palette

    private func palette(_ mode: SculptMode) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 5), spacing: 3) {
            ForEach(SculptToolEntry.all, id: \.title) { entry in
                let active = entry.tool == mode.tool
                Button { editor.selectSculptTool(entry.tool) } label: {
                    VStack(spacing: 1) {
                        Image(systemName: entry.symbol).font(.system(size: 14, weight: .medium)).frame(height: 18)
                        Text(entry.keyLabel).font(.system(size: 8.5, weight: .semibold, design: .monospaced)).opacity(0.75)
                    }
                    .foregroundStyle(active ? Ink.mint : Ink.text)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(active ? Ink.mint.opacity(0.18) : Ink.raised, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).help("\(entry.title)  \(entry.keyLabel)\n\(entry.hint)").accessibilityLabel(entry.title)
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    // MARK: Brush

    @ViewBuilder private func brush(_ mode: SculptMode) -> some View {
        let settings = mode.current
        Text(SculptToolEntry.entry(mode.tool).title).font(.system(size: 12, weight: .semibold))
        slider("Radius · m", mode.radius, 1e-4...max(0.01, editor.proposedVoxelSize * 60)) { v in change { $0.radius = v } }
            .help("Hold F and move the pointer, or [ and ]")
        slider("Strength", settings.strength, 0...1) { v in changeBrush(mode) { $0.strength = v } }
            .help("Hold Shift-F and move the pointer, or Shift-[ and Shift-]")
        if let brush = mode.tool.brush {
            if [.draw, .drawSharp, .clay, .clayStrips, .layer, .inflate, .blob, .crease, .flatten, .fill, .scrape].contains(brush) {
                slider("Depth", settings.depth ?? brush.defaultDepth, 0...2) { v in
                    changeBrush(mode) { $0.depth = v == brush.defaultDepth ? nil : v }
                }
            }
            if [.crease, .blob, .snakeHook, .cloth].contains(brush) {
                slider("Pinch", settings.pinch ?? brush.defaultPinch, 0...1) { v in
                    changeBrush(mode) { $0.pinch = v == brush.defaultPinch ? nil : v }
                }
            }
            if brush == .elastic {
                slider("Volume", settings.volume ?? 1, 0...1) { v in changeBrush(mode) { $0.volume = v == 1 ? nil : v } }
            }
            if brush == .twist {
                slider("Turn", settings.turn ?? 1, -6.3...6.3) { v in changeBrush(mode) { $0.turn = v == 1 ? nil : v } }
            }
        }
        HStack(spacing: 6) {
            Text("Falloff").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            Menu {
                ForEach(BrushFalloff.allCases, id: \.self) { falloff in
                    Button(falloff.rawValue.capitalized) { changeBrush(mode) { $0.falloff = falloff; $0.curve = nil } }
                }
            } label: { Text(settings.curve == nil ? settings.falloff.rawValue.capitalized : "Drawn") }
                .menuStyle(.borderlessButton).fixedSize()
            Spacer()
            if settings.curve != nil { Button("Reset") { changeBrush(mode) { $0.curve = nil } }.controlSize(.mini) }
        }
        FalloffCurveEditor(values: settings.curve ?? (0..<9).map { settings.falloff.weight(at: Float($0) / 8, hardness: settings.hardness) }) {
            values in changeBrush(mode) { $0.curve = values }
        }.frame(height: 64).help("Drag the points: the brush's weight from its center, left, to its rim, right")
        if settings.curve == nil { slider("Hardness", settings.hardness, 0...0.99) { v in changeBrush(mode) { $0.hardness = v } } }
        slider("Pressure → r", settings.pressureRadius, 0...1, width: 76) { v in changeBrush(mode) { $0.pressureRadius = v } }
            .help("How much the pen's pressure shrinks the radius")
        slider("Pressure → s", settings.pressureStrength, 0...1, width: 76) { v in changeBrush(mode) { $0.pressureStrength = v } }
            .help("How much the pen's pressure weakens the stroke")
        slider("Pen curve", settings.pressureCurve, 0.25...4, width: 76) { v in changeBrush(mode) { $0.pressureCurve = v } }
            .help("The power the pen's pressure is raised to: below 1 answers a light touch, above 1 needs a firm one")
        slider("Pen tilt", settings.tiltStrength ?? 1, 0...1, width: 76) { v in changeBrush(mode) { $0.tiltStrength = v == 1 ? nil : v } }
            .help("How strongly pen tilt leans the brush plane on directional brushes")
        note("Shift smooths with any brush. Command, or the pen's eraser end, inverts. Option drags turn the view.")
    }

    @ViewBuilder private func strokeOptions(_ mode: SculptMode) -> some View {
        let settings = mode.current, brush = mode.tool.brush ?? .mask
        Picker("Method", selection: Binding(get: { settings.method }, set: { m in changeBrush(mode) { $0.method = m } })) {
            ForEach(SculptStrokeMethod.allCases, id: \.self) { Text($0.title).tag($0) }
        }.controlSize(.small).help(settings.method.hint)
        if settings.method == .stabilized { slider("Trail · r", settings.trail, 0.1...6) { v in changeBrush(mode) { $0.trail = v } } }
        if settings.method == .free { slider("Spacing", settings.spacing, 0.02...2) { v in changeBrush(mode) { $0.spacing = v } } }
        slider("Autosmooth", settings.autosmooth, 0...1) { v in changeBrush(mode) { $0.autosmooth = v } }
        toggle("Build up within a stroke", settings.accumulate ?? brush.accumulates, hint: "Each dab adds to the last; off holds one depth a stroke") { on in
            changeBrush(mode) { $0.accumulate = on == brush.accumulates ? nil : on }
        }
        toggle("Front faces only", settings.frontOnly, hint: "Leave surface that faces away from the stroke alone") { on in changeBrush(mode) { $0.frontOnly = on } }
        toggle("Connected only", settings.connected, hint: "Only the surface joined to the dab's center") { on in changeBrush(mode) { $0.connected = on } }
        toggle("Face group only", settings.sameGroup, hint: "Only the face group under the start of the stroke") { on in changeBrush(mode) { $0.sameGroup = on } }
        toggle("Hold open borders", settings.holdBorders, hint: "Vertices on open borders stay where they are") { on in changeBrush(mode) { $0.holdBorders = on } }
    }

    @ViewBuilder private func alpha(_ mode: SculptMode) -> some View {
        let settings = mode.current
        choice("Texture", value: settings.alpha?.texture, options: editor.game.textureNames) { name in
            changeBrush(mode) { $0.alpha = name.map { SculptAlpha(texture: $0, rotation: $0 == settings.alpha?.texture ? settings.alpha!.rotation : .fixed) } }
        }
        if let alpha = settings.alpha {
            Picker("Turn", selection: Binding(get: { alpha.rotation }, set: { r in changeBrush(mode) { $0.alpha?.rotation = r } })) {
                Text("Fixed").tag(SculptAlpha.Rotation.fixed)
                Text("Along the stroke").tag(SculptAlpha.Rotation.travel)
                Text("Pen tilt").tag(SculptAlpha.Rotation.tilt)
                Text("Random").tag(SculptAlpha.Rotation.random)
            }.controlSize(.small)
            slider("Angle · °", alpha.angle * 180 / .pi, -180...180) { v in changeBrush(mode) { $0.alpha?.angle = v * .pi / 180 } }
            if alpha.rotation == .random {
                Stepper("Seed \(alpha.seed)", value: Binding(get: { Int(alpha.seed) }, set: { n in
                    changeBrush(mode) { $0.alpha?.seed = UInt64(max(0, n)) }
                }), in: 0...9999).controlSize(.small)
            }
            toggle("Tile across the surface", alpha.tile != nil, hint: "Repeat the picture in place of one stamp per dab") { on in
                changeBrush(mode) { $0.alpha?.tile = on ? mode.radius * 2 : nil }
            }
            if let tile = alpha.tile {
                slider("Tile · m", tile, 1e-4...max(0.01, mode.radius * 20)) { v in changeBrush(mode) { $0.alpha?.tile = v } }
            }
            slider("Middle", min(alpha.middle, 0.95), 0...0.95) { v in changeBrush(mode) { $0.alpha?.middle = v } }
                .help("The grey that neither raises nor lowers (0...0.95)")
        }
    }

    // MARK: Symmetry

    @ViewBuilder private func symmetry(_ mode: SculptMode) -> some View {
        HStack(spacing: 4) {
            Text("Mirror").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            ForEach(Array(["x", "y", "z"].enumerated()), id: \.offset) { i, axis in
                let on = mode.symmetry.mirror.contains(axis)
                Button(axis.uppercased()) {
                    change { m in m.symmetry.mirror = ["x", "y", "z"].filter { $0 == axis ? !on : m.symmetry.mirror.contains($0) } }
                }.buttonStyle(.plain).font(.system(size: 11, weight: .bold)).frame(width: 26, height: 22)
                    .foregroundStyle(on ? Ink.axes[i] : Ink.muted)
                    .background(on ? Ink.axes[i].opacity(0.18) : Ink.raised, in: RoundedRectangle(cornerRadius: 4))
                    .help("Mirror across the \(axis.uppercased()) plane  \(axis.uppercased())")
            }
        }
        HStack(spacing: 6) {
            Text("Radial").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            Stepper("\(mode.symmetry.radial)×", value: Binding(get: { mode.symmetry.radial }, set: { n in change { $0.symmetry.radial = n } }),
                    in: 1...64).controlSize(.small)
            Picker("about", selection: Binding(get: { mode.symmetry.axis }, set: { a in change { $0.symmetry.axis = a } })) {
                ForEach(["x", "y", "z"], id: \.self) { Text($0.uppercased()).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 90)
        }
        vector("Pivot · m", D3(mode.symmetry.pivot)) { i, v in change { $0.symmetry.pivot[i] = Float(v) } }
        Menu("Make symmetric") {
            ForEach(["x", "y", "z"], id: \.self) { axis in
                Button("+\(axis.uppercased()) onto −\(axis.uppercased())") { editor.symmetrizeSculpt(axis: axis, keep: .positive) }
                Button("−\(axis.uppercased()) onto +\(axis.uppercased())") { editor.symmetrizeSculpt(axis: axis, keep: .negative) }
            }
        }.controlSize(.small).fixedSize().help("Copy one half of the surface onto the other")
    }

    // MARK: Masks and groups

    @ViewBuilder private func masks(_ mode: SculptMode) -> some View {
        toggle("Show the mask", mode.showMask, hint: "Darken masked surface") { on in change { $0.showMask = on } }
        HStack(spacing: 4) {
            Button("Clear") { editor.sculptMask(.clear, label: "Clear mask") }.help("⌥M")
            Button("Fill") { editor.sculptMask(.fill, label: "Fill mask") }
            Button("Invert") { editor.sculptMask(.invert, label: "Invert mask") }.help("⌃I")
            Button("Blur") { editor.sculptMask(.blur, label: "Blur mask") }.help("⌃B")
            Button("Sharpen") { editor.sculptMask(.sharpen, label: "Sharpen mask") }.help("⌃⇧B")
        }.controlSize(.small)
        HStack(spacing: 4) {
            Button("Grow") { editor.sculptMask(.grow, label: "Grow mask") }.help("⌃=")
            Button("Shrink") { editor.sculptMask(.shrink, label: "Shrink mask") }.help("⌃−")
            Button("Gradient") { editor.selectSculptTool(.gradientMask) }.help("⇧6")
            Menu("Mask by") {
                Button("Cavities") { editor.maskSculptBy(.cavity) }
                Button("Facing the view") { editor.maskSculptBy(.normal) }
                Button("The paint group") { editor.maskSculptBy(.group) }.disabled(mode.paintGroup == nil)
            }.fixedSize()
        }.controlSize(.small)
        SculptSelectorSection(editor: editor)
        SculptExtractSection(editor: editor, mode: mode)
        note("M paints the mask, B drags a box, L draws a lasso and ⇧6 drags a gradient; Command takes the mask away.")
    }

    @ViewBuilder private func groups(_ mode: SculptMode) -> some View {
        toggle("Show face groups", mode.showGroups, hint: "Colour each face group") { on in change { $0.showGroups = on } }
        HStack(spacing: 6) {
            Text("Paint").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            Menu(mode.paintGroup.map { "Group \($0)" } ?? "A new group each stroke") {
                Button("A new group each stroke") { change { $0.paintGroup = nil } }
                ForEach(editor.sculptGroupNumbers, id: \.self) { group in Button("Group \(group)") { change { $0.paintGroup = group } } }
            }.menuStyle(.borderlessButton).fixedSize()
        }
        Menu("Make groups from") {
            Button("Parts") { editor.sculptEdit("Groups from parts", .groups(SculptGroups(.parts))) }
            Button("Separate shells") { editor.sculptEdit("Groups from shells", .groups(SculptGroups(.shells))) }
            Button("Creases") { editor.sculptEdit("Groups from creases", .groups(SculptGroups(.flood))) }
            Button("The mask") { editor.sculptEdit("Group from mask", .groups(SculptGroups(.mask))) }
            if let group = mode.paintGroup {
                Divider()
                Button("Grow group \(group)") { editor.sculptEdit("Grow group \(group)", .groups(SculptGroups(.grow, group: group))) }
                Button("Shrink group \(group)") { editor.sculptEdit("Shrink group \(group)", .groups(SculptGroups(.shrink, group: group))) }
            }
            Divider()
            Button("Clear all to group 0") { editor.sculptEdit("Clear groups", .groups(SculptGroups(.set, group: 0))) }
        }.controlSize(.small).fixedSize()
        let numbers = editor.sculptGroupNumbers
        ForEach(numbers.prefix(64), id: \.self) { group in
            let hidden = mode.hidden.contains(group), tint = SculptBench.tint(mask: 0, group: group)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(group == 0 ? Ink.raised : Color(.sRGB, red: Double(tint.red) / 255,
                                                                                          green: Double(tint.green) / 255, blue: Double(tint.blue) / 255))
                    .frame(width: 12, height: 12)
                Text("Group \(group)").foregroundStyle(hidden ? Ink.muted : Ink.text)
                Spacer()
                GlyphButton(hidden ? "eye.slash" : "eye", hidden ? "Show this group" : "Hide this group  H") {
                    editor.setSculptHidden(hidden ? mode.hidden.subtracting([group]) : mode.hidden.union([group]))
                }
                GlyphButton("theatermasks", "Mask this group  ⌃-click") { editor.maskSculptGroup(group) }
                GlyphButton("scope", "Show only this group  ⇧H") { editor.isolateSculptGroup(group) }
            }.frame(height: 24)
        }
        if numbers.count > 64 { note("\(numbers.count - 64) more groups") }
        if !mode.hidden.isEmpty { Button("Show all groups") { editor.setSculptHidden([]) }.controlSize(.small).help("⌥H") }
    }

    // MARK: Filter and transform

    @ViewBuilder private func filter(_ mode: SculptMode) -> some View {
        let draft = mode.filter
        Picker("Filter", selection: Binding(get: { draft.kind }, set: { k in change(store: false) { $0.filter.kind = k } })) {
            ForEach(SculptFilter.Kind.allCases, id: \.self) { Text(Self.title(of: $0)).tag($0) }
        }.controlSize(.small)
        slider("Strength", draft.strength, 0...1, editing: { dragging in
            if !dragging, let mode = editor.sculptMode {
                editor.endSculptPreview(apply: true, .filter(editor.sculptFilter(mode.filter)), label: Self.title(of: mode.filter.kind))
            }
        }) { v in
            change(store: false) { $0.filter.strength = v }
            if let mode = editor.sculptMode { editor.previewSculpt(.filter(editor.sculptFilter(mode.filter))) }
        }.help("Dragging shows the filter; letting go keeps it as one step")
        Stepper("Passes \(draft.count)", value: Binding(get: { draft.count }, set: { n in change(store: false) { $0.filter.count = n } }), in: 1...200)
            .controlSize(.small)
        if draft.kind == .inflate || draft.kind == .noise {
            slider("Distance", draft.distance, -0.2...0.2) { v in change(store: false) { $0.filter.distance = v } }
                .help("A share of the surface's largest side")
        }
        if draft.kind == .noise {
            slider("Size", draft.size, 0.005...1) { v in change(store: false) { $0.filter.size = v } }
            Stepper("Octaves \(draft.octaves)", value: Binding(get: { draft.octaves }, set: { n in change(store: false) { $0.filter.octaves = n } }),
                    in: 1...8).controlSize(.small)
            Stepper("Seed \(draft.seed)", value: Binding(get: { Int(draft.seed) }, set: { n in change(store: false) { $0.filter.seed = UInt64(max(0, n)) } }),
                    in: 0...9999).controlSize(.small)
        }
        Button("Apply") { editor.endSculptPreview(apply: true, .filter(editor.sculptFilter(draft)), label: Self.title(of: draft.kind)) }
            .controlSize(.small)
    }

    static func title(of kind: SculptFilter.Kind) -> String {
        switch kind {
        case .smooth: "Smooth"
        case .volumeSmooth: "Smooth, keeping volume"
        case .relax: "Relax"
        case .sharpen: "Sharpen"
        case .inflate: "Inflate"
        case .noise: "Noise"
        case .sphere: "Sphere"
        case .flattenFacets: "Flatten facets"
        }
    }

    @ViewBuilder private func transform(_ mode: SculptMode) -> some View {
        let draft = mode.transform
        choice("Pivot", value: draft.pivot.title, options: SculptTransformDraft.Pivot.allCases.map(\.title), optional: false) { title in
            if let pivot = SculptTransformDraft.Pivot.allCases.first(where: { $0.title == title }) { change(store: false) { $0.transform.pivot = pivot } }
        }
        vector("Move · m", D3(draft.move)) { i, v in change(store: false) { $0.transform.move[i] = Float(v) } }
        vector("Turn · °", D3(draft.turn)) { i, v in change(store: false) { $0.transform.turn[i] = Float(v) } }
        vector("Scale", D3(draft.scale)) { i, v in change(store: false) { $0.transform.scale[i] = Float(max(0.001, min(1000, v))) } }
        HStack {
            Button("Apply") { editor.applySculptTransform() }.disabled(draft.isIdentity)
            Button("Reset") { change(store: false) { $0.transform = SculptTransformDraft(pivot: draft.pivot) } }.disabled(draft.isIdentity)
        }.controlSize(.small)
        note("R shows handles in the view: drag an arrow to move, the ring to turn and the square to size what the mask leaves free.")
    }

    // MARK: Dynamic topology and trim

    @ViewBuilder private func dynamicTopology(_ mode: SculptMode) -> some View {
        let draft = mode.detail
        let isDynamic = editor.game.sculpt(mode.name)?.isDynamicTopology == true
        toggle("Enable dynamic topology", draft.enabled,
               hint: "Refine and coarsen triangles under the brush. Converts quads to triangles and drops UVs") { on in
            editor.setSculptDynamicTopology(on)
        }
        Picker("Sizing", selection: Binding(get: { draft.sizing }, set: { s in change { $0.detail.sizing = s } })) {
            ForEach(SculptDetailDraft.Sizing.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).controlSize(.small)
        switch draft.sizing {
        case .relative:
            slider("Detail · r", draft.relative, 0.02...1.0) { v in change { $0.detail.relative = v } }
                .help("Target edge length as a share of the brush radius")
        case .constant:
            let top = max(0.01, editor.proposedVoxelSize * 20)
            slider("Detail · m", draft.constant, 1e-4...top) { v in change { $0.detail.constant = v } }
                .help("Target edge length in metres")
        case .pixels:
            slider("Detail · px", draft.pixels, 2...64) { v in change { $0.detail.pixels = v } }
                .help("Target edge length in pixels at the cursor depth")
        }
        Picker("Mode", selection: Binding(get: { draft.mode }, set: { m in change { $0.detail.mode = m } })) {
            Text("Both").tag(SculptDetail.Mode.both)
            Text("Refine").tag(SculptDetail.Mode.refine)
            Text("Coarsen").tag(SculptDetail.Mode.coarsen)
        }.pickerStyle(.segmented).controlSize(.small)
        Picker("When", selection: Binding(get: { draft.timing }, set: { t in change { $0.detail.timing = t } })) {
            Text("Both").tag(SculptDetail.Timing.both)
            Text("Before").tag(SculptDetail.Timing.before)
            Text("After").tag(SculptDetail.Timing.after)
        }.pickerStyle(.segmented).controlSize(.small)
        slider("Collapse", draft.collapseRatio, 0.1...0.49) { v in change { $0.detail.collapseRatio = v } }
            .help("Collapse edges shorter than this share of the detail size")
        HStack(spacing: 6) {
            Button("Flood fill") { editor.floodSculptDetail() }
                .help("Bring the entire surface to the current detail size as one undo step")
            if isDynamic {
                Button("Compact") { editor.leaveSculptDynamicTopology() }
                    .help("Compact triangles back into a fixed-topology sculpt")
            }
        }.controlSize(.small)
        if let entryNote = draft.entryNote { note("Entered dynamic topology: \(entryNote).") }
        else if !isDynamic { note("Triangles only while active. Quads split symmetrically and UVs are dropped on entry.") }
    }

    @ViewBuilder private func trim(_ mode: SculptMode) -> some View {
        HStack(spacing: 6) {
            Button("Box trim") { change { $0.tool = .boxTrim } }
                .buttonStyle(.bordered).tint(mode.tool == .boxTrim ? Ink.mint : nil).help("⇧B")
            Button("Lasso trim") { change { $0.tool = .lassoTrim } }
                .buttonStyle(.bordered).tint(mode.tool == .lassoTrim ? Ink.mint : nil).help("⇧L")
        }.controlSize(.small)
        Picker("Action", selection: Binding(get: { mode.trim.mode }, set: { m in change(store: false) { $0.trim.mode = m } })) {
            Text("Remove inside").tag(SculptTrim.Mode.remove)
            Text("Keep inside").tag(SculptTrim.Mode.keep)
        }.pickerStyle(.segmented).controlSize(.small)
        toggle("Orthographic cut", mode.trim.orthographic,
               hint: "Sweep parallel to the view direction so a straight line makes a flat perpendicular cut") { on in
            change(store: false) { $0.trim.orthographic = on }
        }
        toggle("Refine cut cap", mode.trim.refineCap,
               hint: "Retriangulate the new cap to the dynamic topology detail size when enabled") { on in
            change(store: false) { $0.trim.refineCap = on }
        }
        note("⇧B drags a trim box, ⇧L draws a trim lasso. Hold Command to flip between remove and keep.")
    }

    // MARK: References

    @ViewBuilder private func references(_ mode: SculptMode) -> some View {
        ForEach(SculptReference.Side.allCases, id: \.self) { side in
            if let i = mode.references.firstIndex(where: { $0.side == side }) {
                let reference = mode.references[i]
                HStack {
                    Text(side.title).font(.system(size: 11, weight: .semibold))
                    Text((reference.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.muted)
                    Spacer()
                    GlyphButton("scope", "Look from \(side.title.lowercased())") { editor.lookFromSculptSide(side) }
                    GlyphButton("square.on.square.dashed", "Compare outline with \(side.title.lowercased()) picture") { editor.compareSculpt(side: side) }
                    GlyphButton("xmark", "Take the picture away") { change { $0.references.removeAll { $0.side == side } } }
                }
                slider("Opacity", reference.opacity, 0.05...1) { v in change { $0.references[i].opacity = v } }
                slider("Scale", reference.scale, 0.1...4) { v in change { $0.references[i].scale = v } }
            } else {
                Button("\(side.title) picture…") { choosePicture(for: side) }.controlSize(.small)
            }
        }
        SculptCompareSection(editor: editor, mode: mode)
        note("Each picture stands behind the object and shows while the view looks along its side.")
    }

    private func choosePicture(for side: SculptReference.Side) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
        panel.directoryURL = editor.root
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let base = editor.root.standardizedFileURL.path + "/", full = url.standardizedFileURL.path
        let path = full.hasPrefix(base) ? String(full.dropFirst(base.count)) : full
        change { $0.references.append(SculptReference(side: side, path: path)) }
    }
}

/// A brush's falloff drawn as points from its center, left, to its rim, right; drag a point to change it.
struct FalloffCurveEditor: View {
    let values: [Float]
    let update: ([Float]) -> Void

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size, place = { (i: Int) -> CGPoint in
                CGPoint(x: size.width * CGFloat(i) / CGFloat(max(1, values.count - 1)), y: size.height * CGFloat(1 - values[i]))
            }
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: size.height))
                    for i in values.indices { path.addLine(to: place(i)) }
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.closeSubpath()
                }.fill(Ink.mint.opacity(0.14))
                Path { path in
                    for i in values.indices { if i == 0 { path.move(to: place(i)) } else { path.addLine(to: place(i)) } }
                }.stroke(Ink.mint, lineWidth: 1.4)
                ForEach(values.indices, id: \.self) { i in
                    Circle().fill(Ink.text).frame(width: 6, height: 6).position(place(i))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard values.count > 1 else { return }
                let i = Int((drag.location.x / max(1, size.width) * CGFloat(values.count - 1)).rounded())
                var next = values
                next[max(0, min(values.count - 1, i))] = Float(max(0, min(1, 1 - drag.location.y / max(1, size.height))))
                update(next)
            })
        }.padding(4).well()
    }
}

/// Sculpt mode in the stage bar: on and off for a sculpt, and "Sculpt this" for a shape, mesh or model.
struct SculptModeButton: View {
    @ObservedObject var editor: Editor
    @State private var offering = false

    var body: some View {
        GlyphButton("hand.draw", editor.sculptMode != nil ? "Leave sculpt mode  ⇧Tab"
                        : editor.selectedSculpt != nil ? "Sculpt the selected object  ⇧Tab" : "Sculpt this: make a sculpt from the selected object",
                    active: editor.sculptMode != nil) {
            if editor.sculptMode != nil || editor.selectedSculpt != nil { editor.toggleSculptMode() } else { offering = true }
        }
        .disabled(!editor.canSculpt && editor.sculptMode == nil)
        .popover(isPresented: $offering, arrowEdge: .bottom) {
            if let source = editor.sculptSource { SculptThisForm(editor: editor, source: source) { offering = false }.padding(12).frame(width: 260) }
        }
    }
}

/// How finely to make a sculpt, with the size it would have.
struct SculptThisForm: View {
    let editor: Editor
    let source: SculptSource
    var done: () -> Void = {}
    @State private var levels: Int?
    @State private var multires = false

    var body: some View {
        let cap = multires ? MultiresSculpt.maximumLevel : 6
        let chosen = min(cap, levels ?? editor.proposedSubdivision(source))
        let size = multires
            ? (try? MultiresSculpt.predictedSize(of: editor.game.sculptSourcePolygons(source), levels: chosen))
            : (try? editor.game.sculptSize(from: source, subdivide: chosen))
        VStack(alignment: .leading, spacing: 8) {
            Text("Sculpt this").font(.system(size: 12, weight: .semibold))
            Stepper("Subdivide \(chosen) \(chosen == 1 ? "time" : "times")", value: Binding(get: { chosen }, set: { levels = $0 }), in: 0...cap)
                .controlSize(.small)
            Toggle("Keep subdivision levels", isOn: $multires).toggleStyle(.checkbox).controlSize(.small)
                .help("Store each subdivision level so you can step between coarse and fine detail")
            if let size {
                Text("\(size.vertices.formatted()) vertices · \(size.faces.formatted()) faces")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(size.vertices > 4_000_000 ? Ink.gold : Ink.muted)
            }
            Text("Makes a sculpt asset and draws the object with it, as one step that undo takes back.")
                .font(.system(size: 10.5)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Sculpt") {
                    editor.sculptThis(subdivide: chosen, multires: multires)
                    done()
                }.keyboardShortcut(.defaultAction).controlSize(.small)
            }
        }
    }
}

/// The way into sculpt mode from the inspector's Geometry group.
struct SculptEntry: View {
    @ObservedObject var editor: Editor
    let item: Entity
    @State private var offering = false

    var body: some View {
        HStack {
            if let sculpt = editor.game.sculpt(item.mesh) {
                Text("Sculpt · \(sculpt.vertexCount.formatted()) vertices").foregroundStyle(Ink.muted)
                Spacer()
                Button("Sculpt") { editor.enterSculptMode() }.controlSize(.small).help("Sculpt mode  ⇧Tab")
            } else if let source = editor.sculptSource {
                Text("No sculpt").foregroundStyle(Ink.muted)
                Spacer()
                Button("Sculpt this…") { offering = true }.controlSize(.small)
                    .popover(isPresented: $offering, arrowEdge: .leading) {
                        SculptThisForm(editor: editor, source: source) { offering = false }.padding(12).frame(width: 260)
                    }
            }
        }
    }
}

/// Key hints under the viewport in sculpt mode.
struct SculptModeHints: View {
    var body: some View {
        hint("Drag", "Sculpt"); hint("⇧", "Smooth"); hint("⌘", "Invert"); hint("F", "Radius"); hint("⇧F", "Strength")
        hint("X Y Z", "Mirror"); hint("M B L", "Mask"); hint("⌃ click", "Mask group"); hint("H", "Hide group"); hint(".", "Frame")
        hint("⌥ drag", "Orbit"); hint("⇧Tab", "Done")
    }

    private func hint(_ key: String, _ task: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 10, weight: .semibold)).padding(.horizontal, 4).frame(height: 16)
                .background(Ink.raised, in: RoundedRectangle(cornerRadius: 3))
            Text(task).foregroundStyle(Ink.muted).font(.system(size: 10))
        }
    }
}
#endif
