#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    func setBodyKind(_ kind: Meridian.Body.Kind?) {
        modify { item in
            guard let kind else { item.body = nil; return }
            var body = item.body ?? Meridian.Body()
            body.kind = kind
            if kind != .dynamic {
                body.angularVelocity = nil
                body.solidFraction = nil
                body.radiusOfGyration = nil
                HullMode.off.apply(to: &body)
            }
            item.body = body
        }
    }

    func setGeometryError(_ pixels: Double) {
        guard (0...16).contains(pixels) else {
            message = "Choose a mesh error between 0 and 16 pixels. Zero keeps the original mesh."
            return
        }
        environment { $0.geometryError = pixels == 1 ? nil : Float(pixels) }
    }

    func setEmitterBudget(_ count: Double) {
        guard (0...Double(SceneEnvironment.emitterLimit)).contains(count) else {
            message = "Choose between 0 and \(SceneEnvironment.emitterLimit) emitter lights. Zero turns them off."
            return
        }
        environment { $0.emitterBudget = Int(count) == SceneEnvironment.emitterLimit ? nil : Int(count) }
    }

    func setTextureBudget(_ value: Double?) {
        guard let value else { environment { $0.textureBudgetMiB = nil }; return }
        guard let count = Int(exactly: value), (1...16_384).contains(count) else {
            message = "Use a whole number from 1 to 16,384 MiB for the material texture budget."
            return
        }
        environment { $0.textureBudgetMiB = count }
    }

    /// Mesh bindings and the player rig must change in the same undo step.
    func replaceMesh(with key: String) {
        guard var item = entity, item.mesh != key else { return }
        item.mesh = key
        item.animation = nil
        item.clips = nil
        item.retarget = nil
        item.partShading = nil
        item.hair = nil
        item.cloth = nil
        item.garment = nil
        item.liquid = nil
        item.basin = nil
        edit { game in
            if game.avatar?.entity == item.id { try game.setAvatar(nil) }
            try game.upsert(item)
        }
    }
}

/// Commit synchronously when the viewport takes focus, so Save, Test and step changes
/// always see the final text. A partial numeric edit never enters the undo history.
struct Entry: NSViewRepresentable {
    let value: String
    var numeric = true
    var fieldLabel: String?
    var tooltip: String?
    let submit: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.font = numeric ? .monospacedDigitSystemFont(ofSize: 11, weight: .medium) : .systemFont(ofSize: 13, weight: .medium)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.entry = self
        field.isEnabled = context.environment.isEnabled
        field.setAccessibilityLabel(fieldLabel)
        field.toolTip = tooltip ?? value
        if field.currentEditor() == nil && field.stringValue != value { field.stringValue = value }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var entry: Entry
        init(_ entry: Entry) { self.entry = entry }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField, field.stringValue != entry.value else { return }
            let text = field.stringValue
            field.stringValue = entry.value
            entry.submit(text)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            textView.string = entry.value
            control.window?.makeFirstResponder(nil)
            return true
        }
    }
}

struct NumberField: View {
    let value: Double
    var axis: Int?
    var labels = ["X", "Y", "Z"]
    var fieldLabel: String?
    let update: (Double) -> Void
    @State private var hovered = false
    @State private var fieldWidth: CGFloat = 0

    /// Width in points needed to display `text` without ellipsis inside a `NumberField`.
    static func preferredWidth(for text: String, hasAxis: Bool = false) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let measured = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        return max(44, measured + 20 + (hasAxis ? 14 : 0))
    }

    /// Adaptive width for a number field beside a slider: expands for longer decimals while leaving room for the slider.
    static func sliderWidth(for value: Double, min minimum: CGFloat = 62, max maximum: CGFloat = 108) -> CGFloat {
        min(maximum, Swift.max(minimum, preferredWidth(for: SculptFormat.number(value))))
    }

    var body: some View {
        let name = [fieldLabel, axis.map { labels[$0] }].compactMap { $0 }.joined(separator: " ")
        let text = SculptFormat.number(value)
        let full = SculptFormat.fullNumber(value)
        let tip = text == full ? text : "\(text) (\(full))"
        let needed = Self.preferredWidth(for: text, hasAxis: axis != nil)
        let truncated = fieldWidth > 0 && needed > fieldWidth + 1
        HStack(spacing: 4) {
            if let axis { Text(labels[axis]).font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.axes[axis]) }
            Entry(value: text, fieldLabel: name.isEmpty ? nil : name, tooltip: tip) { entered in
                if let parsed = Double(entered), parsed.isFinite { update(parsed) } else { NSSound.beep() }
            }
        }.padding(.horizontal, 7).frame(height: 25).well()
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { fieldWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, w in fieldWidth = w }
            })
            .onHover { hovered = $0 }
            .overlay(alignment: .topTrailing) {
                if hovered && truncated {
                    Text(full)
                        .font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Ink.text).fixedSize()
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Ink.raised, in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Ink.border, lineWidth: 1))
                        .offset(y: -25)
                        .allowsHitTesting(false)
                }
            }
            .help(tip)
    }
}

struct GroupPanel<Content: View>: View {
    let name: String
    let symbol: String
    let content: Content
    @State private var open: Bool

    init(_ name: String, _ icon: String, expanded: Bool = true, @ViewBuilder content: () -> Content) {
        self.name = name; symbol = icon; self.content = content(); _open = State(initialValue: expanded)
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button { open.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: symbol).foregroundStyle(Ink.mint).frame(width: 15)
                    Text(name).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10)).foregroundStyle(Ink.muted)
                }.padding(.horizontal, 15).frame(height: 34).background(Ink.raised.opacity(0.5)).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open { VStack(alignment: .leading, spacing: 9) { content }.padding(.horizontal, 15).padding(.vertical, 12) }
        }
    }
}

