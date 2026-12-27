#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Meridian
import SwiftUI
import UniformTypeIdentifiers

/// One directed connection from a producer node's output to a target node's input port
/// (or to a map slot on the special `#output` node).
struct TextureGraphWire: Hashable, Sendable {
    let source: String
    let target: String
    let port: String
}

/// Complete document, interaction, preview, undo/redo and persistence state for the
/// Meridian Studio Texture Graph node editor.
@MainActor final class TextureGraphEditorState: ObservableObject, Identifiable {
    static let maxUndoStates = 128
    static let minZoom: CGFloat = 0.25
    static let maxZoom: CGFloat = 2.5

    struct Snapshot: Equatable {
        let graph: TextureGraph
        let positions: [String: CGPoint]
        let selection: Set<String>
        let primarySelection: String?
    }

    struct BakeOutput: Sendable {
        let directory: String
        let files: [String: Data]
        let assets: [String: SceneAsset]
        let seams: [String]
        let unused: [String]

        /// A bake owns its map bindings, not the artist's shading or other texture sets.
        func material(named name: String, updating existing: VisualMaterial?, physicalMaterial: String?) -> VisualMaterial {
            let hasORM = assets[name + "/orm"] != nil
            var look = existing ?? VisualMaterial(metallic: hasORM ? 1 : 0, roughness: hasORM ? 1 : 0.7,
                                                   physicalMaterial: physicalMaterial)
            func bind(_ slot: inout String?, _ map: String) {
                let key = name + "/" + map
                if slot == nil || slot == key { slot = assets[key] == nil ? nil : key }
            }
            bind(&look.texture, "color")
            bind(&look.normalMap, "normal")
            bind(&look.orm, "orm")
            bind(&look.height, "height")
            bind(&look.emissionMap, "emission")
            return look
        }
    }

    weak var editor: Editor?
    private weak var paint: OpenPaint?
    private var originalFill: PaintFill.Graph?
    var isPaintFill: Bool { originalFill != nil }

    @Published var name: String
    @Published var graph: TextureGraph
    @Published var positions: [String: CGPoint]
    @Published var selection: Set<String> = []
    @Published var primarySelection: String?
    @Published var selectedWire: TextureGraphWire?
    @Published var pan: CGPoint = .zero
    @Published var zoom: CGFloat = 1.0
    @Published var showThumbnails: Bool = true {
        didSet {
            if oldValue != showThumbnails {
                canvasRevision += 1
                schedulePreview()
            }
        }
    }
    @Published var previewChannel: String = "color"
    @Published var tilePreview: Bool = false
    @Published private(set) var previewImages: [String: CGImage] = [:]
    @Published private(set) var thumbnails: [String: CGImage] = [:]
    @Published private(set) var nodeIsColour: [String: Bool] = [:]
    @Published private(set) var validationError: String?
    @Published private(set) var nodeErrors: [String: String] = [:]
    @Published private(set) var seams: [String] = []
    @Published private(set) var unused: [String] = []
    @Published var statusMessage: String?
    @Published var statusIsError: Bool = false
    @Published private(set) var isDirty: Bool = false
    @Published private(set) var isRenderingPreview: Bool = false
    @Published private(set) var isBaking: Bool = false
    @Published var lastBakeSummary: String?
    @Published var createMaterialOnBake: Bool = true
    @Published private(set) var availableGraphs: [String] = []
    @Published var fileURL: URL?

    @Published var showAddNodeMenu: Bool = false
    @Published var addNodeGraphPosition: CGPoint?
    @Published var addNodeSearch: String = ""
    @Published var canvasRevision: Int = 0
    /// Set whenever a new/loaded/auto-laid-out graph should be framed on next canvas layout.
    var needsFit: Bool = true
    var lastCanvasSize: CGSize = .zero

    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var continuousOrigin: Snapshot?
    private var previewTask: Task<Void, Never>?
    private var bakeTask: Task<Void, Never>?

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    init(editor: Editor? = nil, preset: TextureGraphPreset = .stone) {
        self.editor = editor
        let initial = preset.makeGraph()
        self.name = preset.defaultName
        self.graph = initial
        self.positions = TextureGraphLayout.layout(graph: initial, showThumbnails: true)
        self.primarySelection = initial.nodes.keys.sorted().first
        if let first = primarySelection { self.selection = [first] }
        applyValidation(initial.validate())
        refreshAvailableGraphs()
        ensureValidPreviewChannel()
    }

    init(editor: Editor? = nil, name: String, graph: TextureGraph, positions: [String: CGPoint]? = nil) {
        self.editor = editor
        self.name = name
        self.graph = graph
        if let positions, !positions.isEmpty {
            self.positions = TextureGraphLayout.mergeMissing(graph: graph, existing: positions, showThumbnails: true)
        } else {
            self.positions = TextureGraphLayout.layout(graph: graph, showThumbnails: true)
        }
        applyValidation(graph.validate())
        refreshAvailableGraphs()
        ensureValidPreviewChannel()
    }

    /// Work on a detached copy until Apply. A fill stores only a square render,
    /// nodes, outputs and seed, never a library material or a layout sidecar.
    convenience init?(editor: Editor, paintLayer name: String) {
        guard let open = editor.openPaint, let fill = open.canvas.document.layer(name)?.fill?.graph else { return nil }
        self.init(editor: editor, name: name, graph: fill.textureGraph)
        paint = open
        originalFill = fill
    }

