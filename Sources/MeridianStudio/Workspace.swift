#if os(macOS)
import SwiftUI
import Meridian

enum Ink {
    static let surface = Color(red: 0.115, green: 0.126, blue: 0.15)
    static let raised = Color(red: 0.146, green: 0.161, blue: 0.184)
    static let inset = Color(red: 0.081, green: 0.09, blue: 0.11)
    static let border = Color.white.opacity(0.09)
    static let muted = Color(red: 0.62, green: 0.66, blue: 0.72)
    static let text = Color(red: 0.91, green: 0.93, blue: 0.95)
    static let mint = Color(red: 0.35, green: 0.91, blue: 0.78)
    static let gold = Color(red: 1, green: 0.74, blue: 0.36)
    static let axes = [Color(red: 1, green: 0.48, blue: 0.48), mint, Color(red: 0.44, green: 0.7, blue: 1)]
}

extension View {
    func panelHeading() -> some View {
        self.font(.system(size: 10, weight: .bold)).tracking(1.25).foregroundStyle(Ink.muted).textCase(.uppercase)
    }
    func well() -> some View {
        self.background(Ink.inset, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.border))
    }
}

struct GlyphButton: View {
    let symbol: String
    let hint: String
    var active: Bool = false
    let action: () -> Void
    @State private var hover = false

    init(_ symbol: String, _ hint: String, active: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol; self.hint = hint; self.active = active; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Ink.mint : hover ? Ink.text : Ink.muted)
                .frame(width: 28, height: 26)
                .background(active ? Ink.mint.opacity(0.16) : Color.white.opacity(hover ? 0.09 : 0),
                            in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(hint).accessibilityLabel(hint).onHover { hover = $0 }
    }
}

private struct Mark: View {
    var body: some View {
        Canvas { context, _ in
            var silhouette = Path()
            silhouette.move(to: CGPoint(x: 0, y: 22))
            for (x, y) in [(10, 3), (15, 13), (20, 4), (29, 22), (23, 22), (20, 15), (15, 24), (10, 14), (6, 22)] {
                silhouette.addLine(to: CGPoint(x: x, y: y))
            }
            silhouette.closeSubpath()
            context.fill(silhouette, with: .linearGradient(Gradient(colors: [Ink.mint, Color.cyan]),
                                                           startPoint: .zero, endPoint: CGPoint(x: 28, y: 24)))
        }.frame(width: 29, height: 26)
    }
}

private struct TextureUsageLabel: View {
    let usage: TextureResidency

    private func mib(_ bytes: Int) -> String { String(format: "%.1f", Double(bytes) / 1_048_576) }

    var body: some View {
        let cap = usage.budgetBytes.map { " / \($0 / 1_048_576)" } ?? ""
        let overBudget = usage.budgetBytes.map { usage.residentBytes > $0 } ?? false
        Text("Textures · \(mib(usage.residentBytes))\(cap) MiB")
            .font(.caption.monospacedDigit()).foregroundStyle(overBudget ? Ink.gold : Ink.muted)
            .help("""
                \(usage.reducedEntries) of \(usage.entries) sampled maps at reduced detail
                \(mib(usage.requestedBytes)) MiB full detail · \(mib(usage.allocatedBytes)) MiB Metal allocation
                \(mib(usage.pinnedBytes)) MiB pinned · \(mib(usage.uploadBytes)) MiB uploaded this frame
                """)
    }
}

