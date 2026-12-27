#if os(macOS)
import AppKit
import CoreGraphics
import Meridian
import SwiftUI
import UniformTypeIdentifiers

/// Which grading stack the Look & Grade panel targets.
enum GradeScope: String, CaseIterable, Identifiable {
    case scene = "Scene"
    case shot = "Shot"
    case clip = "Clip"
    case master = "Master"
    var id: String { rawValue }
}

/// Preview comparison layout inside the Look & Grade panel.
enum GradePreviewMode: String, CaseIterable, Identifiable {
    case split = "Split"
    case sideBySide = "Side by side"
    var id: String { rawValue }
}

/// Pure editing and preview operations behind `CompositorPanel`.
/// Every mutation goes through `Editor.edit` for full undo/redo and calls `CompositeStack` / `Compositor.apply`.
@MainActor enum CompositorOperations {
    static func title(for tag: CompositeLayerKind.Tag) -> String {
        switch tag {
        case .exposure: "Exposure"
        case .cdl: "ASC CDL"
        case .contrast: "Contrast"
        case .hueSaturation: "Hue / Saturation"
        case .curves: "Curves"
        case .lut3d: "3D LUT"
        case .glare: "Glare"
        case .mist: "Mist"
        case .lens: "Lens"
        }
    }

    static func symbol(for tag: CompositeLayerKind.Tag) -> String {
        switch tag {
        case .exposure: "sun.max"
        case .cdl: "circle.lefthalf.filled"
        case .contrast: "dial.medium"
        case .hueSaturation: "paintpalette"
        case .curves: "point.topleft.down.to.point.bottomright.curvepath"
        case .lut3d: "cube.transparent"
        case .glare: "sparkles"
        case .mist: "cloud.fog"
        case .lens: "camera.aperture"
        }
    }

    static func defaultLayer(for tag: CompositeLayerKind.Tag, index: Int) -> CompositeLayer {
        let id = "layer-\(index + 1)"
        let name = title(for: tag)
        switch tag {
        case .exposure: return CompositeLayer(id: id, name: name, kind: .exposure(ExposureGrade()))
        case .cdl: return CompositeLayer(id: id, name: name, kind: .cdl(CDLGrade()))
        case .contrast: return CompositeLayer(id: id, name: name, kind: .contrast(ContrastGrade()))
        case .hueSaturation: return CompositeLayer(id: id, name: name, kind: .hueSaturation(HueSaturationGrade()))
        case .curves: return CompositeLayer(id: id, name: name, kind: .curves(CurvesGrade(master: [[0, 0], [1, 1]])))
        case .lut3d: return CompositeLayer(id: id, name: name, enabled: false, kind: .lut3d(LUT3DGrade(path: "look.cube")))
        case .glare: return CompositeLayer(id: id, name: name, kind: .glare(GlareGrade(mode: .bloom, threshold: 1, softKnee: 0.5, mix: 0.25, radius: 16)))
        case .mist: return CompositeLayer(id: id, name: name, kind: .mist(MistGrade(start: 2, depth: 50, falloff: .quadratic, color: V3(0.75, 0.82, 0.9), intensity: 0.5)))
        case .lens: return CompositeLayer(id: id, name: name, kind: .lens(LensGrade(vignette: 0.25)))
        }
    }

    static func stack(for scope: GradeScope, in editor: Editor) -> CompositeStack? {
        switch scope {
        case .scene: return editor.game.environment.grade
        case .shot: return editor.activeShot?.grade
        case .clip: return editor.selectedGradeClip?.clip.grade
        case .master: return editor.openEdit?.grade
        }
    }

    static func setStack(_ next: CompositeStack?, for scope: GradeScope, in editor: Editor, label: String) {
        if let next {
            do { try next.validate() } catch {
                editor.report(error)
                return
            }
        }
        switch scope {
        case .scene:
            guard editor.game.environment.grade != next else { return }
            editor.edit(label) { game in
                var env = game.environment
                env.grade = next
                guard env.isValid else { throw StudioError.message("Invalid grade settings.") }
                game.environment = env
            }
        case .shot:
            guard let shot = editor.activeShot, shot.grade != next else { return }
            editor.updateShot(shot.name, label: label) { $0.grade = next }
        case .clip:
            guard let target = editor.selectedGradeClip else { return }
            editor.setClipGrade(next, on: target.index, label: label)
        case .master:
            guard editor.openEdit != nil else { return }
            editor.setEditGrade(next, label: label)
        }
    }

    static func mutate(for scope: GradeScope, in editor: Editor, label: String,
                       _ update: (inout CompositeStack) -> Void) {
        var next = stack(for: scope, in: editor) ?? CompositeStack()
        update(&next)
        setStack(next, for: scope, in: editor, label: label)
    }

    @discardableResult
    static func addLayer(_ tag: CompositeLayerKind.Tag, scope: GradeScope, in editor: Editor) -> Int? {
        var current = stack(for: scope, in: editor) ?? CompositeStack()
        guard current.layers.count < CompositeStack.maximumLayers else {
            editor.report(StudioError.message("At most \(CompositeStack.maximumLayers) composite layers are allowed."))
            return nil
        }
        let layer = defaultLayer(for: tag, index: current.layers.count)
        current.layers.append(layer)
        setStack(current, for: scope, in: editor, label: "Add \(title(for: tag)) layer")
        return current.layers.count - 1
    }

