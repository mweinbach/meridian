#if os(macOS)
import AppKit
import Meridian
import SwiftUI

extension Editor {
    static let assetBrowserHeights: ClosedRange<Double> = 150...460

    /// Spawn a registered model, shape, or sculpt at the 3D cursor (origin by default) and select it.
    func placeAssetInScene(_ key: String) {
        guard !playing, game.mesh(key) != nil || game.model(key) != nil else { return }
        let entityID = name(key)
        let position = cursor3D
        edit("Place \(key)") { game in
            try game.upsert(Entity(id: entityID, mesh: key, position: position))
            choose(.entity(entityID))
            tool = .move
        }
    }

    /// Assign a registered texture as the albedo map on every selected entity.
    func assignTextureAsAlbedo(_ key: String, to ids: [String]? = nil) {
        guard !playing, game.texture(key) != nil else { return }
        let targets = (ids ?? selectedIDs).filter { game.entities[$0] != nil }
        guard !targets.isEmpty else {
            showNotice("Select an object to assign texture “\(key)”.")
            return
        }
        edit("Assign texture \(key)") { game in
            for id in targets {
                guard var item = game.entities[id] else { continue }
                item.texture = key
                try game.upsert(item)
            }
        }
    }

    /// Focus a named material in the Inspector's Materials library tab.
    func focusMaterialFromBrowser(_ name: String) {
        showingDirector = false
        showingDrivers = false
        showingCompositor = false
        shots.showingShots = false
        openMaterial(name)
    }

    /// Apply a pose clip to the selected actor if its model matches the clip's target model.
    func applyPoseClipFromBrowser(_ name: String) {
        guard !playing, let clip = game.poseClips[name] else { return }
        guard var actor = entity else {
            showNotice("Select a rigged actor to apply “\(name)”.")
            return
        }
        guard actor.mesh == clip.model else {
            showNotice("“\(name)” targets model “\(clip.model)”, not “\(actor.mesh)”.")
            return
        }
        actor.animation = name
        actor.retarget = nil
        edit("Apply clip \(name)") { try $0.upsert(actor) }
        showNotice("Applied clip “\(name)” to \(actor.id)")
    }

    /// Apply an environment preset or bind an HDR probe as the active sky light.
    func applyEnvironmentFromBrowser(_ item: AssetBrowserItem) {
        guard !playing, case .environment(let isPreset, _, _, _) = item.detail else { return }
        if isPreset {
            edit("Apply environment \(item.name)") { try $0.applyEnvironment(named: item.name) }
            showNotice("Applied environment preset “\(item.name)”")
        } else {
            guard game.environmentProbe(item.name) != nil else { return }
            edit("Set sky light \(item.name)") { game in
                var env = game.environment
                var sky = env.skyLight ?? SkyLight(map: item.name)
                sky.map = item.name
                env.skyLight = sky
                game.environment = env
            }
            showNotice("Applied HDR sky “\(item.name)”")
        }
    }

    /// Select the first entity using a groom and open Groom mode, or place one if unused.
    func openGroomFromBrowser(_ key: String) {
        guard !playing, game.groom(key) != nil else { return }
        let users = game.entities.values.filter { $0.mesh == key }.map(\.id).sorted()
        if let first = users.first {
            choose(.entity(first))
            if canGroom { enterGroomMode() }
        } else {
            placeAssetInScene(key)
        }
    }

    func selectAssetUsers(_ item: AssetBrowserItem) {
        let ids: [String]
        switch item.detail {
        case .model, .shape, .sculpt, .groom:
            ids = game.entities.values.filter { $0.mesh == item.name }.map(\.id).sorted()
        case .material:
            ids = game.visualMaterialUsers(item.name)
        case .texture:
            let mats = Set(game.visualMaterials.filter {
                $0.value.texture == item.name || $0.value.normalMap == item.name
                    || $0.value.orm == item.name || $0.value.height == item.name || $0.value.emissionMap == item.name
            }.keys)
            ids = game.entities.values.filter {
                $0.texture == item.name || $0.normalMap == item.name || $0.orm == item.name
                    || $0.emissionMap == item.name || $0.visualMaterial.map(mats.contains) == true
            }.map(\.id).sorted()
        case .audio:
            ids = game.entities.values.filter { $0.audio?.clip == item.name }.map(\.id).sorted()
        case .poseClip:
            ids = game.entities.values.filter { $0.animation == item.name || $0.retarget?.clip == item.name }.map(\.id).sorted()
        case .textureGraph, .environment, .diskFile:
            ids = []
        }
        guard let first = ids.first else { return }
        setSelection(Set(ids.map(Selection.entity)), active: .entity(first))
    }