struct Inspector: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 1) {
                tab("Inspector", "slider.horizontal.3", mission: false)
                tab("Mission", "flag", mission: true)
                MaterialsTab(editor: editor)
                Spacer()
                if editor.showingMission, editor.game.mission != nil {
                    Button(action: editor.testMission) {
                        Label("Test", systemImage: "play.fill").font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 9).frame(height: 25).foregroundStyle(Ink.mint)
                            .background(Ink.mint.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                    }.buttonStyle(.plain).help("Test the mission from the beginning. Esc restores your scene.")
                } else if !editor.showingMission && !editor.showingMaterials && editor.selection != .world {
                    GlyphButton("plus.square.on.square", "Duplicate  ⌘D", action: editor.duplicate)
                    GlyphButton("trash", "Delete object and descendants", action: editor.deleteSelection)
                }
            }.padding(.horizontal, 9).frame(height: 42)
            if editor.showingMission {
                MissionPanel(editor: editor)
            } else if editor.showingMaterials {
                ScrollView { MaterialLibraryPanel(editor: editor, studio: editor.materialStudio).padding(.bottom, 14) }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if editor.tool == .sculpt { BrushPanel(editor: editor); world }
                        else if editor.selectedIDs.count > 1 { MultiInspector(editor: editor) }
                        else if let item = editor.entity { object(editor.shown(item)).id(item.id) }
                        else if let light = editor.shownLight { illumination(light) }
                        else { world }
                    }.padding(.bottom, 14)
                }.id(editor.tool == .sculpt ? "brush" : editor.selectedIDs.count > 1 ? "multi"
                     : (editor.entity.map { "entity:\($0.id)" } ?? "scene"))
                .dropDestination(for: AssetDragPayload.self) { items, _ in
                    items.contains { editor.dropAssetOnInspector($0) }
                }
            }
        }
    }

    private func tab(_ label: String, _ symbol: String, mission: Bool) -> some View {
        let selected = mission == editor.showingMission && (mission || !editor.showingMaterials)
        return Button {
            editor.showingMaterials = false
            if mission { editor.showMission() }
            else { editor.focusViewport(); editor.showingMission = false }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                // Three named tabs and the object buttons do not fit the panel, so only the open tab is named.
                if selected { Text(label).fixedSize() }
                if mission, let count = editor.game.mission?.steps.count {
                    Text("\(count)").font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.gold)
                }
            }.font(.system(size: 11, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 8).frame(height: 26).foregroundStyle(selected ? Ink.mint : Ink.muted)
                .background(selected ? Ink.mint.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }.buttonStyle(.plain).help(mission ? "Mission: edit the mission and test objectives" : "Inspector: inspect the selection")
            .accessibilityLabel(label)
    }

    @ViewBuilder private func object(_ item: Entity) -> some View {
        let collider = containsCollision(item)
        HStack(spacing: 9) {
            Image(systemName: "cube").foregroundStyle(Ink.mint)
            Entry(value: item.id, numeric: false) { editor.rename(item.id, to: $0) }
        }.padding(.horizontal, 10).frame(height: 30).well().padding(.horizontal, 14).padding(.bottom, 12)
        VStack(spacing: 7) {
            Toggle("Stream static scenery", isOn: Binding(get: { item.streamed == true }, set: { enabled in
                editor.modify { $0.streamed = enabled ? true : nil }
            })).controlSize(.small)
                .help("Enable streaming in World. Selected, animated and simulated objects stay at full detail.")
            choice("Mesh", value: item.mesh, options: editor.game.meshNames, optional: false) { key in
                if let key { editor.replaceMesh(with: key) }
            }.disabled(item.fracture != nil)
                .help("Changing the mesh clears its animation, player binding and mesh-specific simulation settings.")
            choice("Parent", value: item.parent, options: parents(for: item, collider: collider)) { parent in
                guard parent != item.parent else { return }
                editor.edit { try $0.reparent(item.id, to: parent) }
                editor.choose(.entity(item.id))
            }.disabled(item.body?.kind == .dynamic || item.fracture != nil || item.isFluid)
            if let parent = item.parent.flatMap({ editor.game.entities[$0] }),
               let model = editor.game.model(parent.mesh), !model.jointNames.isEmpty {
                choice("Joint", value: item.joint, options: model.jointNames) { name in
                    editor.modify { $0.joint = name }
                }.disabled(collider)
                if collider {
                    Text("Remove colliders from this branch to follow a joint.")
                        .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                } else if item.joint != nil {
                    Text("Follows the animated joint. Transform is relative to the model’s rest pose.")
                        .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            if item.retarget == nil, let model = editor.game.model(item.mesh), !model.animations.isEmpty {
                choice("Clip", value: item.animation, options: model.animations) { name in editor.modify { $0.animation = name } }
            }
        }.padding(.horizontal, 15).padding(.bottom, 12)
        if let wall = item.fracture { WallPanel(editor: editor, wall: wall) }
        if let shape = editor.game.shapes[item.mesh], shape.kind == "hair" {
            GroupPanel("Hair groom", "wind") {
                ShapeFields(editor: editor, key: item.mesh, recipe: shape)
                groomSettings(item.hair ?? HairSettings())
            }
        }
        if let groom = editor.game.groom(item.mesh) {
            GroupPanel("Hair groom", "wind") {
                HStack {
                    Text("\(groom.guides.count) authored guides")
                    Spacer()
                    Button("Groom…") { editor.enterGroomMode() }.controlSize(.small)
                }
                groomSettings(item.hair ?? HairSettings())
            }
        }
        if let binding = editor.game.bindings[item.mesh] { RigPanel(editor: editor, item: item, binding: binding) }
        if let model = editor.game.model(item.mesh), !model.jointNames.isEmpty {
            if item.parent == nil && item.retarget == nil && !model.animations.isEmpty {
                PlayerModelPanel(editor: editor, actor: item, model: model)
            }
            RetargetPanel(editor: editor, item: item, target: model)
        }
        if let model = editor.game.model(item.mesh), item.garment != nil || !model.jointNames.isEmpty {
            garmentPanel(item, model: model)
        }
        if let shape = editor.game.shapes[item.mesh], shape.kind == "plane", item.deformable == nil {
            clothPanel(item, segments: shape.segments)
        }
        if DeformablePanel.shows(item, in: editor.game) { DeformablePanel(editor: editor, item: item) }
        if CellFracturePanel.shows(item) { CellFracturePanel(editor: editor, item: item) }
        ForceFieldPanel(editor: editor, item: item)
        SmokeVolumePanel(editor: editor, item: item)
        ParticlePanel(editor: editor, item: item)
        AreaLightPanel(editor: editor, item: item)
        if let basin = item.basin {
            BasinPanel(editor: editor, id: item.id, settings: basin)
        } else if item.mesh == "cube", item.fracture == nil, item.deformable == nil {
            liquidPanel(item)
        }
        if item.camera != nil { CameraPanel(editor: editor, item: item) }
        GroupPanel("Transform", "move.3d") {
            if editor.keyingActive, editor.poseTimelineClip == nil, editor.carriesCollider(item.id) {
                let path = AnimationRegistry.kinematic.path
                let held = editor.timelineDocument?.track(.entity(item.id), path)?.sample(at: editor.keyTick) == [1]
                Button(held ? "Release to physics" : "Drive colliders") {
                    editor.keyColliderControl(item.id, driven: !held)
                }
                .controlSize(.small)
                .help("Key rigid motion for this object and its fixtures. Dynamic bodies keep the final linear and angular velocity when released.")
                .keyable(editor, .entity(item.id), path)
            }
            vector("Position · m", item.position) { axis, value in editor.modify { $0.position[axis] = value } }
                .keyable(editor, .entity(item.id), "position")
            if item.fracture != nil || item.isFluid {
                number("Yaw · °", Double(item.yaw) * 180 / .pi) { v in editor.modify { $0.yaw = Float(v * .pi / 180) } }
                    .keyable(editor, .entity(item.id), "yaw")
            } else {
                let angles = D3(Double(item.pitch ?? 0), Double(item.yaw), Double(item.roll ?? 0)) * (180 / .pi)
                vector("Rotation · °", angles) { axis, value in
                    let angle = Float(value * .pi / 180)
                    editor.modify {
                        if axis == 0 { $0.pitch = angle } else if axis == 1 { $0.yaw = angle } else { $0.roll = angle }
                    }
                }.keyable(editor, .entity(item.id), "rotation")
            }
            if !item.isFluid {
                vector("Scale", D3(item.scale)) { axis, value in editor.modify { $0.scale[axis] = Float(value) } }
                    .keyable(editor, .entity(item.id), "scale")
            }
        }
        geometryPanel(item)
        if !item.isFluid {
            PhysicalMaterialPanel(editor: editor, item: item)
            MaterialAssignmentPanel(editor: editor, item: item)
            if item.visualMaterial == nil { materialPanel(item) }
        } else {
            GroupPanel("Liquid surface", "drop") {
                tint("Base color", item.liquidColor) { color in editor.modify { $0.color = color } }
                    .keyable(editor, .entity(item.id), "color")
                slider("Roughness", item.liquidRoughness) { value in editor.modify { $0.roughness = value } }
                    .keyable(editor, .entity(item.id), "roughness")
                materialMaps(item)
                    .help("Albedo tints the liquid. Normal affects refraction. ORM supplies occlusion and roughness.")
            }
        }
        attachments(item)
    }

    private func materialPanel(_ item: Entity) -> some View {
        GroupPanel("Material", "circle.lefthalf.filled") {
            choice("Shader", value: item.shading?.rawValue, options: ShadingModel.allCases.map(\.rawValue)) { name in
                editor.modify { $0.shading = name.flatMap(ShadingModel.init(rawValue:)) }
            }
            if let model = editor.game.model(item.mesh), model.parts.count > 1 {
                PartMaterials(editor: editor, item: item, model: model)
            }
            tint("Base color", item.color) { color in editor.modify { $0.color = color } }
                .keyable(editor, .entity(item.id), "color")
            slider("Metallic", item.metallic) { value in editor.modify { $0.metallic = value } }
                .keyable(editor, .entity(item.id), "metallic")
            slider("Roughness", item.roughness) { value in editor.modify { $0.roughness = value } }
                .keyable(editor, .entity(item.id), "roughness")
            materialMaps(item)
            if item.texture != nil || editor.game.model(item.mesh) != nil {
                slider("Cutout", item.alphaCutoff ?? 0) { v in editor.modify { $0.alphaCutoff = v > 0 ? v : nil } }
                    .keyable(editor, .entity(item.id), "alphaCutoff")
                    .help("Alpha threshold. Zero restores the original material.")
            }
            vector("Emission · linear RGB", D3(item.emission), ["R", "G", "B"]) { axis, value in
                editor.modify { $0.emission[axis] = Float(value) }
            }.keyable(editor, .entity(item.id), "emission")
            slider("Strength", item.emissionStrength ?? 1, maximum: 32) { v in editor.modify { $0.emissionStrength = v == 1 ? nil : v } }
                .keyable(editor, .entity(item.id), "emissionStrength")
                .help("Multiplies the emission colour and map. One leaves them as they are.")
            Toggle("Emission lights the scene", isOn: Binding(get: { item.lightsFromEmission }, set: { lit in
                editor.modify { $0.emissionLight = lit == ($0.light == nil) ? nil : lit }
            })).controlSize(.small)
                .help("Whether the real-time renderers light other surfaces from this glow. Off by default beside an attached light, which already stands for it. Path tracing always lights.")
        }
    }

    @ViewBuilder private func materialMaps(_ item: Entity) -> some View {
        let model = editor.game.model(item.mesh)
        let source = model?.parts.count == 1 ? model?.parts.first?.material : nil
        map("Albedo", item.texture, kind: "texture", source: source?.albedo) { key in editor.modify { $0.texture = key } }
        map("Normal", item.normalMap, kind: "normal", source: source?.normalMap) { key in editor.modify { $0.normalMap = key } }
        map("ORM", item.orm, kind: "orm", source: source?.orm) { key in editor.modify { $0.orm = key } }
        map("Emission", item.emissionMap, kind: "texture", source: source?.emissionMap) { key in editor.modify { $0.emissionMap = key } }
    }

    @ViewBuilder private func geometryPanel(_ item: Entity) -> some View {
        if let storage = editor.game.geometryStorage(item.mesh), let recipe = editor.game.shapes[item.mesh] {
            GroupPanel("Geometry", "square.3.layers.3d") {
                Text("\(storage.instances.formatted()) instances · \(storage.prototypes) shared sources").foregroundStyle(Ink.muted)
                ShapeFields(editor: editor, key: item.mesh, recipe: recipe)
                Text("Use Realize before polygon edits or mesh export.").font(.caption).foregroundStyle(.secondary)
            }
        } else if !item.isFluid, let mesh = editor.game.mesh(item.mesh) {
            GroupPanel("Geometry", "square.3.layers.3d") {
                HStack {
                    Text("\((mesh.indexCount / 3).formatted()) triangles").foregroundStyle(Ink.muted)
                    Spacer()
                    Button("Export OBJ…") { editor.exportMesh(item.mesh) }.controlSize(.small)
                }
                if let shape = editor.game.shapes[item.mesh], shape.kind != "hair" {
                    ShapeFields(editor: editor, key: item.mesh, recipe: shape)
                }
                MeshEditEntry(editor: editor, item: item)
                SculptEntry(editor: editor, item: item)
                Button("Bake detail onto this…", action: editor.openDetailBake).controlSize(.small)
            }
        } else if let model = editor.game.model(item.mesh) {
            ModelGeometryPanel(model: model) {
                MeshEditEntry(editor: editor, item: item)
                SculptEntry(editor: editor, item: item)
                Button("Bake detail onto this…", action: editor.openDetailBake).controlSize(.small)
            }
        }
    }

    @ViewBuilder private func attachments(_ item: Entity) -> some View {
        GroupPanel("Attached light", "lightbulb", expanded: item.light != nil) {
            Toggle("Follow this object", isOn: Binding(get: { item.light != nil }, set: { enabled in
                editor.modify { $0.light = enabled ? PointLight(position: .zero) : nil }
            })).controlSize(.small)
            if let light = item.light { lightFields(light, local: true) }
        }
        audioPanel(item)
        roomPanel(item)
        if !item.isFluid, item.parent == nil, item.body == nil, item.solid != true, item.velocity == .zero, item.spin == 0 {
            NavigationPanel(editor: editor, actor: item)
                .id(item.id)
        }
        MappingPanel(editor: editor, mapping: item.uv ?? UVMapping())
        if item.fracture == nil && item.cloth == nil && item.deformable == nil && !item.isFluid { physics(item) }
        if item.body?.kind == .trigger { TriggerPanel(editor: editor, volume: item.id) }
        LogicPanel(editor: editor, owner: item.id)
        if JointPanel.shows(item, in: editor.game) {
            JointPanel(editor: editor, item: item)
        }
        RagdollPanel(editor: editor, item: item)
        if item.solid == true || (item.body != nil && item.body?.kind != .trigger) {
            GroupPanel("Footsteps", "shoeprints.fill") {
                choice("Surface", value: item.surface?.rawValue, options: FootstepSurface.allCases.map(\.rawValue),
                       fallback: "Auto · " + editor.game.surfaceMaterial(of: item).rawValue) { selection in
                    editor.modify { $0.surface = selection.flatMap(FootstepSurface.init(rawValue:)) }
                }.help("Surface category for footstep variations. A physical material can override the contact properties.")
            }
        }
    }

    private func followsJoint(_ item: Entity) -> Bool {
        var current: Entity? = item
        while let node = current {
            if node.joint != nil { return true }
            current = node.parent.flatMap { editor.game.entities[$0] }
        }
        return false
    }

    private func containsCollision(_ root: Entity) -> Bool {
        let entities = editor.game.entities
        return entities.values.contains { item in
            guard item.solid == true || item.body != nil else { return false }
            var id: String? = item.id
            while let key = id {
                if key == root.id { return true }
                id = entities[key]?.parent
            }
            return false
        }
    }

    private func parents(for item: Entity, collider: Bool) -> [String] {
        let entities = editor.game.entities
        return entities.keys.filter { id in
            var ancestor: String? = id
            while let key = ancestor {
                if key == item.id || (collider && entities[key]?.joint != nil) { return false }
                ancestor = entities[key]?.parent
            }
            return true
        }.sorted()
    }

    private func physics(_ item: Entity) -> some View {
        GroupPanel("Motion & collision", "waveform.path.ecg") {
            let visualOnly = followsJoint(item)
            let kinds = Meridian.Body.Kind.allCases.filter { $0 != .dynamic || item.parent == nil }.map(\.rawValue)
            choice("Body", value: item.body?.kind.rawValue, options: kinds) { name in
                editor.setBodyKind(name.flatMap(Meridian.Body.Kind.init(rawValue:)))
            }.disabled(visualOnly)
            if let body = item.body {
                ColliderSection(editor: editor, item: item)
                if body.kind == .dynamic {
                    if body.solidFraction == nil {
                        number("Mass · kg", Double(body.mass)) { v in editor.modify { $0.body?.mass = Float(v) } }
                    } else {
                        LabeledContent("Derived mass · kg", value: String(format: "%.6g", body.mass)).monospacedDigit()
                            .help("Set Solid volume to 0% in Physical material to edit mass directly.")
                    }
                    number("Gravity scale", Double(body.gravity)) { v in editor.modify { $0.body?.gravity = Float(v) } }
                    if let radii = body.radiusOfGyration {
                        vector("Gyration radii · m", D3(radii)) { axis, value in
                            editor.modify { $0.body?.radiusOfGyration?[axis] = Float(value) }
                        }.help("Each principal moment equals mass times the corresponding squared radius.")
                        Button("Use collider inertia") { editor.modify { $0.body?.radiusOfGyration = nil } }
                            .controlSize(.small)
                    } else {
                        Button("Customize inertia") {
                            guard let state = editor.game.bodyReport(item.id) else { return }
                            let radii = V3((state.principalInertia / state.mass).squareRoot())
                            editor.modify { $0.body?.radiusOfGyration = radii }
                        }.controlSize(.small)
                    }
                    hullFields(body, scale: item.scale)
                    let degrees = D3(body.angularVelocity ?? .zero) * (180 / .pi)
                    vector("Angular velocity · °/s", degrees) { axis, value in
                        editor.modify { entity in
                            var omega = entity.body?.angularVelocity ?? .zero
                            omega[axis] = Float(value * .pi / 180)
                            entity.body?.angularVelocity = omega == .zero ? nil : omega
                        }
                    }
                }
                if body.kind != .trigger {
                    if let key = editor.game.physicalMaterialName(of: item) {
                        Text("Friction \(body.friction, specifier: "%.3g")  ·  Bounce \(body.restitution, specifier: "%.3g")")
                            .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                            .help("These values come from the physical material \(key).")
                    } else {
                        slider("Friction", body.friction) { v in editor.modify { $0.body?.friction = v } }
                        slider("Bounce", body.restitution) { v in editor.modify { $0.body?.restitution = v } }
                    }
                }
            } else {
                Toggle("Solid box", isOn: Binding(get: { item.solid == true }, set: { v in editor.modify { $0.solid = v } }))
                    .toggleStyle(.switch).controlSize(.mini).disabled(visualOnly)
            }
            if visualOnly {
                Text("Joint attachments are visual only.").font(.system(size: 10)).foregroundStyle(Ink.muted)
            } else {
                Text(item.body?.shape == .sphere ? "Sphere diameter follows the smallest scale axis." : "Box dimensions follow transform scale.")
                    .font(.system(size: 10)).foregroundStyle(Ink.muted)
            }
            vector("Velocity · m/s", item.velocity) { axis, value in editor.modify { $0.velocity[axis] = value } }
            number("Spin · °/s", Double(item.spin) * 180 / .pi) { v in editor.modify { $0.spin = Float(v * .pi / 180) } }
            if item.mesh == "cube", item.body == nil, item.parent == nil,
               item.spin == 0, item.velocity == .zero, (item.pitch ?? 0) == 0, (item.roll ?? 0) == 0 {
                Button("Make breakable wall") { editor.modify { $0.solid = true; $0.fracture = Fracture() } }
                    .controlSize(.small)
            }
        }
    }

    private func illumination(_ light: PointLight) -> some View {
        GroupPanel(light.cone == nil ? "Point light" : "Spotlight", "lightbulb") {
            lightFields(light, local: false)
        }
    }

    @ViewBuilder private func lightFields(_ light: PointLight, local: Bool) -> some View {
        let key = { (path: String) in editor.lightKey(local: local, path) }
        vector(local ? "Local offset" : "Position · m", light.position) { axis, value in
            editor.modifyLight { $0.position[axis] = value }
        }.keyable(editor, key("position")?.target, key("position")?.path ?? "")
        tint("Color", light.color) { color in editor.modifyLight { $0.color = color } }
            .keyable(editor, key("color")?.target, key("color")?.path ?? "")
        number("Intensity", Double(light.intensity)) { value in editor.modifyLight { $0.intensity = Float(value) } }
            .keyable(editor, key("intensity")?.target, key("intensity")?.path ?? "")
        number("Radius · m", Double(light.radius)) { value in editor.modifyLight { $0.radius = Float(value) } }
            .keyable(editor, key("radius")?.target, key("radius")?.path ?? "")
        Toggle("Spotlight", isOn: Binding(get: { light.cone != nil }, set: { enabled in
            editor.modifyLight { $0.cone = enabled ? SpotCone() : nil }
        })).controlSize(.small)
        if let cone = light.cone {
            vector(local ? "Local axis" : "Direction", D3(cone.direction)) { axis, value in
                editor.modifyLight { $0.cone?.direction[axis] = Float(value) }
            }
            number("Inner · °", Double(cone.inner) * 180 / .pi) { value in
                editor.modifyLight { $0.cone?.inner = Float(value * .pi / 180) }
            }.keyable(editor, key("cone.inner")?.target, key("cone.inner")?.path ?? "")
            number("Outer · °", Double(cone.outer) * 180 / .pi) { value in
                editor.modifyLight { $0.cone?.outer = Float(value * .pi / 180) }
            }.keyable(editor, key("cone.outer")?.target, key("cone.outer")?.path ?? "")
            slider("Fog beam", cone.scattering ?? 0, maximum: 8) { value in
                editor.modifyLight { $0.cone?.scattering = value == 0 ? nil : value }
            }
            Toggle("Casts shadow", isOn: Binding(get: { light.castsShadow == true }, set: { enabled in
                editor.modifyLight { $0.castsShadow = enabled ? true : nil }
            })).controlSize(.small)
            Text("Half angles from the beam axis. The light fades between the two rings.")
                .foregroundStyle(Ink.muted).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
        }
        LightLinkingFields(collections: (editor.game.collections ?? []).map(\.name).sorted(),
                           include: light.includeCollections, exclude: light.excludeCollections) { inc, exc in
            editor.modifyLight { $0.includeCollections = inc; $0.excludeCollections = exc }
        }
    }

    @ViewBuilder private var world: some View {
        let game = editor.game
        let env = editor.shownEnvironment
        EnvironmentPresetPanel(editor: editor)
        WorldPhysicsPanel(editor: editor)
        WorldStreamingPanel(editor: editor)
        PhysicalMaterialPanel(editor: editor, item: nil)
        GroupPanel("Environment", "sun.max") {
            Text(game.terrainEnabled ? "Terrain · Seed \(game.seed)" : "Empty stage").foregroundStyle(Ink.muted)
            if game.terrainEnabled && editor.tool != .sculpt {
                Button("Sculpt terrain  ·  5") { editor.activate(.sculpt) }.controlSize(.small)
            }
            slider("Indirect", env.indirect ?? 0, maximum: 4) { v in editor.environment { $0.indirect = v == 0 ? nil : v } }
                .keyable(editor, .environment, "indirect")
                .help("Ray-traced indirect lighting · 0 off, 1 natural, up to 4× bounce intensity")
            Text((env.indirect ?? 0) == 0 ? "Ray-traced GI off" : "Ray-traced global illumination")
                .font(.system(size: 10)).foregroundStyle(Ink.muted)
            vector("Sun direction", D3(env.sunDirection)) { axis, v in editor.environment { $0.sunDirection[axis] = Float(v) } }
                .keyable(editor, .environment, "sunDirection")
            vector("Sunlight · linear RGB", D3(env.sunColor), ["R", "G", "B"]) { axis, v in editor.environment { $0.sunColor[axis] = Float(v) } }
                .keyable(editor, .environment, "sunColor")
            number("Fog density", Double(env.fogDensity)) { v in editor.environment { $0.fogDensity = Float(v) } }
                .keyable(editor, .environment, "fogDensity")
            number("Sun shadow radius · m", Double(env.shadowRadius ?? 60)) { v in
                editor.environment { $0.shadowRadius = v == 60 ? nil : Float(v) }
            }
            number("Emitter lights", Double(env.emitterBudget ?? SceneEnvironment.emitterLimit), update: editor.setEmitterBudget)
                .help("Most lights the real-time renderers make from emitting surfaces, 0 to 32. Fainter ones merge. Zero turns them off.")
            number("Mesh error · px", Double(env.geometryError ?? 1), update: editor.setGeometryError)
                .help("Maximum projected displacement for simplified static meshes. Use 0 for full detail or 1 for the default.")
            Toggle("Limit material textures", isOn: Binding(get: { env.textureBudgetMiB != nil }, set: { enabled in
                editor.setTextureBudget(enabled ? 512 : nil)
            })).controlSize(.small)
                .help("Soft Metal texture budget. Critical coverage and shoreline maps keep full resolution.")
            if let budget = env.textureBudgetMiB {
                number("Texture budget · MiB", Double(budget)) { editor.setTextureBudget($0) }
            }
            Button("Add point light", action: editor.addLight).controlSize(.small)
        }
        GroupPanel("Image lighting", "pano") {
            let skies = game.meridianAssets.keys.filter { game.environmentProbe($0) != nil }.sorted()
            choice("Panorama", value: env.skyLight?.map, options: skies) { key in
                editor.environment { $0.skyLight = key.map { SkyLight(map: $0) } }
            }
            Button("Import HDR panorama…") { editor.importPanel(kind: "environment") }.controlSize(.small)
            if let sky = env.skyLight {
                number("Rotation · °", Double(sky.rotation) * 180 / .pi) { v in
                    editor.environment { $0.skyLight?.rotation = Float(v * .pi / 180) }
                }
                number("Intensity", Double(sky.intensity)) { v in editor.environment { $0.skyLight?.intensity = Float(v) } }
                    .keyable(editor, .environment, "skyLight.intensity")
                number("Background", Double(sky.background)) { v in editor.environment { $0.skyLight?.background = Float(v) } }
                    .keyable(editor, .environment, "skyLight.background")
                number("Sky horizon · °", Double(sky.horizon ?? 0) * 180 / .pi) { v in
                    editor.environment { $0.skyLight?.horizon = v == 0 ? nil : Float(v * .pi / 180) }
                }.help("Lift the bottom of the sky panorama above nearby objects. Lighting keeps the full panorama.")
                slider("Blur", sky.blur, maximum: 12) { v in editor.environment { $0.skyLight?.blur = v } }
                vector("Tint", D3(sky.tint), ["R", "G", "B"]) { i, v in editor.environment { $0.skyLight?.tint[i] = Float(v) } }
                    .keyable(editor, .environment, "skyLight.tint")
            }
        }
        WeatherPanel(editor: editor)
        soundMixer(env.soundMix ?? SoundMix())
        FootstepBankPanel(editor: editor)
        GroupPanel("Camera", "camera") {
            vector("Position · m", game.camera.position) { axis, v in updateCamera { $0.position[axis] = v } }
            number("Yaw · °", Double(game.camera.yaw) * 180 / .pi) { v in updateCamera { $0.yaw = Float(v * .pi / 180) } }
            number("Pitch · °", Double(game.camera.pitch) * 180 / .pi) { v in updateCamera { $0.pitch = Float(v * .pi / 180) } }
            Toggle("Orthographic", isOn: Binding(get: { game.camera.isOrthographic }, set: { enabled in
                updateCamera { $0.orthographicHeight = enabled ? $0.frameHeight(at: 10) : nil }
            }))
            if let height = game.camera.orthographicHeight {
                number("Vertical span · m", Double(height)) { v in updateCamera { $0.orthographicHeight = Float(v) } }
            } else {
                number("Vertical FOV · °", Double(game.camera.fovY) * 180 / .pi) { v in updateCamera { $0.fovY = Float(v * .pi / 180) } }
            }
            number("Near clip · m", Double(game.camera.near)) { v in updateCamera { $0.near = Float(v) } }
            number("Far clip · m", Double(game.camera.far)) { v in updateCamera { $0.far = Float(v) } }
            if !game.camera.isOrthographic {
                LensPanel(lens: game.camera.lens, targeted: false) { lens in updateCamera { $0.lens = lens } }
            }
        }
    }

    private func updateCamera(_ change: (inout Camera) -> Void) {
        var camera = editor.game.camera
        change(&camera)
        guard camera.isValid else { editor.message = "Check the camera angles, projection and clipping planes."; return }
        editor.edit { $0.camera = camera }
    }

    private func map(_ label: String, _ value: String?, kind: String, source: Texture2D?,
                     update: @escaping (String?) -> Void) -> some View {
        HStack(spacing: 2) {
            choice(label, value: value, options: editor.game.meridianAssets.filter { $0.value.kind == kind }.keys.sorted(),
                   fallback: source == nil ? "None" : "Embedded", update: update)
            if let texture = value.flatMap(editor.game.texture) ?? source {
                TextureDimensions(texture: texture)
            }
            GlyphButton("plus", "Load \(label) map · PNG, PPM or EXR") { editor.importPanel(kind: kind) }
        }
    }

    private func tint(_ title: String, _ value: V3, update: @escaping (V3) -> Void) -> some View {
        let color = Color(.sRGBLinear, red: Double(value.x), green: Double(value.y), blue: Double(value.z))
        return HStack {
            Text(title).foregroundStyle(Ink.muted)
            Spacer()
            RoundedRectangle(cornerRadius: 4).fill(color).frame(width: 89, height: 16)
            ColorPicker(title, selection: Binding(get: { color }, set: { picked in
                let rgb = picked.resolve(in: EnvironmentValues())
                update(V3(max(0, rgb.linearRed), max(0, rgb.linearGreen), max(0, rgb.linearBlue)))
            }), supportsOpacity: false).labelsHidden()
        }
    }

    func slider(_ title: String, _ value: Float, maximum: Float = 1, update: @escaping (Float) -> Void) -> some View {
        HStack(spacing: 7) {
            Text(title).lineLimit(1).minimumScaleFactor(0.8).frame(width: 66, alignment: .leading).foregroundStyle(Ink.muted)
            Slider(value: Binding(get: { value }, set: { update($0) }), in: 0...maximum, step: 0.01) { changing in
                if changing { editor.beginGesture() } else { editor.finishGesture() }
            }.controlSize(.small).accessibilityLabel(title)
            Text(String(format: "%.2f", value)).font(.system(size: 11, design: .monospaced))
                .frame(width: 40, height: 22).well()
        }
    }
}

struct LensPanel: View {
    let lens: CameraLens?
    let targeted: Bool
    let update: (CameraLens?) -> Void

    var body: some View {
        Toggle("Depth of field", isOn: Binding(get: { lens != nil },
            set: { update($0 ? CameraLens(fStop: 2.8, focusDistance: targeted ? nil : 5) : nil) }))
        if let lens {
            number("Aperture · f/", Double(lens.fStop)) { value in
                var next = lens
                next.fStop = Float(value)
                update(next)
            }
            if targeted {
                Toggle("Track focus on target", isOn: Binding(get: { lens.focusDistance == nil }, set: { on in
                    var next = lens
                    next.focusDistance = on ? nil : 5
                    update(next)
                }))
            }
            if !targeted || lens.focusDistance != nil {
                number("Focus · m", Double(lens.focusDistance ?? 5)) { value in
                    var next = lens
                    next.focusDistance = Float(value)
                    update(next)
                }
            }
            number("Sensor height · mm", Double(lens.sensorHeightMM ?? 24)) { value in
                var next = lens
                next.sensorHeightMM = Float(value)
                update(next)
            }
            number("Shot shadow radius · m", Double(lens.shadowRadius ?? 0)) { value in
                var next = lens
                next.shadowRadius = value == 0 ? nil : Float(value)
                update(next)
            }.help("A tighter radius resolves finer shadows in a close-up. Set zero to follow the environment.")
        }
    }
}

@MainActor func choice(_ label: String, value: String?, options: [String], optional: Bool = true,
                       fallback: String = "None", labelWidth: CGFloat = 60, update: @escaping (String?) -> Void) -> some View {
    HStack(spacing: 6) {
        Text(label).foregroundStyle(Ink.muted).frame(width: labelWidth, alignment: .leading)
        Menu {
            if optional { Button(fallback) { update(nil) } }
            ForEach(options, id: \.self) { option in Button(option) { update(option) } }
        } label: {
            HStack {
                Text(value ?? fallback).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(Ink.muted)
            }.padding(.horizontal, 8).frame(height: 25).well()
        }.menuStyle(.borderlessButton).menuIndicator(.hidden)
            .accessibilityLabel(label).accessibilityValue(value ?? fallback)
    }
}

@MainActor func vector(_ title: String, _ value: D3, _ labels: [String] = ["X", "Y", "Z"],
                       change: @escaping (Int, Double) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 5) {
        Text(title).font(.system(size: 11)).foregroundStyle(Ink.muted)
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in NumberField(value: value[i], axis: i, labels: labels, fieldLabel: title) { change(i, $0) } }
        }
    }
}