    static func removeLayer(at index: Int, scope: GradeScope, in editor: Editor) {
        mutate(for: scope, in: editor, label: "Delete grade layer") { stack in
            guard stack.layers.indices.contains(index) else { return }
            stack.layers.remove(at: index)
        }
    }

    @discardableResult
    static func duplicateLayer(at index: Int, scope: GradeScope, in editor: Editor) -> Int? {
        guard var current = stack(for: scope, in: editor), current.layers.indices.contains(index) else { return nil }
        guard current.layers.count < CompositeStack.maximumLayers else {
            editor.report(StudioError.message("At most \(CompositeStack.maximumLayers) composite layers are allowed."))
            return nil
        }
        var copy = current.layers[index]
        copy.id = "layer-\(current.layers.count + 1)"
        copy.name = (copy.name ?? title(for: copy.kind.tag)) + " Copy"
        current.layers.insert(copy, at: index + 1)
        setStack(current, for: scope, in: editor, label: "Duplicate grade layer")
        return index + 1
    }

    @discardableResult
    static func moveLayer(at index: Int, by offset: Int, scope: GradeScope, in editor: Editor) -> Int? {
        guard var current = stack(for: scope, in: editor), current.layers.indices.contains(index) else { return nil }
        let target = index + offset
        guard current.layers.indices.contains(target) else { return index }
        let layer = current.layers.remove(at: index)
        current.layers.insert(layer, at: target)
        setStack(current, for: scope, in: editor, label: "Reorder grade layer")
        return target
    }

    struct PreviewImages: Sendable {
        let before: CGImage
        let after: CGImage
        let width: Int
        let height: Int

        func composite(mode: GradePreviewMode, split: Double) -> CGImage {
            switch mode {
            case .split:
                let cut = max(0, min(width, Int((Double(width) * split).rounded())))
                return draw(width: width, height: height) { ctx in
                    ctx.draw(after, in: CGRect(x: 0, y: 0, width: width, height: height))
                    ctx.saveGState()
                    ctx.clip(to: CGRect(x: 0, y: 0, width: cut, height: height))
                    ctx.draw(before, in: CGRect(x: 0, y: 0, width: width, height: height))
                    ctx.restoreGState()
                    ctx.setFillColor(CGColor(gray: 1, alpha: 0.75))
                    ctx.fill(CGRect(x: CGFloat(cut) - 0.5, y: 0, width: 1, height: CGFloat(height)))
                }
            case .sideBySide:
                let gap = 2
                let total = width * 2 + gap
                return draw(width: total, height: height) { ctx in
                    ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: total, height: height))
                    ctx.draw(before, in: CGRect(x: 0, y: 0, width: width, height: height))
                    ctx.draw(after, in: CGRect(x: width + gap, y: 0, width: width, height: height))
                }
            }
        }

        private func draw(width: Int, height: Int, _ body: (CGContext) -> Void) -> CGImage {
            let space = CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            body(ctx)
            return ctx.makeImage()!
        }
    }

    /// Render a small before/after preview from the current scene using `Compositor.apply`.
    nonisolated static func renderPreview(scene: RenderScene, names: [String], stack: CompositeStack?,
                                          exposure: Float, assetRoot: URL, shotView: DisplayTransform? = nil,
                                          width: Int = 256, height: Int = 144, frameIndex: Int = 0) throws -> PreviewImages {
        let settings = try RenderSettings(width: width, height: height, exposure: 0)
        let raw = SoftwareRenderer().render(scene, settings: settings).resampled(to: settings)
        let passes: PassFrame?
        if let stack, stack.isEnabled, !stack.requiredPasses.isEmpty {
            passes = PassTracer().render(scene, previous: nil, width: width, height: height,
                                         passes: stack.requiredPasses, names: names,
                                         policy: stack.passPolicy ?? .surface, samples: stack.passSamples)
        } else {
            passes = nil
        }
        let graded: HDRFrame
        if let stack {
            graded = try Compositor.apply(stack, to: raw, passes: passes, frameIndex: frameIndex, assetRoot: assetRoot)
        } else {
            graded = raw
        }
        let display = try RenderSettings(width: width, height: height, exposure: exposure)
        let afterTransform = DisplayTransform.selected(shot: shotView, grade: stack).preview
        let beforeRGB = afterTransform.rgb8(raw, settings: display)
        let afterRGB = afterTransform.rgb8(graded, settings: display)
        return PreviewImages(before: cgImage(rgb: beforeRGB, width: width, height: height),
                             after: cgImage(rgb: afterRGB, width: width, height: height),
                             width: width, height: height)
    }

    nonisolated static func cgImage(rgb: [UInt8], width: Int, height: Int) -> CGImage {
        let count = width * height
        var rgba = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            rgba[i * 4] = rgb[i * 3]
            rgba[i * 4 + 1] = rgb[i * 3 + 1]
            rgba[i * 4 + 2] = rgb[i * 3 + 2]
        }
        let data = Data(rgba) as CFData
        let provider = CGDataProvider(data: data)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    /// Convert a picked file URL into a safe path relative to `root` when it lives inside `root`.
    static func relativeLUTPath(url: URL, root: URL, validate: Bool = true) throws -> String {
        let resolvedFile = url.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        guard resolvedFile.hasPrefix(prefix) else {
            throw StudioError.message("Choose a .cube file inside the workspace folder (\(resolvedRoot)).")
        }
        let relative = String(resolvedFile.dropFirst(prefix.count))
        if validate { _ = try Compositor.loadLUT(relative, root: root) }
        return relative
    }
}

private enum GradeElement {
    case layer(Int), node(String)
}