    func applyToFill() throws {
        guard let editor, let paint, let originalFill, editor.openPaint === paint,
              !editor.playing, paint.stroke == nil, var document = editor.paintDocument,
              let layer = document.layer(name), layer.fill?.graph == originalFill,
              editor.readPaintFile(paint.folder + "/paint.json", root: paint.root) == paint.bytes else {
            throw StudioError.message("The fill changed or closed. Reopen the layer before applying this graph.")
        }
        guard graph.width == graph.height, (64...4096).contains(graph.width) else {
            throw StudioError.message("A paint graph needs a square size of 64–4096 pixels.")
        }
        if let error = graph.validate().error { throw StudioError.message(error) }
        var next = originalFill
        next.nodes = graph.nodes
        next.outputs = graph.outputs
        if graph.width != (next.size ?? 512) { next.size = graph.width }
        if graph.seed != (next.seed ?? 1) { next.seed = graph.seed }
        try document.update(name) { $0.fill?.graph = next }
        try editor.commitPaintDocument(document, to: paint, label: "Edit \(name) fill graph")
        self.originalFill = next
        isDirty = false
    }

    deinit {
        previewTask?.cancel()
        bakeTask?.cancel()
    }

    /// Available output preview channels for the active graph in engine order.
    var previewChannels: [String] {
        var list = [String]()
        for map in TextureGraph.outputNames {
            if graph.outputs[map] != nil { list.append(map) }
            else if map == "normal", graph.outputs["height"] != nil { list.append("normal") }
        }
        return list
    }

    /// All currently wired edges whose source node exists.
    var wires: [TextureGraphWire] {
        var list = [TextureGraphWire]()
        for target in graph.nodes.keys.sorted() {
            guard let node = graph.nodes[target] else { continue }
            for port in TextureGraphNodeMetrics.inputPorts(for: target, graph: graph) {
                if let source = TextureGraphCatalog.referenceName(in: node.inputs[port]), graph.nodes[source] != nil {
                    list.append(TextureGraphWire(source: source, target: target, port: port))
                }
            }
        }
        for map in TextureGraph.outputNames {
            if let source = TextureGraphCatalog.referenceName(in: graph.outputs[map]), graph.nodes[source] != nil {
                list.append(TextureGraphWire(source: source, target: TextureGraphLayout.outputNodeID, port: map))
            }
        }
        return list
    }

    /// Name of the referenced node on a wireable input (even if dangling).
    func wireReference(in nodeID: String, port: String) -> String? {
        if nodeID == TextureGraphLayout.outputNodeID {
            return TextureGraphCatalog.referenceName(in: graph.outputs[port])
        }
        guard let node = graph.nodes[nodeID],
              let entry = TextureGraphCatalog.entry(for: node.kind),
              entry.wireableInputs.contains(where: { $0.name == port }) else { return nil }
        return TextureGraphCatalog.referenceName(in: node.inputs[port])
    }

    // MARK: - Selection

    func selectOnly(_ id: String?) {
        selectedWire = nil
        if let id {
            selection = [id]
            primarySelection = id
        } else {
            selection = []
            primarySelection = nil
        }
        canvasRevision += 1
    }

    func toggleSelection(_ id: String) {
        selectedWire = nil
        if selection.contains(id) {
            selection.remove(id)
            if primarySelection == id { primarySelection = selection.sorted().first }
        } else {
            selection.insert(id)
            primarySelection = id
        }
        canvasRevision += 1
    }

    func setSelection(_ ids: Set<String>) {
        selectedWire = nil
        selection = ids
        if let primary = primarySelection, !ids.contains(primary) {
            primarySelection = ids.sorted().first
        } else if primarySelection == nil {
            primarySelection = ids.sorted().first
        }
        canvasRevision += 1
    }

    func selectWire(_ wire: TextureGraphWire?) {
        selectedWire = wire
        if wire != nil {
            selection = []
            primarySelection = nil
        }
        canvasRevision += 1
    }

    // MARK: - Undo / Redo

    private func snapshot() -> Snapshot {
        Snapshot(graph: graph, positions: positions, selection: selection, primarySelection: primarySelection)
    }

    private func recordUndo() {
        guard continuousOrigin == nil else { return }
        undoStack.append(snapshot())
        if undoStack.count > Self.maxUndoStates {
            undoStack.removeFirst(undoStack.count - Self.maxUndoStates)
        }
        redoStack.removeAll()
        objectWillChange.send()
    }

    func beginContinuousEdit() {
        guard continuousOrigin == nil else { return }
        continuousOrigin = snapshot()
    }

    func endContinuousEdit() {
        guard let origin = continuousOrigin else { return }
        continuousOrigin = nil
        if origin.graph != graph || origin.positions != positions {
            undoStack.append(origin)
            if undoStack.count > Self.maxUndoStates {
                undoStack.removeFirst(undoStack.count - Self.maxUndoStates)
            }
            redoStack.removeAll()
            isDirty = true
            objectWillChange.send()
        }
    }

    func undo() {
        endContinuousEdit()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(snapshot())
        restore(previous)
    }