@MainActor func number(_ label: String, _ value: Double, update: @escaping (Double) -> Void) -> some View {
    HStack {
        Text(label).foregroundStyle(Ink.muted)
        Spacer()
        NumberField(value: value, fieldLabel: label, update: update).frame(width: 111)
    }
}

private struct ShapeFields: View {
    let editor: Editor
    let key: String
    let recipe: ShapeRecipe

    var body: some View {
        Text("\(recipe.kind.capitalized) · Edits apply to every instance.").font(.system(size: 10)).foregroundStyle(Ink.muted)
        if recipe.kind == "mesh" { MeshSourceFields(editor: editor, key: key, recipe: recipe) }
        else if let graph = recipe.geometry {
            Button("Edit Geometry Nodes…") { editor.geometryGraphWindow.show(editor: editor, key: key) }
                .disabled(editor.playing)
            Text("\(graph.nodes.count) nodes · \(graph.groups?.count ?? 0) groups · \(graph.output)")
                .font(.caption).foregroundStyle(.secondary)
        }
        else if let sketch = recipe.sketch { SketchFields(editor: editor, key: key, sketch: sketch) }
        else if recipe.isGenerated { GeneratedShapeFields(editor: editor, key: key, recipe: recipe) }
        else if recipe.base == nil { primitiveFields }
        if recipe.kind != "hair" { SmoothingField(editor: editor, key: key, recipe: recipe) }
    }

