#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// Full visual node graph editor panel for authoring, previewing, saving and baking `TextureGraph` assets.
struct TextureGraphEditorPanel: View {
    @ObservedObject var state: TextureGraphEditorState
    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                canvasArea
                Divider()
                sidebar
            }
        }
        .background(Ink.surface)
        .foregroundStyle(Ink.text)
        .tint(Ink.mint)
        .font(.system(size: 12))
        .preferredColorScheme(.dark)
        .onAppear {
            state.refreshAvailableGraphs()
            if state.previewImages.isEmpty && !state.graph.outputs.isEmpty {
                state.schedulePreview(immediate: true)
            }
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 6) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Ink.mint)
            Text("Texture Graph")
                .font(.system(size: 13, weight: .semibold))
            Text("/").foregroundStyle(Ink.muted)
            Text(state.name)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1).truncationMode(.middle)
            if state.isDirty {
                Circle().fill(Ink.gold).frame(width: 6, height: 6).help("Unsaved texture graph changes")
            }

            if !state.isPaintFill {
                Divider().frame(height: 16).padding(.horizontal, 4)
                libraryMenus
            }

            Divider().frame(height: 16).padding(.horizontal, 4)

            Button {
                if state.showAddNodeMenu { state.showAddNodeMenu = false }
                else { state.openAddNodeMenu(at: nil) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                    Text("Add Node").font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 9).frame(height: 25)
                .foregroundStyle(Ink.mint)
                .background(Ink.mint.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.mint.opacity(0.35)))
            }
            .buttonStyle(.plain)
            .help("Add a node to the graph  ⇧A")

            GlyphButton("rectangle.3.group", "Auto-layout graph") { state.autoLayout() }
            GlyphButton("arrow.up.left.and.arrow.down.right", "Fit view  F") {
                state.fitView(in: state.lastCanvasSize)
            }
            GlyphButton("photo", state.showThumbnails ? "Hide node thumbnails" : "Show node thumbnails",
                        active: state.showThumbnails) {
                state.showThumbnails.toggle()
            }

            Divider().frame(height: 16).padding(.horizontal, 2)

            GlyphButton("arrow.uturn.backward", "Undo graph edit  ⌘Z") { state.undo() }.disabled(!state.canUndo)
            GlyphButton("arrow.uturn.forward", "Redo graph edit  ⇧⌘Z") { state.redo() }.disabled(!state.canRedo)

            Spacer(minLength: 8)

            if state.isPaintFill {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply to Fill") {
                    do { try state.applyToFill(); dismiss() }
                    catch { state.setStatus(error.localizedDescription, error: true) }
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(state.validationError != nil)
            } else {
                libraryActions
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Ink.raised)
    }

    @ViewBuilder private var libraryMenus: some View {
        Menu {
            ForEach(TextureGraphPreset.allCases) { preset in
                Button(preset.rawValue) { state.newGraph(preset: preset) }
            }
        } label: {
            Label("New", systemImage: "doc.badge.plus").font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Create a new texture graph from a starter preset")

        Menu {
            if !state.availableGraphs.isEmpty {
                Section("Project Graphs") {
                    ForEach(state.availableGraphs, id: \.self) { graphName in
                        Button(graphName) { state.openGraph(named: graphName) }
                    }
                }
                Divider()
            }
            Button("Open JSON File…") { state.openGraphPanel() }
        } label: {
            Label("Open", systemImage: "folder").font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Open an existing texture graph from this project or disk")
    }

    @ViewBuilder private var libraryActions: some View {
        Button { state.saveGraph() } label: {
            Label("Save", systemImage: "square.and.arrow.down")
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 10).frame(height: 26)
                .background(Ink.surface, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.border))
        }
        .buttonStyle(.plain)
        .help("Save material.json to the project")

        Button { state.bakeMaps() } label: {
            HStack(spacing: 5) {
                if state.isBaking {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                } else {
                    Image(systemName: "hammer.fill").font(.system(size: 10.5))
                }
                Text(state.isBaking ? "Baking…" : "Bake Maps")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .padding(.horizontal, 12).frame(height: 26)
            .foregroundStyle(Ink.inset)
            .background(state.validationError != nil ? Ink.muted : Ink.mint, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .disabled(state.isBaking || state.validationError != nil)
        .help("Render full-resolution maps to @textures and register them in the scene")
    }

    // MARK: - Canvas & Overlays

    private var canvasArea: some View {
        ZStack(alignment: .topLeading) {
            TextureGraphCanvas(state: state, revision: state.canvasRevision)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Top floating error / status bar.
            if let error = state.validationError {
                statusPill(error, symbol: "exclamationmark.triangle.fill", color: Color(red: 0.92, green: 0.30, blue: 0.30), dismissible: false)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if let status = state.statusMessage {
                let color = state.statusIsError ? Color(red: 0.92, green: 0.30, blue: 0.30) : Ink.mint
                let symbol = state.statusIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
                statusPill(status, symbol: symbol, color: color, dismissible: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .center)
            }

            // Searchable Add Node overlay (renders inside the window and in offscreen captures).
            if state.showAddNodeMenu {
                addNodeMenu
                    .padding(.leading, 18)
                    .padding(.top, 14)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
            }

            // Bottom-left stats & hotkey strip.
            VStack {
                Spacer()
                HStack(spacing: 10) {
                    Text("\(Int((state.zoom * 100).rounded()))%")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6).frame(height: 20)
                        .background(Ink.raised.opacity(0.92), in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Ink.border))
                    Text("\(state.graph.nodes.count) nodes · \(state.wires.count) wires")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Ink.muted)
                    Spacer()
                    Text("Space/⌥ Drag Pan · Scroll Zoom · ⇧A Add · F Fit · ⌫ Delete")
                        .font(.system(size: 10))
                        .foregroundStyle(Ink.muted.opacity(0.85))
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Ink.raised.opacity(0.82), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func statusPill(_ text: String, symbol: String, color: Color, dismissible: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(color)
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(2)
            if dismissible {
                Button { state.clearStatus() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.muted)
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(Ink.raised.opacity(0.96), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(color.opacity(0.6)))
        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
        .frame(maxWidth: 640)
    }

    private var addNodeMenu: some View {
        let sections = TextureGraphCatalog.sections(matching: state.addNodeSearch)
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Ink.muted)
                TextField("Search \(TextureGraphCatalog.entries.count) nodes…", text: $state.addNodeSearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                    .onSubmit {
                        if let first = sections.first?.entries.first {
                            state.addNode(kind: first.spec.kind, at: state.addNodeGraphPosition)
                        }
                    }
                if !state.addNodeSearch.isEmpty {
                    Button { state.addNodeSearch = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Ink.muted)
                    }.buttonStyle(.plain)
                }
                Button { state.showAddNodeMenu = false } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.muted)
                }.buttonStyle(.plain).help("Close  Esc")
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(Ink.inset)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if sections.isEmpty {
                        Text("No node matches “\(state.addNodeSearch)”.")
                            .font(.system(size: 11)).foregroundStyle(Ink.muted)
                            .padding(12)
                    } else {
                        ForEach(sections, id: \.category) { section in
                            HStack(spacing: 5) {
                                Image(systemName: section.category.symbol)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(section.category.color)
                                Text(section.category.rawValue)
                                    .font(.system(size: 9.5, weight: .bold))
                                    .tracking(0.8)
                                    .textCase(.uppercase)
                                    .foregroundStyle(section.category.color)
                            }
                            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
                            ForEach(section.entries) { entry in
                                Button {
                                    state.addNode(kind: entry.spec.kind, at: state.addNodeGraphPosition)
                                } label: {
                                    HStack(spacing: 7) {
                                        Circle().fill(entry.category.color.opacity(0.85)).frame(width: 6, height: 6)
                                        Text(entry.displayName)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(Ink.text)
                                        Spacer(minLength: 6)
                                        Text(entry.spec.summary)
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(Ink.muted)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    .padding(.horizontal, 10).frame(height: 24)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(entry.spec.summary)
                            }
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 400)
        }
        .frame(width: 308)
        .background(Ink.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.16)))
        .shadow(color: .black.opacity(0.55), radius: 18, y: 8)
        .onAppear { searchFocused = true }
    }

    // MARK: - Right Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            TextureGraphInspector(state: state)
                .frame(maxHeight: .infinity)
            Divider()
            TextureGraphPreviewPane(state: state)
        }
        .frame(width: 304)
        .background(Ink.surface)
    }
}