    func redo() {
        endContinuousEdit()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot())
        restore(next)
    }

    private func restore(_ snap: Snapshot) {
        graph = snap.graph
        positions = snap.positions
        selection = snap.selection
        primarySelection = snap.primarySelection
        selectedWire = nil
        isDirty = true
        clearStatus()
        applyValidation(graph.validate())
        ensureValidPreviewChannel()
        canvasRevision += 1
        schedulePreview()
    }

    // MARK: - Graph Mutations

    func uniqueNodeName(base: String) -> String {
        let cleaned = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = (cleaned.isEmpty || cleaned.hasPrefix("#")) ? "node" : String(cleaned.prefix(56))
        if graph.nodes[stem] == nil { return stem }
        var index = 2
        while graph.nodes["\(stem)\(index)"] != nil { index += 1 }
        return "\(stem)\(index)"
    }

    @discardableResult
    func addNode(kind: String, at graphPoint: CGPoint? = nil) -> String {
        recordUndo()
        let nodeName = uniqueNodeName(base: kind)
        graph.nodes[nodeName] = TextureGraphCatalog.makeDefaultNode(kind: kind)
        if let point = graphPoint {
            let size = TextureGraphNodeMetrics.size(for: nodeName, graph: graph, showThumbnails: showThumbnails)
            positions[nodeName] = CGPoint(x: (point.x - size.width * 0.5).rounded(), y: (point.y - 24).rounded())
        } else {
            let size = TextureGraphNodeMetrics.size(for: nodeName, graph: graph, showThumbnails: showThumbnails)
            let center: CGPoint
            if lastCanvasSize.width > 10, lastCanvasSize.height > 10 {
                center = CGPoint(x: (lastCanvasSize.width * 0.5 - pan.x) / zoom - size.width * 0.5,
                                 y: (lastCanvasSize.height * 0.5 - pan.y) / zoom - size.height * 0.5)
            } else {
                center = CGPoint(x: 120, y: 0)
            }
            var candidate = CGPoint(x: center.x.rounded(), y: center.y.rounded())
            while positions.values.contains(where: { hypot($0.x - candidate.x, $0.y - candidate.y) < 20 }) {
                candidate.x += 28
                candidate.y += 28
            }
            positions[nodeName] = candidate
        }
        selection = [nodeName]
        primarySelection = nodeName
        selectedWire = nil
        showAddNodeMenu = false
        addNodeSearch = ""
        addNodeGraphPosition = nil
        didMutateGraph()
        return nodeName
    }

    func deleteSelection() {
        if let wire = selectedWire {
            selectedWire = nil
            disconnect(node: wire.target, port: wire.port)
            return
        }
        let targets = selection.filter { $0 != TextureGraphLayout.outputNodeID && graph.nodes[$0] != nil }
        guard !targets.isEmpty else { return }
        deleteNodes(targets)
    }

    func deleteNodes(_ targets: Set<String>) {
        let removed = targets.filter { $0 != TextureGraphLayout.outputNodeID && graph.nodes[$0] != nil }
        guard !removed.isEmpty else { return }
        recordUndo()
        for id in removed {
            graph.nodes.removeValue(forKey: id)
            positions.removeValue(forKey: id)
            thumbnails.removeValue(forKey: id)
            nodeIsColour.removeValue(forKey: id)
        }
        for id in graph.nodes.keys {
            guard var node = graph.nodes[id], let entry = TextureGraphCatalog.entry(for: node.kind) else { continue }
            var changed = false
            for port in entry.wireableInputs {
                if let ref = TextureGraphCatalog.referenceName(in: node.inputs[port.name]), removed.contains(ref) {
                    if let fallback = TextureGraphCatalog.disconnectedValue(for: port) {
                        node.inputs[port.name] = fallback
                    } else {
                        node.inputs.removeValue(forKey: port.name)
                    }
                    changed = true
                }
            }
            if changed { graph.nodes[id] = node }
        }
        for map in Array(graph.outputs.keys) {
            if let ref = TextureGraphCatalog.referenceName(in: graph.outputs[map]), removed.contains(ref) {
                graph.outputs.removeValue(forKey: map)
            }
        }
        selection.subtract(removed)
        if let primary = primarySelection, removed.contains(primary) {
            primarySelection = selection.sorted().first
        }
        selectedWire = nil
        didMutateGraph()
    }

    @discardableResult
    func duplicateSelection() -> [String] {
        let sources = selection.filter { $0 != TextureGraphLayout.outputNodeID && graph.nodes[$0] != nil }.sorted()
        guard !sources.isEmpty else { return [] }
        recordUndo()
        var created = [String]()
        var mapping = [String: String]()
        for src in sources {
            let copy = uniqueNodeName(base: src)
            mapping[src] = copy
            graph.nodes[copy] = graph.nodes[src]
            let origin = positions[src] ?? .zero
            positions[copy] = CGPoint(x: origin.x + 34, y: origin.y + 34)
            created.append(copy)
        }
        // Preserve internal links between duplicated nodes when duplicating a group.
        for copy in created {
            guard var node = graph.nodes[copy], let entry = TextureGraphCatalog.entry(for: node.kind) else { continue }
            var changed = false
            for port in entry.wireableInputs {
                if let ref = TextureGraphCatalog.referenceName(in: node.inputs[port.name]), let mapped = mapping[ref] {
                    node.inputs[port.name] = .text(mapped)
                    changed = true
                }
            }
            if changed { graph.nodes[copy] = node }
        }
        selection = Set(created)
        primarySelection = created.first
        selectedWire = nil
        didMutateGraph()
        return created
    }

    @discardableResult
    func renameNode(_ old: String, to proposed: String) -> Bool {
        guard old != TextureGraphLayout.outputNodeID, let node = graph.nodes[old] else { return false }
        let new = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        if new == old { return false }
        guard !new.isEmpty, !new.hasPrefix("#"), new.utf8.count <= 64 else {
            setStatus("Node names must be 1–64 characters and cannot start with #.", error: true)
            return false
        }
        guard graph.nodes[new] == nil else {
            setStatus("A node named “\(new)” already exists.", error: true)
            return false
        }
        recordUndo()
        graph.nodes.removeValue(forKey: old)
        graph.nodes[new] = node
        if let pos = positions.removeValue(forKey: old) { positions[new] = pos }
        if let thumb = thumbnails.removeValue(forKey: old) { thumbnails[new] = thumb }
        if let colour = nodeIsColour.removeValue(forKey: old) { nodeIsColour[new] = colour }
        for id in graph.nodes.keys {
            guard var other = graph.nodes[id], let entry = TextureGraphCatalog.entry(for: other.kind) else { continue }
            var changed = false
            for port in entry.wireableInputs {
                if case .text(old)? = other.inputs[port.name] {
                    other.inputs[port.name] = .text(new)
                    changed = true
                }
            }
            if changed { graph.nodes[id] = other }
        }
        for (map, value) in graph.outputs {
            if case .text(old) = value { graph.outputs[map] = .text(new) }
        }
        if selection.remove(old) != nil { selection.insert(new) }
        if primarySelection == old { primarySelection = new }
        if let wire = selectedWire {
            selectedWire = TextureGraphWire(source: wire.source == old ? new : wire.source,
                                            target: wire.target == old ? new : wire.target,
                                            port: wire.port)
        }
        didMutateGraph()
        return true
    }

    /// Returns `nil` when the wire is valid, or an inline rejection message otherwise.
    func canConnect(from source: String, toNode target: String, port: String) -> String? {
        guard source != TextureGraphLayout.outputNodeID, graph.nodes[source] != nil else {
            return "Source node “\(source)” does not exist."
        }
        if source == target {
            return "Cannot connect “\(source)” to itself."
        }
        if target == TextureGraphLayout.outputNodeID {
            guard TextureGraph.outputNames.contains(port) else {
                return "Unknown output map “\(port)”."
            }
            return nil
        }
        guard let node = graph.nodes[target],
              let entry = TextureGraphCatalog.entry(for: node.kind),
              entry.wireableInputs.contains(where: { $0.name == port }) else {
            return "“\(target).\(port)” does not accept a wire."
        }
        // Adding edge source -> target creates a cycle iff source already depends on target.
        var stack = [source]
        var visited = Set<String>()
        while let current = stack.popLast() {
            if current == target {
                return "Cannot connect “\(source)” → “\(target).\(port)”: would create a cycle."
            }
            guard visited.insert(current).inserted else { continue }
            for producer in TextureGraphLayout.producers(of: current, in: graph) {
                stack.append(producer)
            }
        }
        return nil
    }

    @discardableResult
    func connect(from source: String, toNode target: String, port: String) -> Bool {
        if let reason = canConnect(from: source, toNode: target, port: port) {
            setStatus(reason, error: true)
            return false
        }
        if wireReference(in: target, port: port) == source { return true }
        recordUndo()
        if target == TextureGraphLayout.outputNodeID {
            graph.outputs[port] = .text(source)
            if previewChannels.contains(port) { previewChannel = port }
        } else {
            graph.nodes[target]?.inputs[port] = .text(source)
        }
        selectedWire = nil
        didMutateGraph()
        return true
    }

    func disconnect(node target: String, port: String) {
        if target == TextureGraphLayout.outputNodeID {
            guard graph.outputs[port] != nil else { return }
            recordUndo()
            graph.outputs.removeValue(forKey: port)
            if var exr = graph.exr, let i = exr.firstIndex(of: port) {
                exr.remove(at: i)
                graph.exr = exr.isEmpty ? nil : exr
            }
            didMutateGraph()
            return
        }
        guard var node = graph.nodes[target],
              let entry = TextureGraphCatalog.entry(for: node.kind),
              let spec = entry.spec.inputs.first(where: { $0.name == port }),
              TextureGraphCatalog.referenceName(in: node.inputs[port]) != nil else { return }
        recordUndo()
        if let fallback = TextureGraphCatalog.disconnectedValue(for: spec) {
            node.inputs[port] = fallback
        } else {
            node.inputs.removeValue(forKey: port)
        }
        graph.nodes[target] = node
        didMutateGraph()
    }

    func disconnectAll(node nodeID: String) {
        guard graph.nodes[nodeID] != nil else { return }
        let affected = wires.filter { $0.source == nodeID || $0.target == nodeID }
        guard !affected.isEmpty else { return }
        recordUndo()
        for wire in affected {
            if wire.target == TextureGraphLayout.outputNodeID {
                graph.outputs.removeValue(forKey: wire.port)
            } else if var node = graph.nodes[wire.target],
                      let entry = TextureGraphCatalog.entry(for: node.kind),
                      let spec = entry.spec.inputs.first(where: { $0.name == wire.port }) {
                if let fallback = TextureGraphCatalog.disconnectedValue(for: spec) {
                    node.inputs[wire.port] = fallback
                } else {
                    node.inputs.removeValue(forKey: wire.port)
                }
                graph.nodes[wire.target] = node
            }
        }
        didMutateGraph()
    }

    func setInput(_ value: TextureValue?, on nodeID: String, port: String, recordUndo shouldRecord: Bool = true) {
        guard var node = graph.nodes[nodeID] else { return }
        if node.inputs[port] == value { return }
        if shouldRecord { recordUndo() }
        if let value { node.inputs[port] = value } else { node.inputs.removeValue(forKey: port) }
        graph.nodes[nodeID] = node
        didMutateGraph()
    }

    func setOutput(_ value: TextureValue?, for map: String, recordUndo shouldRecord: Bool = true) {
        guard TextureGraph.outputNames.contains(map) else { return }
        if graph.outputs[map] == value { return }
        if shouldRecord { recordUndo() }
        if let value {
            graph.outputs[map] = value
        } else {
            graph.outputs.removeValue(forKey: map)
            if var exr = graph.exr, let i = exr.firstIndex(of: map) {
                exr.remove(at: i)
                graph.exr = exr.isEmpty ? nil : exr
            }
        }
        didMutateGraph()
    }

    func updateGraphSettings(recordUndo shouldRecord: Bool = true, _ mutate: (inout TextureGraph) -> Void) {
        var copy = graph
        mutate(&copy)
        if copy == graph { return }
        if shouldRecord { recordUndo() }
        graph = copy
        didMutateGraph()
    }

    func moveNodes(_ ids: Set<String>, by delta: CGSize, from origins: [String: CGPoint]) {
        for id in ids {
            guard let start = origins[id] else { continue }
            positions[id] = CGPoint(x: (start.x + delta.width).rounded(), y: (start.y + delta.height).rounded())
        }
        canvasRevision += 1
    }

    func autoLayout() {
        recordUndo()
        positions = TextureGraphLayout.layout(graph: graph, showThumbnails: showThumbnails)
        needsFit = true
        if lastCanvasSize.width > 10, lastCanvasSize.height > 10 {
            fitView(in: lastCanvasSize)
        }
        isDirty = true
        canvasRevision += 1
    }

    func fitView(in size: CGSize, padding: CGFloat = 44) {
        guard size.width > 20, size.height > 20 else { return }
        let content = TextureGraphLayout.bounds(of: positions, graph: graph, showThumbnails: showThumbnails)
        let usableW = max(1, size.width - padding * 2)
        let usableH = max(1, size.height - padding * 2)
        let scale = min(max(min(usableW / max(1, content.width), usableH / max(1, content.height)), Self.minZoom), 1.35)
        zoom = scale
        pan = CGPoint(x: size.width * 0.5 - content.midX * scale, y: size.height * 0.5 - content.midY * scale)
        needsFit = false
        canvasRevision += 1
    }

    func setZoom(_ next: CGFloat, around screenPoint: CGPoint) {
        let clamped = min(max(next, Self.minZoom), Self.maxZoom)
        guard abs(clamped - zoom) > 1e-4 else { return }
        let graphPoint = CGPoint(x: (screenPoint.x - pan.x) / zoom, y: (screenPoint.y - pan.y) / zoom)
        zoom = clamped
        pan = CGPoint(x: screenPoint.x - graphPoint.x * clamped, y: screenPoint.y - graphPoint.y * clamped)
        canvasRevision += 1
    }

    func openAddNodeMenu(at graphPoint: CGPoint? = nil) {
        addNodeGraphPosition = graphPoint
        addNodeSearch = ""
        showAddNodeMenu = true
    }

    func setStatus(_ message: String, error: Bool = false) {
        statusMessage = message
        statusIsError = error
    }

    func clearStatus() {
        statusMessage = nil
        statusIsError = false
    }

    private func didMutateGraph() {
        isDirty = true
        clearStatus()
        applyValidation(graph.validate())
        ensureValidPreviewChannel()
        canvasRevision += 1
        schedulePreview()
    }

    private func ensureValidPreviewChannel() {
        let channels = previewChannels
        if !channels.contains(previewChannel) {
            previewChannel = channels.first ?? "color"
        }
    }

    // MARK: - Validation & Async Preview

    private func applyValidation(_ validation: TextureGraphValidation) {
        validationError = validation.error
        seams = validation.seams
        unused = validation.unused
        nodeIsColour = validation.nodeIsColour
        nodeErrors = Self.extractNodeErrors(from: validation.error, graph: graph)
    }

    static func extractNodeErrors(from message: String?, graph: TextureGraph) -> [String: String] {
        var result = [String: String]()
        if let message {
            // Engine format: `node "<name>" ...`
            if let range = message.range(of: "node \""),
               let end = message[range.upperBound...].firstIndex(of: "\"") {
                let name = String(message[range.upperBound..<end])
                if graph.nodes[name] != nil { result[name] = message }
            }
            // Engine cycle format: `nodes form a cycle: a → b → a. ...`
            if let range = message.range(of: "cycle: ") {
                let tail = message[range.upperBound...]
                let list = tail.split(separator: ".").first ?? tail
                for part in list.components(separatedBy: " → ") {
                    let name = part.trimmingCharacters(in: .whitespaces)
                    if graph.nodes[name] != nil { result[name] = message }
                }
            }
            if message.hasPrefix("outputs.") {
                result[TextureGraphLayout.outputNodeID] = message
            }
        }
        return result
    }

    func schedulePreview(immediate: Bool = false) {
        previewTask?.cancel()
        let snapshotGraph = graph
        let thumbSize = showThumbnails ? 64 : 0
        isRenderingPreview = true
        previewTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(60))
            }
            guard !Task.isCancelled else { return }
            let rendered = await Task.detached(priority: .userInitiated) {
                Self.buildPreviewImages(graph: snapshotGraph, previewSize: 256, thumbnailSize: thumbSize)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.applyRenderedPreview(rendered)
        }
    }

    /// Synchronously-awaited preview refresh (used on load and in deterministic tests).
    func refreshPreviewNow(previewSize: Int = 256) async {
        previewTask?.cancel()
        let snapshotGraph = graph
        let thumbSize = showThumbnails ? 64 : 0
        isRenderingPreview = true
        let rendered = await Task.detached(priority: .userInitiated) {
            Self.buildPreviewImages(graph: snapshotGraph, previewSize: previewSize, thumbnailSize: thumbSize)
        }.value
        applyRenderedPreview(rendered)
    }

    private struct RenderedPreview: Sendable {
        let outputs: [String: CGImage]
        let thumbnails: [String: CGImage]
        let validation: TextureGraphValidation
    }

    private func applyRenderedPreview(_ rendered: RenderedPreview) {
        applyValidation(rendered.validation)
        if rendered.validation.error == nil {
            previewImages = rendered.outputs
        }
        for (name, image) in rendered.thumbnails {
            thumbnails[name] = image
        }
        for key in Array(thumbnails.keys) where graph.nodes[key] == nil {
            thumbnails.removeValue(forKey: key)
        }
        ensureValidPreviewChannel()
        isRenderingPreview = false
        canvasRevision += 1
    }

    nonisolated private static func buildPreviewImages(graph: TextureGraph, previewSize: Int, thumbnailSize: Int) -> RenderedPreview {
        let result = graph.renderPreview(size: previewSize, thumbnailSize: thumbnailSize)
        let outputs = result.outputs.compactMapValues(Self.makeCGImage)
        let thumbs = result.thumbnails.compactMapValues(Self.makeCGImage)
        return RenderedPreview(outputs: outputs, thumbnails: thumbs, validation: result.validation)
    }

    nonisolated static func makeCGImage(_ image: TexturePreviewImage) -> CGImage? {
        let bytesPerRow = image.width * 4
        guard image.rgba.count == bytesPerRow * image.height,
              let provider = CGDataProvider(data: Data(image.rgba) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
        return CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: space, bitmapInfo: bitmapInfo,
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: - Persistence & Bake Parity

    nonisolated static func encodeGraph(_ graph: TextureGraph) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(graph)
    }

    nonisolated static func decodeGraph(_ data: Data) throws -> TextureGraph {
        try JSONDecoder().decode(TextureGraph.self, from: data)
    }

    nonisolated static func texturesBase(for root: URL) -> String {
        (try? GameProject(opening: root)).flatMap { try? $0.manifest.expand("@textures") } ?? "Textures"
    }

    nonisolated static func layoutSidecarURL(for graphURL: URL) -> URL {
        let dir = graphURL.deletingLastPathComponent()
        let stem = graphURL.deletingPathExtension().lastPathComponent
        return dir.appendingPathComponent(stem + ".layout.json")
    }

    nonisolated static func validGraphName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 128 && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\")
    }

    nonisolated static func listGraphs(in root: URL) -> [String] {
        let base = texturesBase(for: root)
        guard let folder = try? SceneAsset.resolve(base, root: root),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        var found = [String]()
        for entry in entries {
            let candidate = folder.appendingPathComponent(entry).appendingPathComponent("material.json")
            if let data = try? Data(contentsOf: candidate, options: .mappedIfSafe),
               (try? decodeGraph(data)) != nil {
                found.append(entry)
            }
        }
        return found.sorted()
    }

    @discardableResult
    nonisolated static func save(graph: TextureGraph, positions: [String: CGPoint]?, named name: String, in root: URL) throws -> URL {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validGraphName(trimmed) else {
            throw StudioError.message("Choose a texture graph name without slashes (1–128 characters).")
        }
        let directory = texturesBase(for: root) + "/" + trimmed
        let url = try SceneAsset.resolve(directory + "/material.json", root: root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encodeGraph(graph).write(to: url, options: .atomic)
        if let positions, !positions.isEmpty {
            let sidecar = layoutSidecarURL(for: url)
            try TextureGraphLayout.encode(positions).write(to: sidecar, options: .atomic)
        }
        return url
    }

    nonisolated static func load(named name: String, in root: URL) throws -> (graph: TextureGraph, positions: [String: CGPoint]?, url: URL) {
        let directory = texturesBase(for: root) + "/" + name
        let url = try SceneAsset.resolve(directory + "/material.json", root: root)
        return try load(from: url)
    }

    nonisolated static func load(from url: URL) throws -> (graph: TextureGraph, positions: [String: CGPoint]?, url: URL) {
        let data = try Data(contentsOf: url)
        let graph = try decodeGraph(data)
        let sidecar = layoutSidecarURL(for: url)
        let positions = (try? Data(contentsOf: sidecar)).flatMap(TextureGraphLayout.decode)
        return (graph, positions, url)
    }

    /// Build the exact file set and `SceneAsset` entries that `TextureGraphCommands.generateTexture` writes.
    nonisolated static func prepareBake(graph: TextureGraph, name: String, directory: String,
                                        rendered: TextureGraph.Maps) throws -> BakeOutput {
        var files = [directory + "/material.json": try encodeGraph(graph)]
        for (map, data) in rendered.files {
            files[directory + "/" + (map.hasSuffix(".exr") ? map : map + ".png")] = data
        }
        let floats = Set(graph.exr ?? [])
        var assets = [String: SceneAsset]()
        let logicalMaps = rendered.files.keys.filter { !$0.hasSuffix(".exr") }.sorted()
        for map in logicalMaps {
            guard let kind = TextureGraph.assetKinds[map] else { continue }
            let key = name + "/" + map
            let path = directory + "/" + map + (floats.contains(map) ? ".exr" : ".png")
            assets[key] = SceneAsset(kind: kind, path: path,
                                     surface: map == "color" ? graph.surface : nil,
                                     physicalMaterial: map == "color" ? graph.physicalMaterial : nil)
        }
        return BakeOutput(directory: directory, files: files, assets: assets, seams: rendered.seams, unused: rendered.unused)
    }

    /// Render, write and register all maps of `graph` into `editor.game` in one undoable edit,
    /// matching `TextureGraphCommands.generateTexture` byte-for-byte.
    @discardableResult
    static func bake(graph: TextureGraph, named name: String, into editor: Editor,
                     positions: [String: CGPoint]? = nil,
                     createMaterial: Bool = false, threads: Int? = nil) throws -> BakeOutput {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validGraphName(trimmed) else {
            throw StudioError.message("Choose a texture graph name without slashes (1–128 characters).")
        }
        let directory = texturesBase(for: editor.root) + "/" + trimmed
        try validateBakePaths(graph: graph, name: trimmed, directory: directory, game: editor.game, root: editor.root)
        let rendered = try graph.render(threads: threads)
        let output = try prepareBake(graph: graph, name: trimmed, directory: directory, rendered: rendered)
        try publishBake(output, graph: graph, name: trimmed, positions: positions, into: editor, createMaterial: createMaterial)
        return output
    }

    private static func validateBakePaths(graph: TextureGraph, name: String, directory: String, game: Game, root: URL) throws {
        func checkPath(_ path: String, for key: String?) throws {
            _ = try SceneAsset.resolve(path, root: root)
            if let owner = game.meridianAssets.first(where: {
                $0.key != key && $0.value.path.caseInsensitiveCompare(path) == .orderedSame
            }) {
                throw StudioError.message("\(path) is already registered as \(owner.key).")
            }
        }
        func checkKey(_ key: String, kind: String) throws {
            guard !key.isEmpty, key != "cube", key != "sphere", game.shapes[key] == nil,
                  game.meridianAssets[key].map({ $0.kind == kind }) ?? true else {
                throw StudioError.message("\(key) is already used by another asset type.")
            }
        }
        let maps = try graph.maps()
        let paint = try SceneAsset.resolve(directory + "/paint.json", root: root)
        guard !FileManager.default.fileExists(atPath: paint.path) else {
            throw StudioError.message("Choose another graph name. \(name) holds editable paint layers.")
        }
        try checkPath(directory + "/material.json", for: nil)
        let floats = Set(graph.exr ?? [])
        for map in maps {
            guard let kind = TextureGraph.assetKinds[map] else { continue }
            let key = name + "/" + map
            let path = directory + "/" + map + (floats.contains(map) ? ".exr" : ".png")
            if let asset = game.meridianAssets[key],
               ![directory + "/" + map + ".png", directory + "/" + map + ".exr"].contains(asset.path) {
                throw StudioError.message("\(key) already uses \(asset.path). Choose another graph name.")
            }
            try checkKey(key, kind: kind)
            try checkPath(path, for: key)
            if floats.contains(map) { try checkPath(directory + "/" + map + ".png", for: key) }
        }
    }

    private static func publishBake(_ output: BakeOutput, graph: TextureGraph, name: String,
                                    positions: [String: CGPoint]?, into editor: Editor, createMaterial: Bool) throws {
        let root = editor.root
        guard !editor.playing else { throw StudioError.message("Stop playback before baking maps.") }
        try validateBakePaths(graph: graph, name: name, directory: output.directory, game: editor.game, root: root)
        var files = output.files
        if let positions, !positions.isEmpty {
            files[output.directory + "/material.layout.json"] = try TextureGraphLayout.encode(positions)
        }
        let changes = try TextureBakeFiles(files, root: root)
        editor.finishGesture()
        let before = try editor.checkpoint()
        let game = editor.game
        do {
            try changes.apply(at: root, .publish) {
                for (key, asset) in output.assets.sorted(by: { $0.key < $1.key }) {
                    try game.register(asset, as: key, assetRoot: root)
                }
                if createMaterial && VisualMaterial.validName(name) && VisualMaterial.presets[name] == nil {
                    let look = output.material(named: name, updating: game.visualMaterials[name],
                                               physicalMaterial: graph.physicalMaterial)
                    try game.setVisualMaterial(look, named: name)
                }
            }
        } catch {
            try editor.restore(before, reloadFiles: true)
            throw error
        }
        if changes.isEmpty, try game.save() == before.data { return }
        editor.record("Bake texture graph \(name)", .bake(before, changes), before: before.state)
    }

    func refreshAvailableGraphs() {
        guard let editor else { availableGraphs = []; return }
        availableGraphs = Self.listGraphs(in: editor.root)
    }

    func newGraph(preset: TextureGraphPreset, named customName: String? = nil) {
        undoStack.removeAll()
        redoStack.removeAll()
        continuousOrigin = nil
        name = customName ?? preset.defaultName
        graph = preset.makeGraph()
        positions = TextureGraphLayout.layout(graph: graph, showThumbnails: showThumbnails)
        primarySelection = graph.nodes.keys.sorted().first
        selection = primarySelection.map { [$0] } ?? []
        selectedWire = nil
        fileURL = nil
        isDirty = false
        lastBakeSummary = nil
        clearStatus()
        previewImages = [:]
        thumbnails = [:]
        needsFit = true
        if lastCanvasSize.width > 10, lastCanvasSize.height > 10 { fitView(in: lastCanvasSize) }
        applyValidation(graph.validate())
        ensureValidPreviewChannel()
        canvasRevision += 1
        schedulePreview(immediate: true)
    }

    func openGraph(named graphName: String) {
        guard let editor else { return }
        do {
            let loaded = try Self.load(named: graphName, in: editor.root)
            installLoaded(name: graphName, graph: loaded.graph, positions: loaded.positions, url: loaded.url)
            setStatus("Opened \(graphName)")
        } catch {
            setStatus(error.localizedDescription, error: true)
        }
    }

    func openGraphPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Texture Graph"
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let editor, let base = try? SceneAsset.resolve(Self.texturesBase(for: editor.root), root: editor.root),
           FileManager.default.fileExists(atPath: base.path) {
            panel.directoryURL = base
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let loaded = try Self.load(from: url)
            let inferredName: String
            if url.lastPathComponent == "material.json" {
                inferredName = url.deletingLastPathComponent().lastPathComponent
            } else {
                inferredName = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ".graph", with: "")
            }
            installLoaded(name: inferredName, graph: loaded.graph, positions: loaded.positions, url: url)
            setStatus("Opened \(url.lastPathComponent)")
        } catch {
            setStatus("Could not decode texture graph: \(error.localizedDescription)", error: true)
        }
    }

    private func installLoaded(name: String, graph: TextureGraph, positions: [String: CGPoint]?, url: URL) {
        undoStack.removeAll()
        redoStack.removeAll()
        continuousOrigin = nil
        self.name = name
        self.graph = graph
        if let positions, !positions.isEmpty {
            self.positions = TextureGraphLayout.mergeMissing(graph: graph, existing: positions, showThumbnails: showThumbnails)
        } else {
            self.positions = TextureGraphLayout.layout(graph: graph, showThumbnails: showThumbnails)
        }
        selection = []
        primarySelection = nil
        selectedWire = nil
        fileURL = url
        isDirty = false
        lastBakeSummary = nil
        previewImages = [:]
        thumbnails = [:]
        needsFit = true
        if lastCanvasSize.width > 10, lastCanvasSize.height > 10 { fitView(in: lastCanvasSize) }
        applyValidation(graph.validate())
        ensureValidPreviewChannel()
        refreshAvailableGraphs()
        canvasRevision += 1
        schedulePreview(immediate: true)
    }

    func saveGraph() {
        if isPaintFill {
            do { try applyToFill(); setStatus("Applied to \(name)") }
            catch { setStatus(error.localizedDescription, error: true) }
            return
        }
        guard let editor else {
            setStatus("No active Studio project to save into.", error: true)
            return
        }
        do {
            let url = try Self.save(graph: graph, positions: positions, named: name, in: editor.root)
            fileURL = url
            isDirty = false
            refreshAvailableGraphs()
            setStatus("Saved \(Self.texturesBase(for: editor.root))/\(name)/material.json")
        } catch {
            setStatus(error.localizedDescription, error: true)
        }
    }

    func bakeMaps() {
        guard !isPaintFill else { return }
        guard let editor else {
            setStatus("No active Studio project to bake into.", error: true)
            return
        }
        guard !editor.playing else {
            setStatus("Stop simulation before baking maps.", error: true)
            return
        }
        guard !isBaking else { return }
        if let error = validationError {
            setStatus(error, error: true)
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validGraphName(trimmed) else {
            setStatus("Choose a valid texture graph name first.", error: true)
            return
        }
        let directory = Self.texturesBase(for: editor.root) + "/" + trimmed
        do {
            try Self.validateBakePaths(graph: graph, name: trimmed, directory: directory, game: editor.game, root: editor.root)
        } catch {
            setStatus(error.localizedDescription, error: true)
            return
        }
        let destinationRoot = editor.root, destinationGame = editor.game
        let snapshotGraph = graph
        let snapshotPositions = positions
        let makeMaterial = createMaterialOnBake
        isBaking = true
        clearStatus()
        bakeTask?.cancel()
        bakeTask = Task { [weak self] in
            let outcome: Result<BakeOutput, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let rendered = try snapshotGraph.render()
                    return .success(try Self.prepareBake(graph: snapshotGraph, name: trimmed, directory: directory, rendered: rendered))
                } catch {
                    return .failure(error)
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.isBaking = false
            guard editor.game === destinationGame, editor.root == destinationRoot else {
                self.setStatus("The active project changed. Bake again in the current project.", error: true)
                return
            }
            switch outcome {
            case .success(let output):
                do {
                    try Self.publishBake(output, graph: snapshotGraph, name: trimmed, positions: snapshotPositions,
                                         into: editor, createMaterial: makeMaterial)
                    self.isDirty = false
                    self.fileURL = try? SceneAsset.resolve(directory + "/material.json", root: editor.root)
                    self.refreshAvailableGraphs()
                    let mapCount = output.assets.count
                    let summary = "Baked \(mapCount) map\(mapCount == 1 ? "" : "s") (\(snapshotGraph.width)×\(snapshotGraph.height)) to \(directory)"
                    self.lastBakeSummary = summary
                    self.setStatus(summary)
                } catch {
                    self.setStatus(error.localizedDescription, error: true)
                }
            case .failure(let error):
                self.setStatus(error.localizedDescription, error: true)
            }
        }
    }
}
#endif
