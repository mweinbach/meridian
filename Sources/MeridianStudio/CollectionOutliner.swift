#if os(macOS)
import AppKit
import Meridian
import SwiftUI

extension SceneCollectionColor {
    var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var tint: Color {
        switch self {
        case .none: Ink.muted
        case .red: Color(red: 0.94, green: 0.40, blue: 0.40)
        case .orange: Color(red: 0.95, green: 0.60, blue: 0.29)
        case .yellow: Color(red: 0.95, green: 0.80, blue: 0.30)
        case .green: Color(red: 0.30, green: 0.85, blue: 0.55)
        case .blue: Color(red: 0.36, green: 0.64, blue: 1.00)
        case .purple: Color(red: 0.69, green: 0.49, blue: 1.00)
        case .pink: Color(red: 0.96, green: 0.45, blue: 0.71)
        case .brown: Color(red: 0.74, green: 0.55, blue: 0.39)
        }
    }
}

extension Editor {
    static let collectionDragPrefix = "meridian-collection:"

    var sortedCollections: [SceneCollection] {
        (game.collections ?? []).sorted { $0.name < $1.name }
    }

    /// True when `soloCollection` matches an existing collection and `id` is outside it
    /// (including nested descendant collections).
    func isHiddenBySolo(_ id: String) -> Bool {
        guard let solo = soloCollection,
              let collections = game.collections,
              collections.contains(where: { $0.name == solo }) else { return false }
        return !SceneCollection.effectiveEntities(of: solo, in: collections).contains(id)
    }

    func isCollectionEffectivelyHidden(_ collection: SceneCollection, forRender: Bool = false) -> Bool {
        SceneCollection.isEffectivelyHidden(collection, in: game.collections ?? [], forRender: forRender)
    }

    func isCollectionEffectivelyLocked(_ collection: SceneCollection) -> Bool {
        SceneCollection.isEffectivelyLocked(collection, in: game.collections ?? [])
    }

    /// True when `id` is currently hidden from the Studio viewport by solo or collection flags.
    func isHiddenInViewportByCollection(_ id: String) -> Bool {
        if let solo = soloCollection,
           game.collections?.contains(where: { $0.name == solo }) == true {
            return isHiddenBySolo(id)
        }
        return game.isHiddenByCollection(id, forRender: false)
    }

    func toggleSoloCollection(_ name: String) {
        guard game.collections?.contains(where: { $0.name == name }) == true else {
            soloCollection = nil
            return
        }
        soloCollection = soloCollection == name ? nil : name
        if let active = soloCollection {
            showNotice("Soloing collection “\(active)”")
        }
    }

    func toggleAssetBrowser() {
        showingAssetBrowser.toggle()
    }