struct Workspace: View {
    @ObservedObject var editor: Editor
    let renderer: AppleRenderer

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                if editor.showingOutliner {
                    Group {
                        if editor.posed != nil || editor.boneEditing != nil { BoneOutliner(editor: editor) } else { Outliner(editor: editor) }
                    }.frame(width: 235).disabled(editor.playing)
                    Divider()
                }
                VStack(spacing: 0) {
                    stageBar
                    Divider()
                    HStack(spacing: 0) {
                        Viewport(editor: editor, renderer: renderer).frame(maxWidth: .infinity, maxHeight: .infinity)
                        UVEditorPanel(editor: editor)
                    }.background(Ink.inset)
                    if editor.showingTimeline {
                        TimelinePanel(editor: editor)
                    }
                    if editor.showingAssetBrowser && !editor.playing {
                        AssetBrowserPanel(editor: editor)
                    }
                    if editor.shots.showingEdit && !editor.playing { EditPanel(editor: editor) }
                    shortcuts
                }
                if editor.showingInspector {
                    Divider()
                    Group {
                        if editor.testingPhysics {
                            PhysicsPreviewPanel(editor: editor)
                        } else if editor.showingDirector {
                            DirectorPanel(editor: editor, renderer: renderer)
                        } else if editor.showingDrivers {
                            DriverPanel(editor: editor)
                        } else if editor.shots.showingShots && !editor.playing {
                            ShotPanel(editor: editor)
                        } else if editor.showingCompositor && !editor.playing {
                            CompositorPanel(editor: editor)
                        } else if editor.playing, let mission = editor.game.mission {
                            MissionRun(editor: editor, mission: mission)
                        } else if editor.posed != nil {
                            PoseInspector(editor: editor)
                        } else if editor.boneEditing != nil {
                            BoneEditPanel(editor: editor)
                        } else if editor.sculptMode != nil {
                            SculptModePanel(editor: editor)
                        } else if editor.meshShown != nil {
                            MeshEditPanel(editor: editor)
                        } else if editor.painting != nil {
                            PaintModePanel(editor: editor)
                        } else if editor.grooming != nil {
                            GroomModePanel(editor: editor)
                        } else if editor.weightPainting != nil {
                            WeightPaintPanel(editor: editor)
                        } else if editor.curveEditing != nil {
                            CurveEditPanel(editor: editor)
                        } else if let session = editor.detailBake {
                            DetailBakePanel(editor: editor, session: session)
                        } else { Inspector(editor: editor).disabled(editor.playing) }
                    }.safeAreaInset(edge: .bottom, spacing: 0) {
                        if editor.playing && !editor.testingPhysics && !editor.game.logic.isEmpty {
                            LogicPlayTrace(editor: editor)
                        }
                    }.frame(width: 295)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 9) {
                Circle().fill(Ink.mint).frame(width: 6, height: 6)
                Text(renderer.name).foregroundStyle(Ink.text)
                Text(renderer.device.name)
                Divider().frame(height: 13)
                Button(action: editor.toggleAssetBrowser) {
                    Label("Assets", systemImage: "square.grid.2x2")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(editor.showingAssetBrowser ? Ink.mint : Ink.muted)
                        .padding(.horizontal, 6).frame(height: 19)
                        .background(editor.showingAssetBrowser ? Ink.mint.opacity(0.15) : Color.white.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 4))
                }.buttonStyle(.plain).fixedSize().disabled(editor.playing)
                    .help("Toggle Asset Browser  ⌥⌘B")
                WorkspacePresetMenu(editor: editor)
                Spacer()
                if let name = editor.loadingScene {
                    ProgressView().controlSize(.small)
                    Text("Opening \(name)").lineLimit(1).truncationMode(.middle)
                    Button("Cancel", action: editor.cancelSceneLoad).controlSize(.mini)
                    Divider().frame(height: 13)
                }
                InterchangeStatus(studio: editor.materialStudio)
                if let progress = editor.exportProgress {
                    ProgressView(value: progress).frame(width: 110)
                    Text("Exporting \(progress, format: .percent.precision(.fractionLength(0)))")
                    Button("Cancel") { editor.exportTask?.cancel() }.controlSize(.mini)
                    Divider().frame(height: 13)
                }
                if let notice = editor.statusNotice {
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle").foregroundStyle(Ink.mint)
                        Text(notice).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.tail)
                        Button { editor.statusNotice = nil } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.muted)
                        }.buttonStyle(.plain).help("Dismiss notice")
                    }
                    Divider().frame(height: 13)
                }
                if let notice = editor.historyNotice {
                    HStack(spacing: 4) {
                        Image(systemName: "clock.badge.exclamationmark").foregroundStyle(Ink.gold)
                        Text(notice).foregroundStyle(Ink.gold).lineLimit(1).truncationMode(.tail)
                        Button { editor.historyNotice = nil } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.muted)
                        }.buttonStyle(.plain).help("Dismiss notice")
                    }
                    Divider().frame(height: 13)
                }
                if let usage = editor.textureUsage, usage.entries > 0 {
                    TextureUsageLabel(usage: usage)
                }
                Text(editor.stats).monospacedDigit()
            }.font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.muted)
                .padding(.horizontal, 15).frame(height: 28).background(Ink.inset)
        }.background(Ink.surface).foregroundStyle(Ink.text).tint(Ink.mint)
            .font(.system(size: 12)).preferredColorScheme(.dark)
            .alert("Meridian Studio", isPresented: Binding(get: { editor.message != nil }, set: { if !$0 { editor.message = nil } })) {
                Button("OK") { editor.message = nil }
            } message: { Text(editor.message ?? "") }
            .sheet(isPresented: $editor.showingMoveToCollection) {
                MoveToCollectionSheet(editor: editor)
            }
            .overlay {
                if editor.showingCommandPalette {
                    CommandPaletteOverlay(editor: editor)
                }
            }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Mark()
            Text("Meridian").font(.system(size: 17, weight: .semibold, design: .rounded)).fixedSize()
            Text("/").foregroundStyle(Ink.muted).padding(.horizontal, 1).fixedSize()
            Text(editor.sceneName).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
            if editor.dirty { Circle().fill(Ink.gold).frame(width: 6, height: 6).help("Unsaved changes") }
            Spacer(minLength: 8)
            ViewportRenderBar(editor: editor).fixedSize()
            HStack(spacing: 3) {
                GlyphButton("folder", "Open scene  ⌘O", action: editor.openPanel)
                GlyphButton("square.and.arrow.down", "Save scene  ⌘S") { editor.save() }
                Divider().frame(height: 16).padding(.horizontal, 5)
                GlyphButton("arrow.uturn.backward", "Undo  ⌘Z", action: editor.undo).disabled(!editor.canUndo)
                GlyphButton("arrow.uturn.forward", "Redo  ⇧⌘Z", action: editor.redo).disabled(!editor.canRedo)
                GlyphButton("clock.arrow.circlepath", "Undo history  ⌥⌘Z", active: editor.showingHistory) { editor.showingHistory.toggle() }
                    .disabled(editor.history.isEmpty)
                    .popover(isPresented: $editor.showingHistory, arrowEdge: .bottom) { HistoryList(editor: editor) }
                Divider().frame(height: 16).padding(.horizontal, 5)
                GlyphButton("film.stack", "Sequences  ⇧⌘K", active: editor.showingDirector, action: editor.toggleDirector)
                GlyphButton("timeline.selection", "Timeline  ⇧⌘T", active: editor.showingTimeline, action: editor.toggleTimeline)
                GlyphButton("point.3.connected.trianglepath.dotted", "Texture Graph Editor  ⌥⌘G") { editor.openTextureGraph() }
                GlyphButton("function", "Drivers", active: editor.showingDrivers, action: editor.toggleDrivers)
                ShotButtons(editor: editor)
                GlyphButton("camera.filters", "Look & Grade", active: editor.showingCompositor) {
                    editor.showingCompositor.toggle()
                    if editor.showingCompositor {
                        editor.showingDirector = false
                        editor.showingDrivers = false
                        editor.shots.showingShots = false
                    }
                }
            }.disabled(editor.playing)
            RenderButton(editor: editor, renderer: renderer)
            Divider().frame(height: 22).padding(.horizontal, 7)
            HStack(spacing: 2) {
                modeButton(.fly, "paperplane", "Fly")
                modeButton(.firstPerson, "eye", "First")
                modeButton(.thirdPerson, "figure.walk", "Third")
            }.padding(3).well().fixedSize().disabled(editor.playing && editor.game.playback != nil)
            Button(action: editor.togglePlay) {
                Label(editor.playing ? "Stop" : "Play", systemImage: editor.playing ? "stop.fill" : "play.fill")
                    .font(.system(size: 12, weight: .semibold)).frame(width: 80, height: 31)
                    .foregroundStyle(Ink.inset).background(editor.playing ? Ink.gold : Ink.mint, in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain)
                .help(editor.testingPhysics ? "Stop and discard the preview  ⌘↩" : "Start or stop simulation  ⌘↩")
                .disabled(editor.loadingScene != nil)
        }.padding(.horizontal, 17).frame(height: 55).background(Ink.raised)
    }

    private func modeButton(_ mode: ViewMode, _ icon: String, _ text: String) -> some View {
        Button { editor.mode = mode } label: {
            Label(text, systemImage: icon).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
                .foregroundStyle(editor.mode == mode ? Ink.text : Ink.muted).padding(.horizontal, 9).frame(height: 25)
                .background(editor.mode == mode ? Color.white.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 4))
        }.buttonStyle(.plain).help("\(text) camera in Play mode")
    }

    private var stageBar: some View {
        HStack(spacing: 1) {
            if editor.playing {
                Label("Simulation", systemImage: "waveform.path.ecg").foregroundStyle(Ink.gold).fontWeight(.semibold)
            } else if editor.posed != nil {
                PoseBar(editor: editor)
            } else {
                ForEach(Tool.allCases, id: \.self) { tool in
                    GlyphButton(tool.icon, tool == .sculpt ? "Sculpt terrain  5" : tool.rawValue, active: tool == editor.tool) {
                        editor.activate(tool)
                    }.disabled((editor.selectedIDs.isEmpty && editor.light != nil && (tool == .scale || tool == .rotate)) ||
                               (tool == .sculpt && !editor.game.terrainEnabled) ||
                               (tool == .scale && editor.entity?.isFluid == true))
                }
                Divider().frame(height: 16).padding(.horizontal, 3)
                TransformBar(editor: editor)
                Divider().frame(height: 16).padding(.horizontal, 3)
                MeshEditBar(editor: editor)
                SculptModeButton(editor: editor)
                ModelingViewBar(editor: editor)
                GlyphButton("scope", "Frame selection  F", action: editor.focus).disabled(editor.selection == .world)
                GlyphButton("rectangle.split.3x3", "Create a breakable wall", action: editor.addWall)
                GlyphButton("figure.stand", "Pose the selected rig  P", action: editor.enterPoseMode).disabled(!editor.canPose)
                GlyphButton("point.3.connected.trianglepath.dotted", "Edit the selected skeleton", active: editor.boneEditing != nil,
                            action: editor.toggleBoneEdit).disabled(editor.boneEditing == nil && !editor.canEditBones)
                GlyphButton("paintbrush", "Paint the selected object's surface  B", active: editor.painting != nil,
                            action: editor.togglePaintMode).disabled(editor.painting == nil && !editor.canPaint)
                GlyphButton("wind", "Groom the selected hair or character  ⇧G", active: editor.grooming != nil,
                            action: editor.toggleGroomMode).disabled(editor.grooming == nil && !editor.canGroom)
                CameraBar(editor: editor)
            }
            Spacer(minLength: 2)
            Menu {
                let scales: [Float] = renderer.metalFX ? [0.5, 0.67, 0.75, 0.9] : [0.5, 0.75, 1, 1.5, 2]
                ForEach(scales, id: \.self) { scale in
                    Button("\(Int(scale * 100))%") { editor.renderScale = scale }
                }
            } label: { Text("\(Int(editor.renderScale * 100))%") }
                .menuStyle(.borderlessButton).fixedSize().help("Metal render resolution")
            Divider().frame(height: 16).padding(.horizontal, 3)
            Image(systemName: "plusminus.circle").foregroundStyle(Ink.muted)
            Slider(value: $editor.exposure, in: -3...3, step: 0.1).frame(width: 56).controlSize(.mini).help("Exposure")
            Button { editor.exposure = 0 } label: {
                Text(String(format: "%.1f EV", editor.exposure)).monospacedDigit().frame(width: 46)
            }.buttonStyle(.plain).help("Reset exposure")
        }.font(.system(size: 11, weight: .medium)).padding(.horizontal, 10).frame(height: 42)
    }

    private var shortcuts: some View {
        HStack(spacing: 10) {
            if editor.testingPhysics && editor.entity?.basin != nil {
                hint("Click", "Probe basin"); hint("WASD", "Move"); hint("Drag", "Look"); hint("Esc", "Discard")
            } else if editor.playing && editor.game.playback != nil {
                if editor.canProbeSequence { hint("Click", "Probe water") }
                if editor.caches.presenting { hint("Cached", "From the simulation cache") }
                if editor.game.activeCutscene?.skippable != false && editor.resumeAfterSeek == nil { hint("F", "Skip") }
                hint("Esc", "Stop")
            } else if editor.boneEditing?.session != nil {
                hint("X Y Z", "Axis"); hint("0–9", "Value"); hint("↩", "Confirm"); hint("Esc", "Cancel")
            } else if editor.boneEditing != nil {
                hint("G", "Move"); hint("E", "Extrude"); hint("⌃R", "Roll"); hint("P / ⌥P", "Parent")
                hint("X", "Delete"); hint("F", "Frame"); hint("Esc", "Done")
            } else if editor.posed?.session != nil {
                hint("X Y Z", "Axis"); hint("0–9", "Value"); hint("↩", "Confirm"); hint("Esc", "Cancel")
            } else if editor.posed != nil {
                hint("G R S", "Pose"); hint("I", "Key"); hint("⌥ G R S", "Clear"); hint("[ ]", "Parent/child"); hint("M", "Mirror")
                hint("⌘C ⌘V ⇧⌘V", "Copy/paste"); hint("F", "Frame"); hint("P", "Leave")
            } else if editor.sculptMode != nil {
                SculptModeHints()
            } else if let session = editor.meshShown {
                MeshEditHints(session: session)
            } else if editor.showingTimeline && editor.timelineDocument != nil {
                hint("I", "Key"); hint("K", "Key curves"); hint("M", "Marker"); hint("⌥ Drag", "Pan"); hint("⌘ Scroll", "Zoom")
                if editor.timeline.autoKey { hint("Auto-key", "On") }
            } else if editor.playing {
                hint("WASD", "Move"); hint("Drag", "Look"); hint("Space", "Jump")
                hint("G", "Impact")
                if let mission = editor.game.mission {
                    if mission.finished { hint("↩", "Restart") } else { hint("F", "Interact") }
                    hint("⌫", "Respawn")
                } else { hint("1–3", "Camera") }
                hint("Esc", "Stop")
            } else if editor.tool == .sculpt {
                hint("Drag", "Sculpt"); hint("[ ]", "Radius"); hint("RMB", "Look"); hint("Esc", "Cancel")
            } else {
                if editor.transform != nil {
                    hint("X Y Z", "Axis"); hint("⇧ X Y Z", "Plane"); hint("0–9", "Value"); hint("↩", "Confirm"); hint("Esc", "Cancel")
                } else if editor.picked.isEmpty {
                    hint("WASD", "Fly"); hint("RMB", "Look"); hint("⌥ drag", "Orbit"); hint("Drag", "Box select"); hint("F", "Frame"); hint("G", "Impact")
                } else {
                    hint("G R S", "Transform"); hint("⇧ click", "Extend"); hint("⌘A", "All"); hint("H", "Hide")
                    hint("RMB", "Look"); hint("⌥ drag", "Orbit"); hint("F", "Frame"); hint("⇧G", "Impact")
                }
            }
        }.lineLimit(1).minimumScaleFactor(0.85).padding(.horizontal, 8).frame(maxWidth: .infinity)
            .frame(height: 33).background(Ink.inset)
    }

    private func hint(_ key: String, _ task: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 10, weight: .semibold)).padding(.horizontal, 4).frame(height: 16)
                .background(Ink.raised, in: RoundedRectangle(cornerRadius: 3))
            Text(task).foregroundStyle(Ink.muted).font(.system(size: 10))
        }
    }
}