struct CompositorPanel: View {
    @ObservedObject var editor: Editor
    @State private var selectedIndex: Int?
    @State private var selectedNode: String?
    @State private var previewFrame: Int?
    @State private var previewMode: GradePreviewMode = .split
    @State private var split: Double = 0.5
    @State private var preview: CompositorOperations.PreviewImages?
    @State private var previewError: String?
    @State private var renderingPreview = false
    @State private var previewTask: Task<Void, Never>?

    private var scope: GradeScope { editor.gradeScope }
    private var stack: CompositeStack? { CompositorOperations.stack(for: scope, in: editor) }
    private var layers: [CompositeLayer] { stack?.layers ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("Look & Grade").panelHeading()
                Spacer()
                if stack != nil {
                    GlyphButton("trash", "Clear grade") {
                        CompositorOperations.setStack(nil, for: scope, in: editor, label: "Clear grade")
                        selectedIndex = nil
                    }
                }
                GlyphButton("xmark", "Close") { editor.showingCompositor = false }
            }.padding(.horizontal, 12).frame(height: 42)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    viewportLookSection
                    scopeAndTransformSection
                    if scope.title(in: editor) == nil {
                        Text("Select a \(scope.rawValue.lowercased()) or choose another scope.").padding(12)
                    } else {
                        previewSection
                        graphSection
                        layerListSection
                        if let idx = selectedIndex, layers.indices.contains(idx) {
                            layerInspector(index: .layer(idx), layer: layers[idx])
                        }
                    }
                }.padding(.bottom, 14)
            }
        }
        .onDisappear { previewTask?.cancel() }
        .onChange(of: scope.title(in: editor)) { _, _ in
            selectedIndex = nil
            selectedNode = nil
            previewFrame = nil
            discardPreview()
        }
        .onChange(of: previewFrame) { _, _ in discardPreview() }
        .onChange(of: stack) { _, _ in discardPreview() }
        .onChange(of: editor.shots.editTick) { _, _ in
            if scope == .clip || scope == .master { discardPreview() }
        }
        .onChange(of: layers.count) { _, count in
            if let idx = selectedIndex, idx >= count { selectedIndex = count > 0 ? count - 1 : nil }
        }
    }

    private var viewportLookSection: some View {
        GroupPanel("Viewport", "eye") {
            HStack(spacing: 6) {
                Text("View").foregroundStyle(Ink.muted).frame(width: 68, alignment: .leading)
                Picker("", selection: $editor.viewportRender.viewTransform) {
                    Text("Default").tag(DisplayTransform?.none)
                    ForEach(ViewportRenderSettings.liveTransforms, id: \.self) { t in
                        Text(t.title).tag(DisplayTransform?.some(t))
                    }
                }.labelsHidden().frame(maxWidth: .infinity)
            }
            Toggle("Live grade", isOn: $editor.viewportRender.liveGrade).toggleStyle(.checkbox)
            Text("Session-only viewport preview; never saved to the scene.")
                .font(.system(size: 10)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var scopeAndTransformSection: some View {
        GroupPanel("Output", "camera.filters") {
            Picker("Scope", selection: $editor.gradeScope) {
                ForEach(GradeScope.allCases) { option in
                    Text(option.title(in: editor) ?? option.rawValue).tag(option)
                        .disabled(option.title(in: editor) == nil)
                }
            }
            if scope.title(in: editor) != nil { gradeSettings }
        }
    }

    @ViewBuilder private var gradeSettings: some View {
        let enabled = stack?.isEnabled ?? true
        if stack?.requiredPasses.isEmpty == false {
            Picker("Mask rays", selection: Binding<PassPolicy>(
                get: { stack?.passPolicy ?? .surface },
                set: { policy in
                    CompositorOperations.mutate(for: scope, in: editor, label: "Mask visibility") {
                        $0.passPolicy = policy == .surface ? nil : policy
                    }
                }
            )) {
                Text("First surface").tag(PassPolicy.surface)
                Text("Through glass").tag(PassPolicy.visible)
            }
        }
        Toggle("Enabled", isOn: Binding(get: { enabled }, set: { on in
            CompositorOperations.mutate(for: scope, in: editor, label: on ? "Enable grade" : "Disable grade") {
                $0.enabled = on ? nil : false
            }
        })).toggleStyle(.checkbox)
        if scope == .clip {
            Text("Clips mix in linear light. Set the edit's view on Master.")
                .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        } else {
            viewPicker
        }
        workingSpacePicker
        number(stack?.graph == nil ? "Exposure · EV" : "Stack · EV", Double(stack?.exposure ?? 0)) { v in
            let clamped = Float(min(24, max(-24, v)))
            CompositorOperations.mutate(for: scope, in: editor, label: "Grade exposure") {
                $0.exposure = clamped == 0 ? nil : clamped
            }
        }
    }

    @ViewBuilder private var viewPicker: some View {
        HStack(spacing: 6) {
            Text("Transform").foregroundStyle(Ink.muted).frame(width: 68, alignment: .leading)
            Picker("", selection: Binding<DisplayTransform?>(
                get: { stack?.transform },
                set: { value in
                    CompositorOperations.mutate(for: scope, in: editor, label: "Set view transform") {
                        $0.transform = value
                    }
                }
            )) {
                Text("Default (Filmic)").tag(DisplayTransform?.none)
                Divider()
                ForEach(DisplayTransform.allCases, id: \.self) { t in
                    Text(t.title).tag(DisplayTransform?.some(t))
                }
            }.labelsHidden().frame(maxWidth: .infinity)
        }
        if scope == .shot, let view = editor.activeShot?.transform {
            Text("Shot view \(view.title) overrides this grade's view.")
                .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var workingSpacePicker: some View {
        Picker("Working", selection: Binding<SceneColorSpace>(
            get: { stack?.workingSpace ?? .rec709 },
            set: { space in
                CompositorOperations.mutate(for: scope, in: editor, label: "Change linear working space") {
                    $0.workingSpace = space == .rec709 ? nil : space
                }
            }
        )) {
            ForEach(SceneColorSpace.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Text("Layers and 3D LUTs use this linear space. EXR stays linear Rec.709.")
            .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        if stack?.transform?.isHDR == true {
            Text("PQ and HLG show signal values in the SDR preview. Deliver with a 10-bit HDR codec.")
                .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var previewSection: some View {
        GroupPanel("Preview", "photo.on.rectangle") {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Ink.inset)
                if let preview {
                    let combined = preview.composite(mode: previewMode, split: split)
                    Image(decorative: combined, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Text("Click Refresh Preview to compare").font(.system(size: 10.5)).foregroundStyle(Ink.muted)
                        .padding(12)
                }
                if renderingPreview {
                    ProgressView().controlSize(.small).padding(6).background(Ink.inset.opacity(0.75), in: Circle())
                }
            }.frame(height: 148).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Ink.border))
            if let previewError {
                Label(previewError, systemImage: "exclamationmark.triangle").font(.system(size: 10.5))
                    .foregroundStyle(Ink.gold).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Picker("", selection: $previewMode) {
                    ForEach(GradePreviewMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                }.pickerStyle(.segmented).labelsHidden()
                Button("Refresh Preview", action: refreshPreview).controlSize(.small).disabled(renderingPreview)
            }
            if previewMode == .split {
                HStack(spacing: 6) {
                    Text("Before").font(.system(size: 10)).foregroundStyle(Ink.muted)
                    Slider(value: $split, in: 0...1).controlSize(.mini)
                    Text("After").font(.system(size: 10)).foregroundStyle(Ink.muted)
                }
            }
        }
    }

    @ViewBuilder private var graphSection: some View {
        if let graph = stack?.graph {
            CompositeGraphEditor(editor: editor, graph: graph, selection: $selectedNode, previewFrame: $previewFrame)
            let node = graph.nodes.first { $0.id == selectedNode } ?? graph.nodes.first { $0.id == graph.output }
            if let node, let layer = node.layer {
                layerInspector(index: .node(node.id), layer: layer)
            } else if let node, let mask = node.mask {
                maskSection(index: .node(node.id), mask: mask)
            }
        } else {
            GroupPanel("Nodes", "point.3.connected.trianglepath.dotted") {
                Button("Create graph from stack") {
                    CompositorOperations.setGraph(CompositeGraph(), scope: scope, in: editor, label: "Create composite graph")
                    selectedNode = nil
                }
            }
        }
    }

    private var layerListSection: some View {
        GroupPanel("Layers (\(layers.count))", "square.3.layers.3d") {
            HStack {
                Text(stack?.graph == nil ? "Applied top to bottom" : "Stack node · top to bottom")
                    .font(.system(size: 10.5)).foregroundStyle(Ink.muted)
                Spacer()
                Menu {
                    ForEach(CompositeLayerKind.Tag.allCases, id: \.self) { tag in
                        Button {
                            selectedIndex = CompositorOperations.addLayer(tag, scope: scope, in: editor)
                        } label: {
                            Label(CompositorOperations.title(for: tag), systemImage: CompositorOperations.symbol(for: tag))
                        }
                    }
                } label: {
                    Label("Add", systemImage: "plus").font(.system(size: 11, weight: .medium))
                }.menuStyle(.borderlessButton).fixedSize()
                    .disabled(layers.count >= CompositeStack.maximumLayers)
            }
            if layers.isEmpty {
                Text("No grading layers. Add one above or pick a view transform such as AgX.")
                    .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(layers.enumerated()), id: \.offset) { index, layer in
                        layerRow(index: index, layer: layer)
                    }
                }
            }
        }
    }

    private func layerRow(index: Int, layer: CompositeLayer) -> some View {
        let selected = selectedIndex == index
        return HStack(spacing: 4) {
            Button {
                updateLayer(.layer(index), label: layer.isEnabled ? "Disable layer" : "Enable layer") {
                    $0.enabled = layer.isEnabled ? false : nil
                }
            } label: {
                Image(systemName: layer.isEnabled ? "eye" : "eye.slash").font(.system(size: 10.5))
                    .foregroundStyle(layer.isEnabled ? Ink.text : Ink.muted).frame(width: 18, height: 22)
            }.buttonStyle(.plain)
            Image(systemName: CompositorOperations.symbol(for: layer.kind.tag)).font(.system(size: 11))
                .foregroundStyle(selected ? Ink.mint : Ink.muted).frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(layer.name ?? CompositorOperations.title(for: layer.kind.tag)).font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Text("\(layer.effectiveBlend.rawValue) · \(Int((layer.effectiveOpacity * 100).rounded()))%")
                    .font(.system(size: 9.5)).foregroundStyle(Ink.muted)
            }.frame(maxWidth: .infinity, alignment: .leading)
            GlyphButton("chevron.up", "Move up") {
                selectedIndex = CompositorOperations.moveLayer(at: index, by: -1, scope: scope, in: editor)
            }.disabled(index == 0).scaleEffect(0.8)
            GlyphButton("chevron.down", "Move down") {
                selectedIndex = CompositorOperations.moveLayer(at: index, by: 1, scope: scope, in: editor)
            }.disabled(index + 1 >= layers.count).scaleEffect(0.8)
            GlyphButton("plus.square.on.square", "Duplicate") {
                selectedIndex = CompositorOperations.duplicateLayer(at: index, scope: scope, in: editor)
            }.scaleEffect(0.8)
            GlyphButton("trash", "Delete") {
                CompositorOperations.removeLayer(at: index, scope: scope, in: editor)
            }.scaleEffect(0.8)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(selected ? Ink.mint.opacity(0.16) : Ink.inset, in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? Ink.mint.opacity(0.5) : Ink.border))
        .contentShape(Rectangle())
        .onTapGesture { selectedIndex = index }
    }

    @ViewBuilder
    private func layerInspector(index: GradeElement, layer: CompositeLayer) -> some View {
        GroupPanel(layer.name ?? CompositorOperations.title(for: layer.kind.tag), CompositorOperations.symbol(for: layer.kind.tag)) {
            HStack(spacing: 6) {
                Text("Blend").foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
                Picker("", selection: Binding(
                    get: { layer.effectiveBlend },
                    set: { mode in updateLayer(index, label: "Layer blend") { $0.blend = mode == .normal ? nil : mode } }
                )) {
                    ForEach(CompositeBlend.allCases, id: \.self) { m in Text(m.rawValue.capitalized).tag(m) }
                }.labelsHidden().frame(maxWidth: .infinity)
            }
            sliderRow("Opacity", value: layer.effectiveOpacity, range: 0...1) { v in
                updateLayer(index, label: "Layer opacity") { $0.opacity = v >= 0.9999 ? nil : v }
            }
            Divider()
            layerParameters(index: index, kind: layer.kind)
        }
        maskSection(index: index, mask: layer.mask)
    }

    @ViewBuilder
    private func layerParameters(index: GradeElement, kind: CompositeLayerKind) -> some View {
        switch kind {
        case .exposure(let g):
            number("Stops · EV", Double(g.stops ?? 0)) { v in
                var n = g; n.stops = Float(min(16, max(-16, v))); updateKind(index, .exposure(n), "Exposure stops")
            }
            sliderRow("Temperature", value: g.temperature ?? 0, range: -1...1) { v in
                var n = g; n.temperature = v == 0 ? nil : v; updateKind(index, .exposure(n), "Temperature")
            }
            sliderRow("Tint", value: g.tint ?? 0, range: -1...1) { v in
                var n = g; n.tint = v == 0 ? nil : v; updateKind(index, .exposure(n), "Tint")
            }
        case .cdl(let g):
            rgbRow("Slope", g.slope ?? V3(repeating: 1)) { c in
                var n = g; n.slope = V3(max(0, c.x), max(0, c.y), max(0, c.z)); updateKind(index, .cdl(n), "CDL slope")
            }
            rgbRow("Offset", g.offset ?? .zero) { c in
                var n = g; n.offset = V3(min(4, max(-4, c.x)), min(4, max(-4, c.y)), min(4, max(-4, c.z))); updateKind(index, .cdl(n), "CDL offset")
            }
            rgbRow("Power", g.power ?? V3(repeating: 1)) { c in
                var n = g; n.power = V3(min(8, max(0.01, c.x)), min(8, max(0.01, c.y)), min(8, max(0.01, c.z))); updateKind(index, .cdl(n), "CDL power")
            }
            sliderRow("Saturation", value: g.saturation ?? 1, range: 0...4) { v in
                var n = g; n.saturation = v; updateKind(index, .cdl(n), "CDL saturation")
            }
        case .contrast(let g):
            sliderRow("Contrast", value: g.contrast ?? 1, range: 0...4) { v in
                var n = g; n.contrast = v; updateKind(index, .contrast(n), "Contrast")
            }
            number("Pivot", Double(g.pivot ?? 0.18)) { v in
                var n = g; n.pivot = Float(min(4, max(0.001, v))); updateKind(index, .contrast(n), "Contrast pivot")
            }
            sliderRow("Highlights", value: g.highlights ?? 0, range: -1...1) { v in
                var n = g; n.highlights = v; updateKind(index, .contrast(n), "Highlights")
            }
            sliderRow("Shadows", value: g.shadows ?? 0, range: -1...1) { v in
                var n = g; n.shadows = v; updateKind(index, .contrast(n), "Shadows")
            }
            sliderRow("Whites", value: g.whites ?? 0, range: -1...1) { v in
                var n = g; n.whites = v; updateKind(index, .contrast(n), "Whites")
            }
            sliderRow("Blacks", value: g.blacks ?? 0, range: -1...1) { v in
                var n = g; n.blacks = v; updateKind(index, .contrast(n), "Blacks")
            }
        case .hueSaturation(let g):
            sliderRow("Hue · °", value: g.hue ?? 0, range: -180...180) { v in
                var n = g; n.hue = v; updateKind(index, .hueSaturation(n), "Hue")
            }
            sliderRow("Saturation", value: g.saturation ?? 1, range: 0...4) { v in
                var n = g; n.saturation = v; updateKind(index, .hueSaturation(n), "Saturation")
            }
            sliderRow("Value", value: g.value ?? 1, range: 0...4) { v in
                var n = g; n.value = v; updateKind(index, .hueSaturation(n), "Value")
            }
        case .curves(let g):
            CurvesEditorView(curves: g) { updated in
                updateKind(index, .curves(updated), "Edit curves")
            }
        case .lut3d(let g):
            HStack(spacing: 6) {
                Text(g.path).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).frame(height: 24).well()
                Button("Choose…") { pickLUT(index: index, current: g) }.controlSize(.small)
            }
            sliderRow("Intensity", value: g.intensity ?? 1, range: 0...1) { v in
                var n = g; n.intensity = v; updateKind(index, .lut3d(n), "LUT intensity")
            }
        case .glare(let g):
            choice("Mode", value: (g.mode ?? .bloom).rawValue, options: GlareMode.allCases.map(\.rawValue), optional: false) { raw in
                if let raw, let m = GlareMode(rawValue: raw) { var n = g; n.mode = m; updateKind(index, .glare(n), "Glare mode") }
            }
            number("Threshold", Double(g.threshold ?? 1)) { v in
                var n = g; n.threshold = Float(min(1000, max(0, v))); updateKind(index, .glare(n), "Glare threshold")
            }
            sliderRow("Soft knee", value: g.softKnee ?? 0.5, range: 0...1) { v in
                var n = g; n.softKnee = v; updateKind(index, .glare(n), "Glare knee")
            }
            sliderRow("Mix", value: g.mix ?? 0.25, range: 0...2) { v in
                var n = g; n.mix = v; updateKind(index, .glare(n), "Glare mix")
            }
            number("Radius · px", Double(g.radius ?? 16)) { v in
                var n = g; n.radius = Float(min(128, max(1, v))); updateKind(index, .glare(n), "Glare radius")
            }
            if (g.mode ?? .bloom) == .streaks {
                number("Streaks", Double(g.streaks ?? 4)) { v in
                    var n = g; n.streaks = min(16, max(2, Int(v.rounded()))); updateKind(index, .glare(n), "Glare streaks")
                }
                number("Angle · °", Double(g.angle ?? 0)) { v in
                    var n = g; n.angle = Float(min(360, max(-360, v))); updateKind(index, .glare(n), "Glare angle")
                }
            }
        case .mist(let g):
            number("Start · m", Double(g.start ?? 0)) { v in
                var n = g; n.start = Float(min(1e9, max(0, v))); updateKind(index, .mist(n), "Mist start")
            }
            number("Depth · m", Double(g.depth ?? 100)) { v in
                var n = g; n.depth = Float(min(1e9, max(0.001, v))); updateKind(index, .mist(n), "Mist depth")
            }
            choice("Falloff", value: (g.falloff ?? .quadratic).rawValue, options: MistFalloff.allCases.map(\.rawValue), optional: false) { raw in
                if let raw, let f = MistFalloff(rawValue: raw) { var n = g; n.falloff = f; updateKind(index, .mist(n), "Mist falloff") }
            }
            rgbRow("Color", g.color ?? V3(repeating: 1)) { c in
                var n = g; n.color = V3(min(65504, max(0, c.x)), min(65504, max(0, c.y)), min(65504, max(0, c.z))); updateKind(index, .mist(n), "Mist color")
            }
            sliderRow("Intensity", value: g.intensity ?? 1, range: 0...1) { v in
                var n = g; n.intensity = v; updateKind(index, .mist(n), "Mist intensity")
            }
        case .lens(let g):
            sliderRow("Vignette", value: g.vignette ?? 0, range: 0...1) { v in
                var n = g; n.vignette = v; updateKind(index, .lens(n), "Vignette")
            }
            sliderRow("Roundness", value: g.vignetteRoundness ?? 1, range: 0.2...2) { v in
                var n = g; n.vignetteRoundness = v; updateKind(index, .lens(n), "Vignette roundness")
            }
            sliderRow("Chromatic · px", value: g.chromaticAberration ?? 0, range: 0...16) { v in
                var n = g; n.chromaticAberration = v; updateKind(index, .lens(n), "Chromatic aberration")
            }
            sliderRow("Sharpen", value: g.sharpen ?? 0, range: 0...2) { v in
                var n = g; n.sharpen = v; updateKind(index, .lens(n), "Sharpen")
            }
            sliderRow("Grain", value: g.grain ?? 0, range: 0...1) { v in
                var n = g; n.grain = v; updateKind(index, .lens(n), "Grain")
            }
            sliderRow("Grain size", value: g.grainSize ?? 1, range: 0.5...8) { v in
                var n = g; n.grainSize = v; updateKind(index, .lens(n), "Grain size")
            }
            number("Grain seed", Double(g.grainSeed ?? 0)) { v in
                var n = g; n.grainSeed = UInt32(min(Double(UInt32.max), max(0, v.rounded()))); updateKind(index, .lens(n), "Grain seed")
            }
        }
    }

    private func maskSection(index: GradeElement, mask: CompositeMask?) -> some View {
        let current = mask ?? CompositeMask()
        let entities = editor.game.entities.keys.sorted()
        return GroupPanel("Mask", "theatermask.and.paintbrush", expanded: mask != nil && !current.isEmpty) {
            entityPicker("Objects", ids: current.objects ?? [], options: entities, emptyLabel: "All") { ids in
                var m = current; m.objects = ids.isEmpty ? nil : ids; updateMask(index, m)
            }
            entityPicker("Exclude", ids: current.exclude ?? [], options: entities, emptyLabel: "None") { ids in
                var m = current; m.exclude = ids.isEmpty ? nil : ids; updateMask(index, m)
            }
            Toggle("Depth ramp", isOn: Binding(
                get: { current.depth != nil },
                set: { on in var m = current; m.depth = on ? CompositeDepthMask(near: 1, far: 30) : nil; updateMask(index, m) }
            )).toggleStyle(.checkbox)
            if let depth = current.depth {
                number("Near · m", Double(depth.near)) { v in
                    let near = Float(min(1e9 - 1, max(0, v)))
                    var m = current; m.depth = CompositeDepthMask(near: near, far: max(near + 0.001, depth.far)); updateMask(index, m)
                }
                number("Far · m", Double(depth.far)) { v in
                    let far = Float(min(1e9, max(Double(depth.near) + 0.001, v)))
                    var m = current; m.depth = CompositeDepthMask(near: depth.near, far: far); updateMask(index, m)
                }
            }
            Toggle("Invert mask", isOn: Binding(
                get: { current.invert == true },
                set: { on in var m = current; m.invert = on ? true : nil; updateMask(index, m) }
            )).toggleStyle(.checkbox)
            number("Feather · px", Double(current.feather ?? 0)) { v in
                let f = Float(min(64, max(0, v)))
                var m = current; m.feather = f == 0 ? nil : f; updateMask(index, m)
            }
        }
    }

    private func entityPicker(_ title: String, ids: [String], options: [String], emptyLabel: String, update: @escaping ([String]) -> Void) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(title).foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
            Menu {
                if options.isEmpty { Text("No entities in scene") }
                ForEach(options, id: \.self) { id in
                    Button { update(ids.contains(id) ? ids.filter { $0 != id } : (ids + [id]).sorted()) } label: {
                        if ids.contains(id) { Label(id, systemImage: "checkmark") } else { Text(id) }
                    }
                }
            } label: {
                Text(ids.isEmpty ? emptyLabel : ids.joined(separator: ", ")).lineLimit(2).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.menuStyle(.borderlessButton).padding(.horizontal, 8).frame(minHeight: 24).well()
        }
    }

    private func sliderRow(_ label: String, value: Float, range: ClosedRange<Float>, update: @escaping (Float) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(Ink.muted).frame(width: 82, alignment: .leading).lineLimit(1)
            Slider(value: Binding(get: { Double(value) }, set: { update(Float($0)) }),
                   in: Double(range.lowerBound)...Double(range.upperBound)).controlSize(.mini)
            Text(String(format: "%.2f", value)).font(.system(size: 10.5).monospacedDigit()).frame(width: 40, alignment: .trailing)
        }
    }

    private func rgbRow(_ title: String, _ value: V3, update: @escaping (V3) -> Void) -> some View {
        vector(title, D3(Double(value.x), Double(value.y), Double(value.z)), ["R", "G", "B"]) { axis, v in
            var next = value
            next[axis] = Float(v)
            update(next)
        }
    }

    private func updateLayer(_ index: GradeElement, label: String, _ change: (inout CompositeLayer) -> Void) {
        CompositorOperations.mutate(for: scope, in: editor, label: label) { stack in
            switch index {
            case .layer(let slot):
                guard stack.layers.indices.contains(slot) else { return }
                change(&stack.layers[slot])
            case .node(let id):
                guard let slot = stack.graph?.nodes.firstIndex(where: { $0.id == id }),
                      var value = stack.graph?.nodes[slot].layer else { return }
                change(&value)
                stack.graph?.nodes[slot].layer = value
            }
        }
    }

    private func updateKind(_ index: GradeElement, _ kind: CompositeLayerKind, _ label: String) {
        updateLayer(index, label: label) { $0.kind = kind }
    }

    private func updateMask(_ index: GradeElement, _ mask: CompositeMask) {
        if case .node(let id) = index, stack?.graph?.nodes.first(where: { $0.id == id })?.kind == .mask {
            CompositorOperations.mutate(for: scope, in: editor, label: "Node mask") { stack in
                guard let slot = stack.graph?.nodes.firstIndex(where: { $0.id == id }) else { return }
                stack.graph?.nodes[slot].mask = mask
            }
            return
        }
        updateLayer(index, label: "Layer mask") { $0.mask = mask.isEmpty ? nil : mask }
    }

    private func pickLUT(index: GradeElement, current: LUT3DGrade) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.directoryURL = editor.root
        if let cube = UTType(filenameExtension: "cube") { panel.allowedContentTypes = [cube] }
        panel.prompt = "Select LUT"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let relative = try CompositorOperations.relativeLUTPath(url: url, root: editor.root)
            updateLayer(index, label: "Select 3D LUT") { layer in
                var next = current
                next.path = relative
                layer.kind = .lut3d(next)
                layer.enabled = nil
            }
        } catch {
            editor.report(error)
        }
    }

    private func discardPreview() {
        previewTask?.cancel()
        renderingPreview = false
        preview = nil
        previewError = nil
    }

    private func refreshPreview() {
        previewTask?.cancel()
        renderingPreview = true
        previewError = nil
        let target = scope.editPreview(in: editor)
        let scene = target == nil ? editor.game.scene(indirect: true, aspect: 16.0 / 9.0, forRender: true) : nil
        let names = target == nil ? editor.game.entities.keys.sorted() : []
        let activeStack = scope == .shot && stack == nil ? editor.game.environment.grade : stack
        let shotView = scope == .shot ? editor.activeShot?.transform : nil
        let exposure = editor.exposure
        let assetRoot = editor.root
        if (scope == .clip || scope == .master) && target == nil {
            renderingPreview = false
            previewError = "Select an available timeline target to preview."
            return
        }
        let base: Game?
        do { base = target == nil ? nil : try editor.game.fork() }
        catch { renderingPreview = false; previewError = error.localizedDescription; return }
        let frameOverride = activeStack?.graph == nil ? nil : previewFrame
        let frameIndex = frameOverride ?? editor.game.tick
        previewTask = Task.detached(priority: .userInitiated) {
            let result: Result<CompositorOperations.PreviewImages, Error>
            do {
                if let target, let base {
                    result = .success(try CompositorOperations.renderEditPreview(
                        base, edit: target.edit, tick: target.tick, clip: target.clip, exposure: exposure, assetRoot: assetRoot,
                        frameIndex: frameOverride
                    ))
                } else if let scene {
                    result = .success(try CompositorOperations.renderPreview(
                        scene: scene, names: names, stack: activeStack, exposure: exposure, assetRoot: assetRoot, shotView: shotView,
                        frameIndex: frameIndex
                    ))
                } else {
                    throw StudioError.message("Preview source is unavailable.")
                }
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                renderingPreview = false
                switch result {
                case .success(let images): preview = images
                case .failure(let error): previewError = error.localizedDescription
                }
            }
        }
    }
}