    /// Show a brief non-blocking notice in the bottom status bar.
    func showNotice(_ text: String, duration: Double = 3.5) {
        statusNoticeTask?.cancel()
        statusNotice = text
        let nanos = UInt64(max(0.5, duration) * 1_000_000_000)
        statusNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self, self.statusNotice == text else { return }
            self.statusNotice = nil
        }
    }

    private func unusedCollectionName(_ base: String = "Collection") -> String {
        let used = Set((game.collections ?? []).map(\.name))
        if !used.contains(base) { return base }
        var index = 2
        while used.contains("\(base) \(index)") { index += 1 }
        return "\(base) \(index)"
    }

    @discardableResult
    func createCollection(named proposed: String? = nil, entities: [String] = [],
                          color: SceneCollectionColor? = nil, parent: String? = nil) -> String? {
        guard !playing else { return nil }
        let name: String
        if let proposed {
            let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard SceneCollection.validName(trimmed) else {
                message = "Choose a collection name of 1 to \(SceneCollection.maximumNameLength) characters."
                return nil
            }
            guard game.collections?.contains(where: { $0.name == trimmed }) != true else {
                message = "A collection named “\(trimmed)” already exists."
                return nil
            }
            name = trimmed
        } else {
            name = unusedCollectionName()
        }
        let valid = entities.filter { game.entities[$0] != nil }
        let collection = SceneCollection(name: name, entities: valid, color: color, parent: parent)
        edit(parent.map { "New child collection \(name) under \($0)" } ?? "New collection \(name)") {
            try $0.setCollection(collection)
        }
        if game.collections?.contains(where: { $0.name == name }) == true {
            collapsedCollections.remove(name)
            if let parent { collapsedCollections.remove(parent) }
            return name
        }
        return nil
    }

    /// Reparent a collection under `parent` (or `nil` for root) as a single undo step.
    @discardableResult
    func reparentCollection(_ name: String, to parent: String?) -> Bool {
        guard !playing, var item = game.collections?.first(where: { $0.name == name }),
              item.parent != parent, name != parent else { return false }
        item.parent = parent
        let label = parent.map { "Move collection \(name) under \($0)" } ?? "Move collection \(name) to root"
        edit(label) { try $0.setCollection(item) }
        if game.collections?.first(where: { $0.name == name })?.parent == parent {
            if let parent { collapsedCollections.remove(parent) }
            return true
        }
        return false
    }

    func setCollectionHidden(_ name: String, _ hidden: Bool) {
        guard var item = game.collections?.first(where: { $0.name == name }) else { return }
        item.hidden = hidden ? true : nil
        edit(hidden ? "Hide collection \(name)" : "Show collection \(name)") { try $0.setCollection(item) }
    }

    func setCollectionRenderHidden(_ name: String, _ hidden: Bool) {
        guard var item = game.collections?.first(where: { $0.name == name }) else { return }
        item.renderHidden = hidden ? true : nil
        edit(hidden ? "Disable render for \(name)" : "Enable render for \(name)") { try $0.setCollection(item) }
    }

    func setCollectionLocked(_ name: String, _ locked: Bool) {
        guard var item = game.collections?.first(where: { $0.name == name }) else { return }
        item.locked = locked ? true : nil
        if locked { transform = nil }
        edit(locked ? "Lock collection \(name)" : "Unlock collection \(name)") { try $0.setCollection(item) }
    }

    func setCollectionColor(_ name: String, _ color: SceneCollectionColor) {
        guard var item = game.collections?.first(where: { $0.name == name }) else { return }
        item.color = color == .none ? nil : color
        edit("Color collection \(name)") { try $0.setCollection(item) }
    }

    func renameCollection(_ old: String, to proposed: String) {
        let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != old, !trimmed.isEmpty else { return }
        let wasCollapsed = collapsedCollections.contains(old)
        edit("Rename collection \(old) to \(trimmed)") { try $0.renameCollection(old, to: trimmed) }
        if game.collections?.contains(where: { $0.name == trimmed }) == true {
            if soloCollection == old { soloCollection = trimmed }
            if wasCollapsed {
                collapsedCollections.remove(old)
                collapsedCollections.insert(trimmed)
            }
        }
    }

    func deleteCollection(_ name: String) {
        edit("Delete collection \(name)") { try $0.removeCollection(name) }
        if soloCollection == name { soloCollection = nil }
        collapsedCollections.remove(name)
    }

    func addEntities(_ ids: [String], toCollection name: String) {
        let valid = ids.filter { game.entities[$0] != nil }
        guard !valid.isEmpty else { return }
        edit("Add to \(name)") { try $0.addEntities(valid, toCollection: name) }
    }

    func removeEntities(_ ids: [String], fromCollection name: String) {
        guard !ids.isEmpty else { return }
        edit("Remove from \(name)") { try $0.removeEntities(ids, fromCollection: name) }
    }

    /// Move entities into `name`, removing them from any other collection (Blender `M`).
    func moveEntities(_ ids: [String], toCollection name: String) {
        let valid = ids.filter { game.entities[$0] != nil }
        guard !valid.isEmpty, game.collections?.contains(where: { $0.name == name }) == true else { return }
        edit("Move to \(name)") { game in
            for existing in game.collections ?? [] where existing.name != name {
                if valid.contains(where: { existing.entities.contains($0) }) {
                    try game.removeEntities(valid, fromCollection: existing.name)
                }
            }
            try game.addEntities(valid, toCollection: name)
        }
    }

    /// Create a new collection and move `ids` into it as a single undo step.
    @discardableResult
    func moveEntities(_ ids: [String], toNewCollection proposed: String) -> String? {
        guard !playing else { return nil }
        let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SceneCollection.validName(trimmed) else {
            message = "Choose a collection name of 1 to \(SceneCollection.maximumNameLength) characters."
            return nil
        }
        guard game.collections?.contains(where: { $0.name == trimmed }) != true else {
            message = "A collection named “\(trimmed)” already exists."
            return nil
        }
        let valid = ids.filter { game.entities[$0] != nil }
        edit("Move to \(trimmed)") { game in
            for existing in game.collections ?? [] {
                if valid.contains(where: { existing.entities.contains($0) }) {
                    try game.removeEntities(valid, fromCollection: existing.name)
                }
            }
            try game.setCollection(SceneCollection(name: trimmed, entities: valid))
        }
        collapsedCollections.remove(trimmed)
        return game.collections?.contains(where: { $0.name == trimmed }) == true ? trimmed : nil
    }

    func toggleEntities(_ ids: [String], inCollection name: String) {
        guard let collection = game.collections?.first(where: { $0.name == name }), !ids.isEmpty else { return }
        let allPresent = ids.allSatisfy { collection.entities.contains($0) }
        if allPresent { removeEntities(ids, fromCollection: name) }
        else { addEntities(ids, toCollection: name) }
    }

    func selectCollectionMembers(_ name: String) {
        guard let collections = game.collections,
              collections.contains(where: { $0.name == name }) else { return }
        let targets = SceneCollection.effectiveEntities(of: name, in: collections)
            .filter { game.entities[$0] != nil }
            .map(Selection.entity)
        guard let first = targets.first else { return }
        setSelection(Set(targets), active: first)
    }
}