/// Hosts the resizable Texture Graph Editor window, following Studio's `AgentConnectionsWindow` pattern.
@MainActor final class TextureGraphWindow {
    private(set) var state: TextureGraphEditorState?
    private var window: NSWindow?

    var isKey: Bool { window?.isKeyWindow == true }

    func show(editor: Editor, named graphName: String? = nil) {
        let model: TextureGraphEditorState
        if let existing = state {
            existing.editor = editor
            existing.refreshAvailableGraphs()
            model = existing
        } else {
            let created = TextureGraphEditorState(editor: editor, preset: .stone)
            state = created
            model = created
        }

        if let graphName {
            let trimmed = graphName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if model.availableGraphs.contains(trimmed) {
                    model.openGraph(named: trimmed)
                } else {
                    model.name = trimmed
                    model.setStatus("No saved graph for “\(trimmed)” yet — edit and save or bake to create it.")
                }
            }
        }

        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let frame = NSRect(x: 0, y: 0, width: 1280, height: 760)
        let hosting = NSHostingController(rootView: TextureGraphEditorPanel(state: model))
        hosting.sizingOptions = []
        let created = NSWindow(contentViewController: hosting)
        created.setFrame(frame, display: false)
        created.title = "Texture Graph — Meridian Studio"
        created.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        created.contentMinSize = NSSize(width: 980, height: 620)
        created.isReleasedWhenClosed = false
        created.appearance = NSAppearance(named: .darkAqua)
        created.center()
        created.makeKeyAndOrderFront(nil)
        window = created
    }

    func close() {
        window?.close()
    }
}

extension Editor {
    /// Open the Texture Graph node editor window, optionally loading a named project graph.
    func openTextureGraph(named name: String? = nil) {
        textureGraphWindow.show(editor: self, named: name)
    }
}
#endif