private struct CurvesEditorView: View {
    enum Channel: String, CaseIterable, Identifiable {
        case master = "Master", red = "R", green = "G", blue = "B"
        var id: String { rawValue }
    }

    let curves: CurvesGrade
    let update: (CurvesGrade) -> Void
    @State private var channel: Channel = .master

    private var points: [[Float]] {
        let raw: [[Float]]?
        switch channel {
        case .master: raw = curves.master
        case .red: raw = curves.red
        case .green: raw = curves.green
        case .blue: raw = curves.blue
        }
        return raw ?? [[0, 0], [1, 1]]
    }

    private var strokeColor: Color {
        switch channel {
        case .master: Ink.text
        case .red: Ink.axes[0]
        case .green: Ink.mint
        case .blue: Ink.axes[2]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("", selection: $channel) {
                ForEach(Channel.allCases) { c in Text(c.rawValue).tag(c) }
            }.pickerStyle(.segmented).labelsHidden()
            Canvas { ctx, size in
                let w = size.width, h = size.height
                var diag = Path()
                diag.move(to: CGPoint(x: 0, y: h))
                diag.addLine(to: CGPoint(x: w, y: 0))
                ctx.stroke(diag, with: .color(Ink.border), lineWidth: 1)
                if let spline = try? MonotoneCurve(points: points) {
                    var path = Path()
                    for i in 0...64 {
                        let x = Float(i) / 64
                        let y = spline.evaluate(x)
                        let p = CGPoint(x: CGFloat(x) * w, y: CGFloat(1 - y) * h)
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    ctx.stroke(path, with: .color(strokeColor), lineWidth: 1.5)
                }
                for pt in points {
                    let p = CGPoint(x: CGFloat(pt[0]) * w, y: CGFloat(1 - pt[1]) * h)
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(strokeColor))
                }
            }.frame(height: 92).well()
            ForEach(Array(points.enumerated()), id: \.offset) { idx, pt in
                HStack(spacing: 4) {
                    Text("#\(idx + 1)").font(.system(size: 10)).foregroundStyle(Ink.muted).frame(width: 22, alignment: .leading)
                    NumberField(value: Double(pt[0]), fieldLabel: "X") { v in setPoint(idx, x: Float(v), y: pt[1]) }
                    NumberField(value: Double(pt[1]), fieldLabel: "Y") { v in setPoint(idx, x: pt[0], y: Float(v)) }
                    GlyphButton("minus.circle", "Remove point") { removePoint(idx) }.disabled(points.count <= 2).scaleEffect(0.8)
                }
            }
            HStack {
                Button("Add midpoint") { addMidpoint() }.controlSize(.small).disabled(points.count >= 32)
                Spacer()
                Button("Reset") { setPoints(nil) }.controlSize(.small)
            }
        }
    }