/// Collapsible list of color-tagged collections with Solo, Eye, Camera, and Lock controls.
struct CollectionOutliner: View {
    @ObservedObject var editor: Editor
    var query: String = ""
    var showHeader: Bool = true
    @State private var renaming: String?
    @State private var renameText = ""
    @State private var creatingChildUnder: String?
    @State private var targetedCollection: String?
    @State private var targetedMember: String?
    @State private var targetedRoot = false

    var body: some View {
        let groups = OutlineTree.collectionGroups(
            in: editor.game,
            collapsedCollections: editor.collapsedCollections,
            collapsedEntities: editor.collapsed,
            query: query
        )
        VStack(alignment: .leading, spacing: 1) {
            if showHeader {
                HStack(spacing: 6) {
                    Text("Collections").panelHeading()
                    Text("\(editor.sortedCollections.count)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(Ink.muted)
                    if let solo = editor.soloCollection,
                       editor.game.collections?.contains(where: { $0.name == solo }) == true {
                        Button { editor.soloCollection = nil } label: {
                            Text("SOLO")
                                .font(.system(size: 8.5, weight: .bold))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .foregroundStyle(Ink.inset)
                                .background(Ink.gold, in: RoundedRectangle(cornerRadius: 3))
                        }.buttonStyle(.plain).help("Click to exit solo mode")
                    }
                    Spacer(minLength: 0)
                    Button { editor.createCollection(entities: editor.selectedIDs) } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Ink.mint)
                    }.buttonStyle(.plain).help("New collection from selection")
                }.padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 3)
                    .background(targetedRoot ? Ink.mint.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                    .dropDestination(for: String.self) { items, _ in
                        handleCollectionDrop(items, targetCollection: nil)
                    } isTargeted: { targetedRoot = $0 }
            }
            ForEach(groups) { group in
                let collection = group.collection
                let collapsed = editor.collapsedCollections.contains(collection.name)
                let expandable = !collection.entities.isEmpty || group.hasChildren
                collectionRow(collection, depth: group.depth, collapsed: collapsed, expandable: expandable, hasChildren: group.hasChildren)
                let order = group.rows.map { Selection.entity($0.id) }
                ForEach(group.rows) { node in
                    memberRow(node, in: collection, collectionDepth: group.depth, order: order)
                        .id("col:\(collection.name):\(node.id)")
                }
            }
        }
        .sheet(isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            if let target = renaming {
                CollectionNameSheet(title: "Rename Collection", initial: renameText, confirmLabel: "Rename") { next in
                    editor.renameCollection(target, to: next)
                    renaming = nil
                } onCancel: { renaming = nil }
            }
        }
        .sheet(isPresented: Binding(get: { creatingChildUnder != nil }, set: { if !$0 { creatingChildUnder = nil } })) {
            if let parent = creatingChildUnder {
                CollectionNameSheet(title: "New Child Collection", initial: "", confirmLabel: "Create") { next in
                    _ = editor.createCollection(named: next, entities: editor.selectedIDs, parent: parent)
                    creatingChildUnder = nil
                } onCancel: { creatingChildUnder = nil }
            }
        }
    }

    private func handleCollectionDrop(_ items: [String], targetCollection: String?) -> Bool {
        for raw in items {
            if raw.hasPrefix(Editor.collectionDragPrefix) {
                let source = String(raw.dropFirst(Editor.collectionDragPrefix.count))
                if editor.reparentCollection(source, to: targetCollection) { return true }
            } else if let targetCollection, let payload = AssetDragPayload.decode(from: raw) {
                if editor.dropAssetOnCollection(payload, collection: targetCollection) { return true }
            }
        }
        return false
    }

    private func handleMemberDrop(_ items: [String], entityID: String) -> Bool {
        for raw in items {
            if editor.dropMaterial(raw, on: entityID) { return true }
            if let payload = AssetDragPayload.decode(from: raw),
               editor.dropAssetOnEntity(payload, entityID: entityID) { return true }
        }
        return false
    }

    private func collectionRow(_ collection: SceneCollection, depth: Int, collapsed: Bool,
                               expandable: Bool, hasChildren: Bool) -> some View {
        let all = editor.game.collections ?? []
        let isSolo = editor.soloCollection == collection.name
        let inSoloSubtree = editor.soloCollection.map {
            $0 == collection.name || SceneCollection.descendants(of: $0, in: all).contains(collection.name)
        } ?? false
        let hasOtherSolo = editor.soloCollection != nil && !inSoloSubtree
        let effHidden = editor.isCollectionEffectivelyHidden(collection, forRender: false)
        let effRenderHidden = editor.isCollectionEffectivelyHidden(collection, forRender: true)
        let effLocked = editor.isCollectionEffectivelyLocked(collection)
        let dimmed = hasOtherSolo || (!inSoloSubtree && effHidden)
        let folderTint = collection.effectiveColor == .none ? (isSolo ? Ink.gold : Ink.muted) : collection.effectiveColor.tint
        let totalCount = hasChildren ? SceneCollection.effectiveEntities(of: collection.name, in: all).count : collection.entities.count
        let isTargeted = targetedCollection == collection.name
        let countTip = hasChildren
            ? "\(collection.name) (\(collection.entities.count) direct, \(totalCount) total)"
            : "\(collection.name) (\(collection.entities.count))"
        return HStack(spacing: 3) {
            Button {
                if collapsed { editor.collapsedCollections.remove(collection.name) }
                else { editor.collapsedCollections.insert(collection.name) }
            } label: {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Ink.muted.opacity(expandable ? 1 : 0.35))
                    .frame(width: 11, height: 22)
            }.buttonStyle(.plain).disabled(!expandable)

            Button {
                editor.focusViewport()
                editor.selectCollectionMembers(collection.name)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: expandable ? "folder.fill" : "folder")
                        .font(.system(size: 11.5))
                        .foregroundStyle(folderTint)
                        .frame(width: 14)
                    Text(collection.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .fontWeight(isSolo ? .semibold : .medium)
                        .foregroundStyle(isSolo ? Ink.gold : Ink.text)
                    Text("\(totalCount)")
                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Ink.muted)
                        .fixedSize()
                    Spacer(minLength: 2)
                }.opacity(dimmed ? 0.55 : 1).contentShape(Rectangle())
            }.buttonStyle(.plain).help(countTip)
                .contextMenu { collectionContextMenu(collection) }

            HStack(spacing: 1) {
                Button { editor.toggleSoloCollection(collection.name) } label: {
                    Image(systemName: isSolo ? "scope" : "smallcircle.filled.circle")
                        .font(.system(size: 9.5, weight: isSolo ? .bold : .regular))
                        .foregroundStyle(isSolo ? Ink.gold : Ink.muted.opacity(0.45))
                        .frame(width: 16, height: 22)
                }.buttonStyle(.plain).help(isSolo ? "Exit solo" : "Solo collection")

                Button { editor.setCollectionHidden(collection.name, !collection.isHidden) } label: {
                    Image(systemName: collection.isHidden ? "eye.slash" : "eye")
                        .font(.system(size: 9.5))
                        .foregroundStyle(collection.isHidden ? Ink.text : effHidden ? Ink.muted.opacity(0.8) : Ink.muted.opacity(0.5))
                        .frame(width: 16, height: 22)
                }.buttonStyle(.plain).help(collection.isHidden ? "Show in viewport" : effHidden ? "Hidden by parent collection" : "Hide in viewport")

                Button { editor.setCollectionRenderHidden(collection.name, !collection.isRenderHidden) } label: {
                    ZStack {
                        Image(systemName: "camera")
                            .font(.system(size: 9))
                        if collection.isRenderHidden {
                            Rectangle()
                                .frame(width: 12, height: 1.2)
                                .rotationEffect(.degrees(-45))
                        }
                    }
                    .foregroundStyle(collection.isRenderHidden ? Ink.text : effRenderHidden ? Ink.muted.opacity(0.8) : Ink.muted.opacity(0.5))
                    .frame(width: 16, height: 22)
                }.buttonStyle(.plain).help(collection.isRenderHidden ? "Enable in renders" : effRenderHidden ? "Render-hidden by parent collection" : "Disable in renders")

                Button { editor.setCollectionLocked(collection.name, !collection.isLocked) } label: {
                    Image(systemName: (collection.isLocked || effLocked) ? "lock.fill" : "lock.open")
                        .font(.system(size: 9))
                        .foregroundStyle(collection.isLocked ? Ink.gold : effLocked ? Ink.gold.opacity(0.55) : Ink.muted.opacity(0.45))
                        .frame(width: 15, height: 22)
                }.buttonStyle(.plain).help(collection.isLocked ? "Unlock collection" : effLocked ? "Locked by parent collection" : "Lock collection")
            }
        }
        .padding(.leading, CGFloat(4 + min(8, depth) * 12)).padding(.trailing, 4).frame(height: 27)
        .background(isTargeted ? Ink.mint.opacity(0.18) : isSolo ? Ink.gold.opacity(0.14) : Ink.raised.opacity(depth == 0 ? 0.55 : 0.36),
                    in: RoundedRectangle(cornerRadius: 5))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(isTargeted ? Ink.mint : isSolo ? Ink.gold.opacity(0.5) : Color.clear, lineWidth: isTargeted ? 1.5 : 1)
        )
        .draggable(Editor.collectionDragPrefix + collection.name)
        .dropDestination(for: String.self) { items, _ in
            handleCollectionDrop(items, targetCollection: collection.name)
        } isTargeted: { targeted in
            targetedCollection = targeted ? collection.name : (targetedCollection == collection.name ? nil : targetedCollection)
        }
    }

    private func memberRow(_ node: OutlineTree.Node, in collection: SceneCollection,
                           collectionDepth: Int, order: [Selection]) -> some View {
        let target = Selection.entity(node.id)
        let active = editor.selection == target
        let selected = active || editor.picked.contains(target)
        let entityHidden = editor.game.entities[node.id]?.hidden == true
        let effectiveHidden = entityHidden || editor.isHiddenInViewportByCollection(node.id)
        let collectionLocked = editor.game.isLockedByCollection(node.id)
        let locked = editor.isLocked(node.id)
        let wall = editor.game.entities[node.id]?.fracture != nil
        let isField = editor.game.entities[node.id]?.forceField != nil
        let isSmoke = editor.game.entities[node.id]?.smokeVolume != nil
        let isEmitter = editor.game.entities[node.id]?.smokeEmitter != nil
        let isAreaLight = editor.game.entities[node.id]?.areaLight != nil
        let isParticles = editor.game.entities[node.id]?.particles != nil
        let symbol = wall ? "rectangle.split.3x3" : isAreaLight ? "light.panel" : isField ? "hurricane" : isSmoke ? "cloud.fill" : isEmitter ? "flame.fill" : isParticles ? "sparkles" : node.branch ? "square.stack.3d.up" : "cube"
        let rowKey = "col:\(collection.name):\(node.id)"
        let isTargeted = targetedMember == rowKey
        return HStack(spacing: 4) {
            if node.branch {
                Button {
                    if editor.collapsed.contains(node.id) { editor.collapsed.remove(node.id) }
                    else { editor.collapsed.insert(node.id) }
                } label: {
                    Image(systemName: editor.collapsed.contains(node.id) ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold)).frame(width: 10, height: 20)
                }.buttonStyle(.plain)
            } else { Color.clear.frame(width: 10) }

            Button {
                editor.focusViewport()
                let flags = NSEvent.modifierFlags
                if flags.contains(.shift) { editor.selectRange(to: target, in: order, extend: flags.contains(.command)) }
                else { editor.select(target, mode: flags.contains(.command) ? .toggle : .replace) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: 10.5)).frame(width: 14)
                        .foregroundStyle(selected ? Ink.mint : (wall || isAreaLight) ? Ink.gold : node.branch ? Ink.text : Ink.muted)
                    Text(node.id).font(.system(size: 11.5)).lineLimit(1).fontWeight(active ? .semibold : .regular)
                    Spacer(minLength: 0)
                }.opacity(effectiveHidden ? 0.45 : 1).contentShape(Rectangle())
            }.buttonStyle(.plain).help(node.id)
                .contextMenu {
                    Button("Remove from \(collection.name)") {
                        let ids = editor.selectedIDs.contains(node.id) ? editor.selectedIDs : [node.id]
                        editor.removeEntities(ids, fromCollection: collection.name)
                    }
                    Divider()
                    EntityCollectionsSubmenu(editor: editor, entityID: node.id)
                }

            if locked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(collectionLocked ? Ink.gold.opacity(0.85) : Ink.muted)
                    .frame(width: 14, height: 20)
                    .help(collectionLocked ? "Locked by collection" : "Locked")
            }
            if entityHidden {
                Image(systemName: "eye.slash")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Ink.muted)
                    .frame(width: 14, height: 20)
                    .help("Hidden")
            }
        }
        .padding(.leading, CGFloat(14 + min(8, collectionDepth) * 12 + min(5, node.depth) * 12)).padding(.trailing, 6).frame(height: 24)
        .foregroundStyle(selected ? Ink.mint : Ink.text)
        .background(isTargeted ? Ink.mint.opacity(0.22) : active ? Ink.mint.opacity(0.18) : selected ? Ink.mint.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(isTargeted ? Ink.mint : Color.clear, lineWidth: 1.2))
        .dropDestination(for: String.self) { items, _ in
            handleMemberDrop(items, entityID: node.id)
        } isTargeted: { targeted in
            targetedMember = targeted ? rowKey : (targetedMember == rowKey ? nil : targetedMember)
        }
    }

    @ViewBuilder
    private func collectionContextMenu(_ collection: SceneCollection) -> some View {
        let isSolo = editor.soloCollection == collection.name
        let hasAnyMembers = !SceneCollection.effectiveEntities(of: collection.name, in: editor.game.collections ?? []).isEmpty
        Button("Select Members") { editor.selectCollectionMembers(collection.name) }
            .disabled(!hasAnyMembers)
        Button("Add Selection") { editor.addEntities(editor.selectedIDs, toCollection: collection.name) }
            .disabled(editor.selectedIDs.isEmpty)
        Button("Remove Selection") { editor.removeEntities(editor.selectedIDs, fromCollection: collection.name) }
            .disabled(editor.selectedIDs.isEmpty)
        Divider()
        Button("New Child Collection…") { creatingChildUnder = collection.name }
        if collection.parent != nil {
            Button("Move to Root") { _ = editor.reparentCollection(collection.name, to: nil) }
        }
        Button("Rename…") {
            renameText = collection.name
            renaming = collection.name
        }
        Menu("Color") {
            ForEach(SceneCollectionColor.allCases, id: \.self) { tag in
                Button { editor.setCollectionColor(collection.name, tag) } label: {
                    if collection.effectiveColor == tag {
                        Label(tag.label, systemImage: "checkmark")
                    } else {
                        Text(tag.label)
                    }
                }
            }
        }
        Button(isSolo ? "Unsolo" : "Solo") { editor.toggleSoloCollection(collection.name) }
        Divider()
        Button("Delete Collection", role: .destructive) { editor.deleteCollection(collection.name) }
    }
}