private struct Outliner: View {
    @ObservedObject var editor: Editor
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Hierarchy").panelHeading()
                Text("\(editor.game.entities.count)").font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.muted)
                Spacer()
                Menu {
                    ForEach(ShapeRecipe.kinds, id: \.self) { kind in
                        Button(kind == "roundedBox" ? "Rounded Box" : kind.capitalized) { editor.create(kind) }
                    }
                    EditableMeshMenu(editor: editor)
                    Menu("Geometry Nodes") {
                        Button("Raised Block") { editor.createGeometry(.raisedBlock, name: "Raised Block") }
                        Button("Scattered Grove") { editor.createGeometry(.orchard, name: "Grove") }
                        Button("Instanced Forest") { editor.createGeometry(.evergreenField, name: "Forest") }
                    }
                    Divider()
                    Button("Hanging Cloth") { editor.create("cloth") }
                    Button("Rope", action: editor.addRope)
                    Button("Liquid Tank", action: editor.addLiquid)
                    Button("Shallow Basin", action: editor.addBasin)
                    Button("Breakable Wall", action: editor.addWall)
                    Button("Force Field") { editor.addForceField() }
                    Button("Smoke Domain") { editor.addSmokeDomain() }
                    Button("Smoke Emitter") { editor.addSmokeEmitter() }
                    Button("Particle System") { editor.addParticleSystem() }
                    Button("Area Light") { editor.addAreaLight() }
                    Button("Point Light", action: editor.addLight)
                    Button("Camera", action: editor.addCamera)
                    Divider()
                    Button("Collection") { editor.createCollection(entities: editor.selectedIDs) }
                    Button("Import OBJ / glTF…") { editor.importPanel() }
                } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(Ink.mint)
                }.menuStyle(.borderlessButton).fixedSize().help("Create an object")
            }.padding(.horizontal, 15).frame(height: 42)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.muted)
                TextField("Filter objects", text: $query).textFieldStyle(.plain)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain) }
            }.padding(.horizontal, 9).frame(height: 28).well().padding(.horizontal, 11).padding(.bottom, 9)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        if !editor.sortedCollections.isEmpty {
                            CollectionOutliner(editor: editor, query: query)
                            Divider().padding(.vertical, 5).padding(.horizontal, 4)
                        }
                        row("Environment", symbol: "sun.max", target: .world, color: Ink.gold)
                        let order = rows.map { Selection.entity($0.id) } + editor.game.environment.lights.indices.map(Selection.light)
                        ForEach(rows) { node in
                            let wall = editor.game.entities[node.id]?.fracture != nil
                            let isField = editor.game.entities[node.id]?.forceField != nil
                            let isSmoke = editor.game.entities[node.id]?.smokeVolume != nil
                            let isEmitter = editor.game.entities[node.id]?.smokeEmitter != nil
                            let isAreaLight = editor.game.entities[node.id]?.areaLight != nil
                            let isParticles = editor.game.entities[node.id]?.particles != nil
                            let symbol = wall ? "rectangle.split.3x3" : isAreaLight ? "light.panel" : isField ? "hurricane" : isSmoke ? "cloud.fill" : isEmitter ? "flame.fill" : isParticles ? "sparkles" : node.branch ? "square.stack.3d.up" : "cube"
                            row(node.id, symbol: symbol, target: .entity(node.id),
                                color: (wall || isAreaLight) ? Ink.gold : node.branch ? Ink.text : Ink.muted, node: node, order: order).id(node.id)
                        }
                        ForEach(editor.game.environment.lights.indices, id: \.self) { index in
                            row("Point light \(index + 1)", symbol: "lightbulb", target: .light(index), color: Ink.gold, order: order)
                        }
                    }.padding(.horizontal, 7).padding(.bottom, 10)
                }.onChange(of: editor.selection) { _, value in
                    if case .entity(let key) = value { proxy.scrollTo(key) }
                }
            }
            Divider()
            HStack {
                Text("Mesh library").panelHeading()
                Spacer()
                GlyphButton("square.grid.2x2", "Browse Assets  ⌥⌘B", active: editor.showingAssetBrowser, action: editor.toggleAssetBrowser)
                GlyphButton("square.and.arrow.down", "Import OBJ or glTF") { editor.importPanel() }
            }.padding(.leading, 15).padding(.trailing, 8).frame(height: 39)
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) {
                    ForEach(editor.game.meshNames, id: \.self) { key in
                        Button { editor.edit { _ in try editor.insert(mesh: key) } } label: {
                            VStack(spacing: 3) {
                                MeshThumbnail(mesh: editor.game.mesh(key) ?? editor.game.model(key)?.parts.first?.mesh)
                                    .frame(height: 46)
                                Text(key).lineLimit(1).font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.muted)
                            }.padding(6).frame(maxWidth: .infinity).well()
                        }.buttonStyle(.plain).help("Add \(key) to scene")
                    }
                }.padding(.horizontal, 10).padding(.bottom, 10)
            }.frame(height: 165)
        }
    }

    private typealias Node = OutlineTree.Node
    private var rows: [Node] { OutlineTree.rows(in: editor.game, collapsed: editor.collapsed, query: query) }

    /// Click selects, Shift-click selects the range from the active row, Command-click toggles.
    private func pick(_ target: Selection, order: [Selection]) {
        let flags = NSEvent.modifierFlags
        if target == .world { editor.choose(.world); return }
        if flags.contains(.shift) { editor.selectRange(to: target, in: order, extend: flags.contains(.command)) }
        else { editor.select(target, mode: flags.contains(.command) ? .toggle : .replace) }
    }

    private func row(_ title: String, symbol: String, target: Selection, color: Color, node: Node? = nil,
                     order: [Selection] = []) -> some View {
        let active = editor.selection == target
        let selected = active || editor.picked.contains(target)
        let hidden = node.flatMap { editor.game.entities[$0.id]?.hidden } == true
        let collectionHidden = node.map { editor.isHiddenInViewportByCollection($0.id) } == true
        let manualLocked = node.map { editor.locked.contains($0.id) } == true
        let collectionLocked = node.map { editor.game.isLockedByCollection($0.id) } == true
        let locked = manualLocked || collectionLocked
        return HStack(spacing: 5) {
            if let node, node.branch {
                Button {
                    if editor.collapsed.contains(title) { editor.collapsed.remove(title) } else { editor.collapsed.insert(title) }
                } label: {
                    Image(systemName: editor.collapsed.contains(title) ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold)).frame(width: 11, height: 22)
                }.buttonStyle(.plain)
            } else { Color.clear.frame(width: 11) }
            Button {
                editor.focusViewport()
                pick(target, order: order)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: symbol).frame(width: 16).foregroundStyle(selected ? Ink.mint : color)
                    Text(title).lineLimit(1).fontWeight(active ? .semibold : .regular)
                    Spacer(minLength: 0)
                }.opacity(hidden || collectionHidden ? 0.5 : 1).contentShape(Rectangle())
            }.buttonStyle(.plain).help(title)
                .contextMenu {
                    if let node {
                        Button { editor.addObjective(node.id) } label: {
                            Label("Add to Mission", systemImage: "flag.badge.plus")
                        }
                        EntityCollectionsSubmenu(editor: editor, entityID: node.id)
                        Divider()
                        Button("Select Children") {
                            if !editor.picked.contains(target) { editor.choose(target) }
                            editor.selectChildren()
                        }.disabled(!node.branch)
                        Button("Select Hierarchy") {
                            if !editor.picked.contains(target) { editor.choose(target) }
                            editor.selectHierarchy()
                        }.disabled(!node.branch)
                        Button("Group Selection", action: editor.groupSelection).disabled(editor.selectedIDs.isEmpty)
                        Button("Unparent, Keep Transform", action: editor.unparentSelection)
                            .disabled(!editor.selectedIDs.contains { editor.game.entities[$0]?.parent != nil })
                    }
                }
            if let node {
                Button { editor.toggleLock(node.id) } label: {
                    Image(systemName: locked ? "lock.fill" : "lock.open").font(.system(size: 10))
                        .foregroundStyle(collectionLocked && !manualLocked
                                         ? Ink.gold.opacity(0.85)
                                         : Ink.muted.opacity(locked ? 1 : selected ? 0.48 : 0.0001))
                        .frame(width: 16, height: 24)
                }.buttonStyle(.plain).help(
                    collectionLocked && !manualLocked ? "Locked by collection (unlock from its collection row)"
                    : manualLocked ? "Unlock: allow viewport picks and transforms"
                    : "Lock: ignore in viewport picks and transforms"
                )
            }
            if node != nil {
                Button {
                    guard var item = editor.game.entities[title] else { return }
                    item.hidden = !hidden
                    editor.edit { try $0.upsert(item) }
                } label: {
                    Image(systemName: hidden ? "eye.slash" : "eye").font(.system(size: 11))
                        .foregroundStyle(Ink.muted.opacity(selected || hidden ? 1 : 0.48)).frame(width: 20, height: 24)
                }.buttonStyle(.plain).help(hidden ? "Show" : "Hide")
            }
        }.padding(.leading, CGFloat(min(6, node?.depth ?? 0) * 13 + 6)).padding(.trailing, 7).frame(height: 28)
            .foregroundStyle(selected ? Ink.mint : Ink.text)
            .background(active ? Ink.mint.opacity(0.18) : selected ? Ink.mint.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .materialDrop(editor, id: node?.id)
    }
}

/// Isometric previews use the actual mesh and a capped subset of its edges. Coordinates
/// are normalized in object space so profiles, imported geometry and primitives all fit.
private struct MeshThumbnail: View {
    let mesh: Meridian.Mesh?
    var body: some View {
        Canvas { context, size in
            guard let mesh, mesh.radius > 0 else { return }
            let step = max(1, mesh.indices.count / 1300)
            let scale = Float(min(size.width, size.height)) * 0.48 / mesh.radius
            let right = V3(0.82, 0, -0.57), up = V3(-0.23, 0.91, -0.34)
            var edges = Path()
            for i in stride(from: 0, to: mesh.indices.count, by: 3 * step) {
                for corner in 0..<3 {
                    let v = mesh.vertices[Int(mesh.indices[i + corner])].position
                    let p = CGPoint(x: size.width / 2 + CGFloat(dot(v, right) * scale), y: size.height / 2 - CGFloat(dot(v, up) * scale))
                    if corner == 0 { edges.move(to: p) } else { edges.addLine(to: p) }
                }
                edges.closeSubpath()
            }
            context.stroke(edges, with: .color(Ink.mint.opacity(0.67)), lineWidth: 0.5)
        }
    }
}
#endif