    private func setPoints(_ next: [[Float]]?) {
        var copy = curves
        switch channel {
        case .master: copy.master = next
        case .red: copy.red = next
        case .green: copy.green = next
        case .blue: copy.blue = next
        }
        update(copy)
    }

    private func setPoint(_ idx: Int, x: Float, y: Float) {
        var pts = points
        let lo: Float = idx == 0 ? 0 : pts[idx - 1][0] + 0.001
        let hi: Float = idx + 1 == pts.count ? 1 : pts[idx + 1][0] - 0.001
        guard lo < hi else { return }
        pts[idx] = [min(hi, max(lo, x)), min(1, max(0, y))]
        setPoints(pts)
    }

    private func removePoint(_ idx: Int) {
        var pts = points
        guard pts.count > 2, pts.indices.contains(idx) else { return }
        pts.remove(at: idx)
        setPoints(pts)
    }

    private func addMidpoint() {
        var pts = points
        guard pts.count < 32 else { return }
        var best = 0
        var widest: Float = 0
        for i in 0..<(pts.count - 1) {
            let span = pts[i + 1][0] - pts[i][0]
            if span > widest { widest = span; best = i }
        }
        guard widest > 0.002 else { return }
        let mx = (pts[best][0] + pts[best + 1][0]) * 0.5
        let my = (pts[best][1] + pts[best + 1][1]) * 0.5
        pts.insert([mx, my], at: best + 1)
        setPoints(pts)
    }
}
#endif