/// Entity context menu submenu listing collection memberships with toggle checkmarks.
struct EntityCollectionsSubmenu: View {
    @ObservedObject var editor: Editor
    let entityID: String

    private var targets: [String] {
        editor.selectedIDs.contains(entityID) ? editor.selectedIDs : [entityID]
    }

    var body: some View {
        Menu("Collections") {
            let list = editor.sortedCollections
            let ids = targets
            ForEach(list, id: \.name) { collection in
                let member = ids.allSatisfy { collection.entities.contains($0) }
                Button { editor.toggleEntities(ids, inCollection: collection.name) } label: {
                    if member {
                        Label(collection.name, systemImage: "checkmark")
                    } else {
                        Text(collection.name)
                    }
                }
            }
            if !list.isEmpty { Divider() }
            Button("Move to Collection…") {
                if !editor.selectedIDs.contains(entityID) { editor.choose(.entity(entityID)) }
                editor.showingMoveToCollection = true
            }
            Button("New Collection from Selection…") {
                if !editor.selectedIDs.contains(entityID) { editor.choose(.entity(entityID)) }
                editor.createCollection(entities: editor.selectedIDs)
            }
        }
    }
}

/// Compact sheet opened by `M` or menu to move the current selection into a collection.
struct MoveToCollectionSheet: View {
    @ObservedObject var editor: Editor
    @State private var newName = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Move to Collection")
                .font(.system(size: 13, weight: .semibold))
            Text("Move \(editor.selectedIDs.count) selected object\(editor.selectedIDs.count == 1 ? "" : "s") into a collection.")
                .font(.system(size: 11)).foregroundStyle(Ink.muted)
            let list = editor.sortedCollections
            if !list.isEmpty {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(list, id: \.name) { collection in
                            Button {
                                editor.moveEntities(editor.selectedIDs, toCollection: collection.name)
                                dismiss()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder.fill").foregroundStyle(collection.effectiveColor.tint)
                                    Text(collection.name).foregroundStyle(Ink.text)
                                    Spacer()
                                    Text("\(collection.entities.count)").font(.system(size: 10).monospacedDigit()).foregroundStyle(Ink.muted)
                                }.padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
                                    .background(Ink.raised, in: RoundedRectangle(cornerRadius: 4))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(maxHeight: 160)
            }
            Divider()
            HStack(spacing: 6) {
                TextField("New collection name", text: $newName)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8).frame(height: 26).well()
                    .onSubmit(createAndMove)
                Button("Create & Move", action: createAndMove)
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16).frame(width: 300)
        .background(Ink.surface).foregroundStyle(Ink.text).preferredColorScheme(.dark)
    }

    private func createAndMove() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if editor.moveEntities(editor.selectedIDs, toNewCollection: trimmed) != nil {
            dismiss()
        }
    }
}

private struct CollectionNameSheet: View {
    let title: String
    let confirmLabel: String
    let onConfirm: (String) -> Void
    let onCancel: () -> Void
    @State private var text: String

    init(title: String, initial: String, confirmLabel: String, onConfirm: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.title = title
        self.confirmLabel = confirmLabel
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _text = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold))
            TextField("Collection name", text: $text)
                .textFieldStyle(.plain)
                .padding(.horizontal, 8).frame(height: 26).well()
                .onSubmit(submit)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button(confirmLabel, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16).frame(width: 280)
        .background(Ink.surface).foregroundStyle(Ink.text).preferredColorScheme(.dark)
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onConfirm(trimmed)
    }
}
#endif