    func canDeleteUnusedAsset(_ item: AssetBrowserItem) -> Bool {
        guard item.isRegistered, item.usageCount == 0 else { return false }
        switch item.detail {
        case .material, .sculpt: return true
        case .shape: return game.shapeDependants(of: item.name).isEmpty
        case .environment(let isPreset, let active, _, _): return isPreset && !active
        default: return false
        }
    }

    func deleteUnusedAsset(_ item: AssetBrowserItem) {
        guard canDeleteUnusedAsset(item) else { return }
        switch item.detail {
        case .material:
            deleteMaterial(item.name, users: .unbind)
        case .shape:
            edit("Delete shape \(item.name)") { try $0.removeShape(item.name) }
        case .sculpt:
            edit("Delete sculpt \(item.name)") { try $0.removeSculpt(item.name) }
        case .environment(let isPreset, _, _, _) where isPreset:
            edit("Delete preset \(item.name)") { $0.removeEnvironment(named: item.name) }
        default:
            break
        }
    }

    func performPrimaryAssetAction(_ item: AssetBrowserItem) {
        switch item.detail {
        case .model, .shape, .sculpt:
            placeAssetInScene(item.name)
        case .material:
            if selectedIDs.isEmpty { focusMaterialFromBrowser(item.name) }
            else { assignMaterial(item.name, to: selectedIDs) }
        case .textureGraph:
            openTextureGraph(named: item.name)
        case .texture:
            if selectedIDs.isEmpty { copyAssetKey(item.name) }
            else { assignTextureAsAlbedo(item.name) }
        case .groom:
            openGroomFromBrowser(item.name)
        case .poseClip:
            applyPoseClipFromBrowser(item.name)
        case .environment:
            applyEnvironmentFromBrowser(item)
        case .audio:
            copyAssetKey(item.name)
        case .diskFile(let importKind, _):
            if let url = item.fileURL { importAsset(url, kind: importKind, assign: false) }
        }
    }

    func copyAssetKey(_ key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key, forType: .string)
        showNotice("Copied “\(key)”")
    }
}

/// Resizable dark-theme bottom drawer indexing project and scene assets.
struct AssetBrowserPanel: View {
    @ObservedObject var editor: Editor
    @ObservedObject var thumbnails: AssetBrowserThumbnails
    @ObservedObject var studio: MaterialStudio
    @State private var category: AssetBrowserCategory = .all
    @State private var sort: AssetBrowserSort = .name
    @State private var layout: AssetBrowserLayout = .grid
    @State private var query = ""
    @State private var selectedID: String?
    @State private var refreshNonce = 0
    @State private var resizeFrom: Double?
    var fixedHeight: Double? = nil

    init(editor: Editor, fixedHeight: Double? = nil) {
        self.editor = editor
        self.thumbnails = editor.assetBrowserThumbnails
        self.studio = editor.materialStudio
        self.fixedHeight = fixedHeight
    }

    var body: some View {
        let _ = refreshNonce
        let allItems = AssetBrowserIndex.items(in: editor.game, root: editor.root)
        let counts = AssetBrowserIndex.counts(for: allItems)
        let filtered = AssetBrowserIndex.filter(allItems, category: category, query: query, sort: sort)
        let selected = selectedID.flatMap { id in filtered.first(where: { $0.id == id }) ?? allItems.first(where: { $0.id == id }) }

        VStack(spacing: 0) {
            if fixedHeight == nil { resizeHandle }
            toolbar(count: filtered.count, total: allItems.count)
            Divider()
            HStack(spacing: 0) {
                categorySidebar(counts: counts)
                    .frame(width: 164)
                Divider()
                VStack(spacing: 0) {
                    if filtered.isEmpty {
                        emptyState(total: allItems.count)
                    } else if layout == .grid {
                        gridView(filtered)
                    } else {
                        listView(filtered)
                    }
                    Divider()
                    footer(selected: selected)
                }
            }
        }
        .frame(height: fixedHeight ?? editor.assetBrowserHeight)
        .background(Ink.raised)
        .onAppear { editor.enableMaterialDrops() }
    }