    @ViewBuilder private var primitiveFields: some View {
        if !["lathe", "extrude", "skin"].contains(recipe.kind) && recipe.radii == nil {
            number(recipe.kind == "hair" ? "Root radius · m" : "Radius · m", Double(recipe.radius)) { v in change { $0.radius = Float(v) } }
        }
        if !["lathe", "torus", "sphere", "sweep", "skin"].contains(recipe.kind) {
            number(recipe.kind == "plane" ? "Depth · m" : "Height · m", Double(recipe.height)) { v in change { $0.height = Float(v) } }
        }
        if ["roundedBox", "torus", "tube", "hair"].contains(recipe.kind) {
            number(recipe.kind == "hair" ? "Lock diameter · m" : "Thickness · m", Double(recipe.thickness)) { v in
                change { $0.thickness = Float(v) }
            }
        }
        if !["box", "extrude", "skin"].contains(recipe.kind) {
            number(recipe.kind == "hair" ? "Locks" : "Segments", Double(recipe.segments)) { v in
                guard let count = Int(exactly: v) else { editor.message = "Segments must be an integer from 3 to 512."; return }
                change { $0.segments = count }
            }
        }
        if recipe.kind == "lathe" || recipe.kind == "extrude" { profile }
        if recipe.kind == "hair" { groom }
        if recipe.kind == "sweep", let path = recipe.spine { sweep(path) }
        if recipe.kind == "skin", let graph = recipe.skin { SkinGraphFields(editor: editor, key: key, graph: graph) }
    }

    private func change(_ action: (inout ShapeRecipe) -> Void) {
        var next = recipe
        action(&next)
        editor.edit { try $0.modelShape(next, as: key) }
    }

    @ViewBuilder private func sweep(_ path: [V3]) -> some View {
        Toggle("Vary radius along path", isOn: Binding(get: { recipe.radii != nil }, set: { enabled in
            change { $0.radii = enabled ? Array(repeating: $0.radius, count: path.count) : nil }
        }))
        ForEach(path.indices, id: \.self) { i in
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { axis in
                    NumberField(value: Double(path[i][axis]), axis: axis, labels: ["X", "Y", "Z"]) { v in
                        change { $0.spine?[i][axis] = Float(v) }
                    }
                }
                GlyphButton("plus", "Insert path point") {
                    let p = i + 1 < path.count ? (path[i] + path[i + 1]) / 2 : 2 * path[i] - path[i - 1]
                    change {
                        $0.spine?.insert(p, at: i + 1)
                        $0.radii?.insert(recipe.radii?[i] ?? recipe.radius, at: i + 1)
                    }
                }.disabled(path.count >= 1024)
                GlyphButton("minus", "Remove path point") {
                    change { $0.spine?.remove(at: i); $0.radii?.remove(at: i) }
                }.disabled(path.count <= 2)
            }
            if let widths = recipe.radii {
                number("Radius \(i + 1) · m", Double(widths[i])) { v in
                    change {
                        $0.radii?[i] = Float(v)
                        if path.first == path.last && (i == 0 || i == path.count - 1) {
                            $0.radii?[path.count - 1 - i] = Float(v)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var groom: some View {
        HStack {
            Text("Bend · XZ offsets in metres").foregroundStyle(Ink.muted)
            Spacer()
            GlyphButton("plus", "Add curve control") {
                change { $0.profile.append($0.profile.last ?? .zero) }
            }.disabled(recipe.profile.count >= 8)
        }
        ForEach(recipe.profile.indices, id: \.self) { i in
            HStack(spacing: 5) {
                Text(i == recipe.profile.count - 1 ? "Tip" : "\(i + 1)")
                    .font(.system(size: 11)).foregroundStyle(Ink.muted).frame(width: 24)
                ForEach(0..<2, id: \.self) { axis in
                    NumberField(value: Double(recipe.profile[i][axis]), axis: axis, labels: ["X", "Z"]) { v in
                        change { $0.profile[i][axis] = Float(v) }
                    }
                }
                GlyphButton("minus", "Remove curve control") { change { $0.profile.remove(at: i) } }
            }
        }
        Text("\(recipe.segments * 7) fibers · Control points run from the root disk to the tip.")
            .font(.system(size: 10)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var profile: some View {
        let lathe = recipe.kind == "lathe"
        let labels = lathe ? ["R", "Y"] : ["X", "Z"]
        Text(lathe ? "Radius / elevation · m" : "Polygon · m").foregroundStyle(Ink.muted)
        Canvas { context, size in
            let points = recipe.profile
            var low = V2(repeating: Float.infinity), high = -low
            for p in points {
                low = V2(min(p.x, low.x), min(p.y, low.y))
                high = V2(max(p.x, high.x), max(p.y, high.y))
            }
            if lathe { low.x = -high.x }
            let scale = min(Float(size.width - 20) / (high.x - low.x), Float(size.height - 20) / (high.y - low.y))
            let center = (low + high) / 2
            let sides: [Float] = lathe ? [1, -1] : [1]
            for sign in sides {
                var path = Path()
                for (i, p) in points.enumerated() {
                    let x = size.width / 2 + CGFloat((p.x * sign - center.x) * scale)
                    let y = size.height / 2 - CGFloat((p.y - center.y) * scale)
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                    context.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)), with: .color(Ink.mint))
                }
                if !lathe { path.closeSubpath() }
                context.stroke(path, with: .color(Ink.mint), lineWidth: 1)
            }
        }.frame(height: 114).well()
        ForEach(recipe.profile.indices, id: \.self) { i in
            HStack(spacing: 4) {
                ForEach(0..<2, id: \.self) { axis in
                    NumberField(value: Double(recipe.profile[i][axis]), axis: axis, labels: labels) { v in
                        change { $0.profile[i][axis] = Float(v) }
                    }
                }
                GlyphButton("plus", "Insert profile point") {
                    change { s in
                        let next = i + 1
                        if lathe && next == s.profile.count { s.profile.append(s.profile[i] + V2(0, 0.1)) }
                        else { s.profile.insert((s.profile[i] + s.profile[next % s.profile.count]) / 2, at: next) }
                    }
                }
                GlyphButton("minus", "Remove profile point") { change { $0.profile.remove(at: i) } }
                    .disabled(recipe.profile.count <= (lathe ? 2 : 3))
            }
        }
    }
}
#endif