    private var resizeHandle: some View {
        Rectangle().fill(Ink.border).frame(height: 1).padding(.vertical, 2).frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = resizeFrom ?? editor.assetBrowserHeight
                    resizeFrom = start
                    let next = start - value.translation.height
                    editor.assetBrowserHeight = min(Editor.assetBrowserHeights.upperBound,
                                                    max(Editor.assetBrowserHeights.lowerBound, next))
                }.onEnded { _ in resizeFrom = nil })
            .accessibilityLabel("Resize asset browser")
    }

    private func toolbar(count: Int, total: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "square.grid.2x2").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.mint)
            Text("Asset Browser").panelHeading()
            Text(count == total ? "\(total)" : "\(count) / \(total)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(Ink.muted)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").font(.system(size: 10.5)).foregroundStyle(Ink.muted)
                TextField("Filter assets", text: $query).textFieldStyle(.plain).font(.system(size: 11))
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(Ink.muted)
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 8).frame(width: 190, height: 24).well()
            Picker("Sort", selection: $sort) {
                ForEach(AssetBrowserSort.allCases) { Text("Sort: \($0.rawValue)").tag($0) }
            }.labelsHidden().pickerStyle(.menu).fixedSize().controlSize(.small)
                .help("Sort assets")
            HStack(spacing: 1) {
                layoutButton(.grid, "square.grid.2x2", "Thumbnail grid")
                layoutButton(.list, "list.bullet", "Compact list")
            }.padding(2).well()
            AssetBrowserLibrary(editor: editor)
            GlyphButton("arrow.clockwise", "Refresh asset index") { refreshNonce &+= 1 }
            GlyphButton("square.and.arrow.down", "Import OBJ or glTF") { editor.importPanel() }
            if fixedHeight == nil {
                GlyphButton("xmark", "Close Asset Browser  ⌥⌘B") { editor.showingAssetBrowser = false }
            }
        }.padding(.horizontal, 12).frame(height: 34)
    }

    private func layoutButton(_ mode: AssetBrowserLayout, _ symbol: String, _ hint: String) -> some View {
        Button { layout = mode } label: {
            Image(systemName: symbol).font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(layout == mode ? Ink.mint : Ink.muted)
                .frame(width: 22, height: 19)
                .background(layout == mode ? Ink.mint.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 3))
        }.buttonStyle(.plain).help(hint)
    }

    private func categorySidebar(counts: [AssetBrowserCategory: Int]) -> some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(AssetBrowserCategory.allCases) { cat in
                    let active = category == cat
                    let count = counts[cat] ?? 0
                    Button { category = cat } label: {
                        HStack(spacing: 6) {
                            Image(systemName: cat.symbol)
                                .font(.system(size: 10.5))
                                .frame(width: 14)
                                .foregroundStyle(active ? Ink.mint : categoryAccent(cat).opacity(count > 0 ? 0.85 : 0.4))
                            Text(cat.rawValue)
                                .font(.system(size: 11, weight: active ? .semibold : .regular))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text("\(count)")
                                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(active ? Ink.mint : Ink.muted)
                        }
                        .padding(.horizontal, 8).frame(height: 24)
                        .foregroundStyle(active ? Ink.text : (count > 0 ? Ink.text.opacity(0.88) : Ink.muted.opacity(0.6)))
                        .background(active ? Ink.mint.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(6)
        }.background(Ink.surface)
    }

    private func gridView(_ items: [AssetBrowserItem]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112, maximum: 138), spacing: 8)], spacing: 8) {
                ForEach(items) { item in
                    let active = selectedID == item.id
                    VStack(alignment: .leading, spacing: 5) {
                        ZStack(alignment: .topTrailing) {
                            thumbnailView(for: item, size: CGSize(width: 104, height: 68))
                                .frame(maxWidth: .infinity).frame(height: 68)
                                .background(Ink.inset, in: RoundedRectangle(cornerRadius: 5))
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.border))
                            Text(item.category.shortLabel)
                                .font(.system(size: 8, weight: .bold))
                                .textCase(.uppercase)
                                .padding(.horizontal, 4).padding(.vertical, 1.5)
                                .foregroundStyle(Ink.text.opacity(0.95))
                                .background(categoryAccent(item.category).opacity(0.34), in: RoundedRectangle(cornerRadius: 3))
                                .background(Ink.inset.opacity(0.78), in: RoundedRectangle(cornerRadius: 3))
                                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(categoryAccent(item.category).opacity(0.6), lineWidth: 0.5))
                                .padding(4)
                        }
                        Text(item.name)
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Ink.mint : Ink.text)
                            .lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 4) {
                            Text(item.subtitle)
                                .font(.system(size: 9.5))
                                .foregroundStyle(Ink.muted)
                                .lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 0)
                            if item.usageCount == 0 && item.isRegistered {
                                Circle().fill(Ink.muted.opacity(0.45)).frame(width: 5, height: 5).help("Unused")
                            } else if item.usageCount > 0 {
                                Text("\(item.usageCount)")
                                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                                    .padding(.horizontal, 4).padding(.vertical, 0.5)
                                    .foregroundStyle(Ink.mint)
                                    .background(Ink.mint.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                    .padding(6)
                    .background(active ? Ink.mint.opacity(0.14) : Ink.surface, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(active ? Ink.mint.opacity(0.65) : Ink.border, lineWidth: active ? 1 : 0.7))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        selectedID = item.id
                        editor.performPrimaryAssetAction(item)
                    }
                    .onTapGesture { selectedID = item.id }
                    .modifier(AssetDraggable(item: item, accent: categoryAccent(item.category)))
                    .contextMenu { itemContextMenu(item) }
                    .help("\(item.name) · \(item.subtitle)")
                }
            }.padding(10)
        }.background(Ink.inset.opacity(0.55))
    }

    private func listView(_ items: [AssetBrowserItem]) -> some View {
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(items) { item in
                    let active = selectedID == item.id
                    HStack(spacing: 8) {
                        thumbnailView(for: item, size: CGSize(width: 28, height: 24))
                            .frame(width: 28, height: 24)
                            .background(Ink.inset, in: RoundedRectangle(cornerRadius: 3))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                        Text(item.name)
                            .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Ink.mint : Ink.text)
                            .lineLimit(1).truncationMode(.middle)
                        Text(item.category.shortLabel)
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .foregroundStyle(categoryAccent(item.category))
                            .background(categoryAccent(item.category).opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
                        Spacer(minLength: 8)
                        Text(item.subtitle)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(Ink.muted)
                            .lineLimit(1)
                        Text(item.usageCount == 0 ? (item.isRegistered ? "Unused" : "Disk") : "\(item.usageCount) use\(item.usageCount == 1 ? "" : "s")")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(item.usageCount > 0 ? Ink.mint : Ink.muted)
                            .frame(width: 56, alignment: .trailing)
                    }
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(active ? Ink.mint.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        selectedID = item.id
                        editor.performPrimaryAssetAction(item)
                    }
                    .onTapGesture { selectedID = item.id }
                    .modifier(AssetDraggable(item: item, accent: categoryAccent(item.category)))
                    .contextMenu { itemContextMenu(item) }
                }
            }.padding(6)
        }.background(Ink.inset.opacity(0.55))
    }

    @ViewBuilder
    private func thumbnailView(for item: AssetBrowserItem, size: CGSize) -> some View {
        if case .material = item.detail, let look = editor.game.visualMaterial(named: item.name) {
            let side = min(size.width, size.height) * 0.82
            MaterialSwatch(studio: studio, name: item.name, look: look,
                           albedo: look.texture.flatMap(editor.game.texture), size: side)
        } else if let cacheKey = thumbnails.cacheKey(for: item, game: editor.game) {
            ZStack {
                if let cg = thumbnails.image(for: cacheKey) {
                    let isEnv: Bool = if case .environment = item.detail { true } else { false }
                    Image(decorative: cg, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: isEnv || item.category == .textures || item.category == .textureGraphs ? .fill : .fit)
                } else {
                    badgeIcon(for: item, size: size)
                }
            }.task(id: cacheKey) {
                await thumbnails.prepare(item: item, game: editor.game)
            }
        } else {
            badgeIcon(for: item, size: size)
        }
    }

    private func badgeIcon(for item: AssetBrowserItem, size: CGSize) -> some View {
        let accent = categoryAccent(item.category)
        let compact = min(size.width, size.height) < 32
        return ZStack {
            if !compact {
                LinearGradient(colors: [accent.opacity(0.20), Ink.inset], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            Image(systemName: item.category.symbol)
                .font(.system(size: compact ? 12 : 22, weight: .medium))
                .foregroundStyle(accent.opacity(item.isRegistered ? 0.92 : 0.6))
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyState(total: Int) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "square.grid.2x2").font(.system(size: 20)).foregroundStyle(Ink.muted.opacity(0.7))
            Text(total == 0 ? "No assets in this scene yet." : "No matching assets in \(category.rawValue).")
                .font(.system(size: 11.5)).foregroundStyle(Ink.muted)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.inset.opacity(0.55))
    }

    private func footer(selected: AssetBrowserItem?) -> some View {
        HStack(spacing: 8) {
            if let item = selected {
                Image(systemName: item.category.symbol).font(.system(size: 10.5)).foregroundStyle(categoryAccent(item.category))
                Text(item.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                Text("·").foregroundStyle(Ink.muted)
                Text(item.subtitle).font(.system(size: 10.5)).foregroundStyle(Ink.muted).lineLimit(1)
                if item.isRegistered {
                    Text(item.usageCount == 0 ? "Unused" : "Used by \(item.usageCount)")
                        .font(.system(size: 9.5, weight: .medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .foregroundStyle(item.usageCount == 0 ? Ink.muted : Ink.mint)
                        .background((item.usageCount == 0 ? Ink.muted : Ink.mint).opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 8)
                primaryButton(for: item)
                if case .material = item.detail {
                    Button("Edit") { editor.focusMaterialFromBrowser(item.name) }.controlSize(.mini)
                }
                if let url = item.fileURL {
                    Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.controlSize(.mini)
                }
                if editor.canDeleteUnusedAsset(item) {
                    Button("Delete") { editor.deleteUnusedAsset(item); selectedID = nil }.controlSize(.mini)
                }
            } else {
                Text("Select an asset to inspect, or double-click to place or apply.")
                    .font(.system(size: 10.5)).foregroundStyle(Ink.muted)
                Spacer()
            }
        }.padding(.horizontal, 12).frame(height: 30).background(Ink.surface)
    }

    @ViewBuilder
    private func primaryButton(for item: AssetBrowserItem) -> some View {
        switch item.detail {
        case .model, .shape, .sculpt:
            Button("Place in Scene") { editor.placeAssetInScene(item.name) }
                .controlSize(.mini).disabled(editor.playing)
        case .material:
            Button("Assign to Selection") { editor.assignMaterial(item.name, to: editor.selectedIDs) }
                .controlSize(.mini).disabled(editor.playing || editor.selectedIDs.isEmpty)
        case .textureGraph:
            Button("Edit Texture Graph") { editor.openTextureGraph(named: item.name) }
                .controlSize(.mini).disabled(editor.playing)
        case .texture:
            Button("Assign as Albedo") { editor.assignTextureAsAlbedo(item.name) }
                .controlSize(.mini).disabled(editor.playing || editor.selectedIDs.isEmpty)
        case .groom:
            Button(item.usageCount > 0 ? "Select / Groom" : "Place in Scene") { editor.openGroomFromBrowser(item.name) }
                .controlSize(.mini).disabled(editor.playing)
        case .poseClip:
            Button("Apply to Actor") { editor.applyPoseClipFromBrowser(item.name) }
                .controlSize(.mini).disabled(editor.playing || editor.entity == nil)
        case .environment(let isPreset, _, _, _):
            Button(isPreset ? "Apply Preset" : "Apply HDR") { editor.applyEnvironmentFromBrowser(item) }
                .controlSize(.mini).disabled(editor.playing)
        case .audio:
            Button("Copy Key") { editor.copyAssetKey(item.name) }.controlSize(.mini)
        case .diskFile(let importKind, _):
            Button("Import") {
                if let url = item.fileURL { editor.importAsset(url, kind: importKind, assign: false) }
            }.controlSize(.mini).disabled(editor.playing)
        }
    }

    @ViewBuilder
    private func itemContextMenu(_ item: AssetBrowserItem) -> some View {
        switch item.detail {
        case .model, .shape, .sculpt:
            Button("Place in Scene") { editor.placeAssetInScene(item.name) }.disabled(editor.playing)
            Button("Select Users") { editor.selectAssetUsers(item) }.disabled(item.usageCount == 0)
        case .material:
            Button("Assign to Selection") { editor.assignMaterial(item.name, to: editor.selectedIDs) }
                .disabled(editor.playing || editor.selectedIDs.isEmpty)
            Button("Edit Material") { editor.focusMaterialFromBrowser(item.name) }
            Button("Select Users") { editor.selectAssetUsers(item) }.disabled(item.usageCount == 0)
        case .textureGraph:
            Button("Edit Texture Graph") { editor.openTextureGraph(named: item.name) }.disabled(editor.playing)
        case .texture:
            Button("Assign as Albedo") { editor.assignTextureAsAlbedo(item.name) }
                .disabled(editor.playing || editor.selectedIDs.isEmpty)
            Button("Copy Key") { editor.copyAssetKey(item.name) }
            Button("Select Users") { editor.selectAssetUsers(item) }.disabled(item.usageCount == 0)
        case .groom:
            Button(item.usageCount > 0 ? "Select / Groom" : "Place in Scene") { editor.openGroomFromBrowser(item.name) }
                .disabled(editor.playing)
        case .poseClip:
            Button("Apply to Selected Actor") { editor.applyPoseClipFromBrowser(item.name) }
                .disabled(editor.playing || editor.entity == nil)
            Button("Copy Key") { editor.copyAssetKey(item.name) }
        case .environment(let isPreset, _, _, _):
            Button(isPreset ? "Apply Preset" : "Apply HDR") { editor.applyEnvironmentFromBrowser(item) }
                .disabled(editor.playing)
        case .audio:
            Button("Copy Key") { editor.copyAssetKey(item.name) }
            Button("Select Users") { editor.selectAssetUsers(item) }.disabled(item.usageCount == 0)
        case .diskFile(let importKind, _):
            Button("Import into Scene") {
                if let url = item.fileURL { editor.importAsset(url, kind: importKind, assign: false) }
            }.disabled(editor.playing)
        }
        if let url = item.fileURL {
            Divider()
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        if editor.canDeleteUnusedAsset(item) {
            Divider()
            Button("Delete Unused Asset", role: .destructive) {
                editor.deleteUnusedAsset(item)
                if selectedID == item.id { selectedID = nil }
            }
        }
    }

    private func categoryAccent(_ cat: AssetBrowserCategory) -> Color {
        switch cat {
        case .all: Ink.mint
        case .models: Ink.mint
        case .shapes: Color(red: 0.44, green: 0.72, blue: 1.0)
        case .materials: Color(red: 0.76, green: 0.56, blue: 1.0)
        case .textureGraphs: Color(red: 0.96, green: 0.50, blue: 0.74)
        case .textures: Color(red: 0.34, green: 0.86, blue: 0.62)
        case .sculpts: Ink.gold
        case .grooms: Color(red: 0.95, green: 0.62, blue: 0.38)
        case .environments: Color(red: 0.45, green: 0.84, blue: 0.98)
        case .poseClips: Color(red: 0.96, green: 0.78, blue: 0.34)
        case .audio: Color(red: 0.94, green: 0.46, blue: 0.46)
        }
    }
}

private struct AssetDraggable: ViewModifier {
    let item: AssetBrowserItem
    let accent: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if let payload = AssetDragPayload(item: item) {
            content.draggable(payload) {
                HStack(spacing: 6) {
                    Image(systemName: item.category.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(item.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Ink.text)
                }
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Ink.raised, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(accent.opacity(0.65), lineWidth: 1))
            }
        } else {
            content
        }
    }
}
#endif
