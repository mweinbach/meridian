#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import UniformTypeIdentifiers

/// Edit a value copy and commit one valid graph per history step. Invalid
/// connections, including back edges, never get written into the document.
extension CompositorOperations {
    static func setGraph(_ graph: CompositeGraph?, scope: GradeScope, in editor: Editor, label: String) {
        mutate(for: scope, in: editor, label: label) { $0.graph = graph }
    }
}

struct CompositeGraphEditor: View {
    @ObservedObject var editor: Editor
    let graph: CompositeGraph
    @Binding var selection: String?
    @Binding var previewFrame: Int?

    private var selected: CompositeNode? {
        graph.nodes.first { $0.id == selection } ?? graph.nodes.first { $0.id == graph.output }
    }

    var body: some View {
        GroupPanel("Nodes", "point.3.connected.trianglepath.dotted") {
            HStack {
                Picker("Output", selection: Binding(get: { graph.output }, set: { id in
                    edit("Set composite output") { $0.output = id }
                    selection = id
                })) {
                    ForEach(graph.nodes) { node in Text(node.id).tag(node.id) }
                }
                addMenu
            }
            nodeMap
            if let previewFrame {
                HStack {
                    Text("Grade preview · frame \(previewFrame)")
                    Spacer()
                    Button("Follow playhead") { self.previewFrame = nil }
                }.controlSize(.small)
            }
            if let selected {
                inspector(selected)
            }
            Button("Return to layers only") {
                CompositorOperations.setGraph(nil, scope: editor.gradeScope, in: editor, label: "Remove composite graph")
                selection = nil
            }.controlSize(.small).help("Remove the nodes and keep the original stack. Undo restores the graph.")
        }
    }

    private var addMenu: some View {
        Menu("Add") {
            ForEach(CompositeNode.Kind.allCases, id: \.self) { kind in
                if kind == .layer {
                    Menu("Grade or effect") {
                        ForEach(CompositeLayerKind.Tag.allCases, id: \.self) { tag in
                            Button(CompositorOperations.title(for: tag)) { add(.layer, layer: tag) }
                        }
                    }
                } else {
                    Button(kind.rawValue.capitalized) { add(kind) }
                }
            }
        }.fixedSize().disabled(graph.nodes.count >= CompositeGraph.maximumNodes)
    }

    private func add(_ kind: CompositeNode.Kind, layer: CompositeLayerKind.Tag? = nil) {
        let seed = selected?.id ?? graph.output
        guard let id = (1...CompositeGraph.maximumNodes).lazy.map({ "\(kind.rawValue)-\($0)" }).first(where: { candidate in
            !graph.nodes.contains { $0.id == candidate }
        }) else { return }
        var node = CompositeNode(id: id, kind: kind)
        switch kind {
        case .stack, .beauty: break
        case .image:
            guard let path = chooseImage() else { return }
            node.path = path
        case .plate:
            guard let plate = choosePlate() else { return }
            node.plate = plate
            previewFrame = plate.firstFrame
        case .track:
            node.input = seed
            let source = selected?.plate ?? graph.nodes.compactMap(\.plate).first
            let start = previewFrame ?? source?.firstFrame ?? 0
            previewFrame = start
            node.track = CompositeTrack(samples: [.init(frame: start, points: [V2(0.5, 0.5)])],
                                        mode: selected?.plate != nil ? .stabilize : .matchMove)
        case .roto:
            let start = previewFrame ?? graph.nodes.compactMap(\.plate).first?.firstFrame ?? 0
            previewFrame = start
            node.roto = CompositeRoto(keys: [.init(frame: start, points: CompositeFootageEditor.corners, feather: 0.01)])
        case .key:
            node.input = graph.output
            node.foreground = seed
            node.key = CompositeKey()
        case .pass: node.pass = .albedo
        case .mask: node.mask = CompositeMask(depth: CompositeDepthMask(near: 1, far: 30))
        case .layer, .transform, .blur: node.input = seed
        case .blend:
            node.input = graph.output
            node.foreground = seed
            node.opacity = 0.5
        }
        if let layer { node.layer = CompositorOperations.defaultLayer(for: layer, index: graph.nodes.count) }
        edit("Add \(kind.rawValue) node") {
            $0.nodes.append(node)
            if node.input != nil { $0.output = id }
        }
        selection = id
    }

    private func edit(_ label: String, _ change: (inout CompositeGraph) -> Void) {
        var next = graph
        change(&next)
        CompositorOperations.setGraph(next, scope: editor.gradeScope, in: editor, label: label)
    }

    private func update(_ node: CompositeNode, _ change: (inout CompositeNode) -> Void) {
        edit("Edit \(node.id)") { graph in
            guard let index = graph.nodes.firstIndex(where: { $0.id == node.id }) else { return }
            change(&graph.nodes[index])
        }
    }

    /// Place each node in the column after its deepest upstream input. The
    /// editor needs no view coordinates or layout metadata in saved grades.
    private var nodeMap: some View {
        let positions = Self.layout(graph)
        let selectedID = selected?.id
        let width = (positions.values.map(\.x).max() ?? 0) + 60
        let height = (positions.values.map(\.y).max() ?? 0) + 28
        return ScrollView([.vertical, .horizontal]) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for node in graph.nodes {
                        guard let end = positions[node.id] else { continue }
                        for (port, input) in node.inputs.enumerated() {
                            guard let start = positions[input] else { continue }
                            let shift = CGFloat(port - (node.inputs.count - 1)) * 9
                            var path = Path()
                            path.move(to: CGPoint(x: start.x + 52, y: start.y))
                            path.addCurve(to: CGPoint(x: end.x - 52, y: end.y + shift),
                                          control1: CGPoint(x: start.x + 72, y: start.y),
                                          control2: CGPoint(x: end.x - 72, y: end.y + shift))
                            context.stroke(path, with: .color(node.id == selectedID ? Ink.mint : Ink.muted), lineWidth: 1.5)
                        }
                    }
                }
                ForEach(graph.nodes) { node in
                    Button { selection = node.id } label: {
                        VStack(spacing: 2) {
                            Text(node.id).font(.system(size: 11, weight: .medium))
                            Text(node.kind.rawValue + (graph.output == node.id ? " → Out" : ""))
                                .font(.system(size: 10)).foregroundStyle(Ink.muted)
                        }.lineLimit(1).frame(width: 104, height: 42)
                            .background(Ink.raised, in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5)
                                .stroke(node.id == selectedID ? Ink.mint : Ink.border))
                    }.buttonStyle(.plain).position(positions[node.id] ?? .zero)
                }
            }.frame(width: width, height: height)
        }.frame(height: min(180, height + 14)).background(Ink.inset)
    }

    static func layout(_ graph: CompositeGraph) -> [String: CGPoint] {
        var columns = [String: Int](), counts = [Int: Int](), points = [String: CGPoint]()
        func place(_ id: String) -> Int {
            if let known = columns[id] { return known }
            guard let node = graph.nodes.first(where: { $0.id == id }) else { return -1 }
            let col = (node.inputs.map(place).max() ?? -1) + 1
            columns[id] = col
            let row = counts[col, default: 0]
            counts[col] = row + 1
            points[id] = CGPoint(x: 60 + 142 * col, y: 28 + 56 * row)
            return col
        }
        for node in graph.nodes { _ = place(node.id) }
        return points
    }

    @ViewBuilder private func inspector(_ node: CompositeNode) -> some View {
        HStack {
            Text(node.id).fontWeight(.medium).lineLimit(1)
            Spacer()
            Button("Use Output") { edit("Set composite output") { $0.output = node.id } }
                .disabled(node.id == graph.output)
            GlyphButton("trash", "Delete unconnected node") {
                edit("Delete composite node") { $0.nodes.removeAll { $0.id == node.id } }
                selection = nil
            }.disabled(graph.output == node.id || graph.nodes.contains { $0.inputs.contains(node.id) })
        }.controlSize(.small)
        if node.input != nil { socket(node.kind == .blend || node.kind == .key ? "Base" : "Input", node, \.input) }
        switch node.kind {
        case .stack:
            Text("Uses exposure and the layers below.").foregroundStyle(Ink.muted)
        case .beauty:
            Text("Raw beauty, before the layer stack.").foregroundStyle(Ink.muted)
        case .image:
            Button(node.path ?? "Choose EXR…") {
                if let path = chooseImage() { update(node) { $0.path = path } }
            }.lineLimit(1)
            PlateColorInspector(editor: editor, node: node) { color, bake in
                update(node) {
                    $0.inputColor = color
                    $0.ocio = bake
                }
            }.id(node.id)
        case .plate, .track, .roto, .key:
            if node.kind == .key {
                socket("Foreground", node, \.foreground)
                socket("Factor", node, \.factor, optional: true)
            }
            if node.kind == .plate {
                Button("Replace EXR sequence…") {
                    if let plate = choosePlate() { update(node) { $0.plate = plate } }
                }
            }
            CompositeFootageEditor(editor: editor, graph: graph, node: node, previewFrame: $previewFrame) { next in
                update(node) { $0 = next }
            }.id(node.id)
        case .pass:
            Picker("Pass", selection: Binding(get: { node.pass ?? .albedo }, set: { p in update(node) { $0.pass = p } })) {
                ForEach(RenderPass.allCases.filter { $0 != .object }, id: \.self) { p in Text(p.rawValue).tag(p) }
            }
        case .mask: Text("Connect to a blend factor.").foregroundStyle(Ink.muted)
        case .layer:
            Toggle("Enabled", isOn: Binding(get: { node.layer?.isEnabled == true }, set: { on in
                update(node) { $0.layer?.enabled = on ? nil : false }
            })).toggleStyle(.checkbox)
        case .transform:
            parameter("X · px", node, \.x, 0, -32768...32768)
            parameter("Y · px", node, \.y, 0, -32768...32768)
            parameter("Scale", node, \.scale, 1, 0.01...100)
            parameter("Angle · °", node, \.angle, 0, -360...360)
        case .blur:
            parameter("Radius · px", node, \.radius, 4, 0...128)
        case .blend:
            socket("Foreground", node, \.foreground)
            socket("Factor", node, \.factor, optional: true)
            Picker("Blend", selection: Binding(get: { node.blend ?? .normal }, set: { value in
                update(node) { $0.blend = value }
            })) {
                ForEach(CompositeBlend.allCases, id: \.self) { mode in Text(mode.rawValue.capitalized).tag(mode) }
            }
            parameter("Opacity", node, \.opacity, 1, 0...1)
        }
    }

    private func socket(_ label: String, _ node: CompositeNode, _ key: WritableKeyPath<CompositeNode, String?>,
                        optional: Bool = false) -> some View {
        Picker(label, selection: Binding<String?>(get: { node[keyPath: key] }, set: { source in
            update(node) { $0[keyPath: key] = source }
        })) {
            if optional { Text("None").tag(String?.none) }
            ForEach(graph.nodes) { source in
                Text(source.id).tag(String?.some(source.id)).disabled(wouldCycle(node, source: source))
            }
        }
    }

    private func wouldCycle(_ node: CompositeNode, source: CompositeNode) -> Bool {
        var pending = [source.id], seen = Set<String>()
        while let next = pending.popLast() {
            if next == node.id { return true }
            if seen.insert(next).inserted, let branch = graph.nodes.first(where: { $0.id == next }) {
                pending.append(contentsOf: branch.inputs)
            }
        }
        return false
    }

    private func parameter(_ title: String, _ node: CompositeNode, _ key: WritableKeyPath<CompositeNode, Float?>,
                           _ fallback: Float, _ range: ClosedRange<Float>) -> some View {
        number(title, Double(node[keyPath: key] ?? fallback)) { value in
            update(node) { $0[keyPath: key] = min(range.upperBound, max(range.lowerBound, Float(value))) }
        }
    }

    private func chooseImage() -> String? {
        guard let path = chooseEXRs(sequence: false)?.first else { return nil }
        do {
            _ = try Compositor.loadImage(path, root: editor.root)
            return path
        } catch {
            editor.report(error)
            return nil
        }
    }

    private func choosePlate() -> CompositePlate? {
        guard let paths = chooseEXRs(sequence: true) else { return nil }
        return CompositePlate(paths: paths)
    }

    private func chooseEXRs(sequence: Bool) -> [String]? {
        let panel = NSOpenPanel()
        panel.directoryURL = editor.root
        panel.allowedContentTypes = [UTType(filenameExtension: "exr") ?? .image]
        panel.allowsMultipleSelection = sequence
        if sequence { panel.message = "Choose workspace EXRs. Frame order follows sorted paths." }
        guard panel.runModal() == .OK else { return nil }
        let root = editor.root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        do {
            let paths = try panel.urls.map { url in
                let file = url.standardizedFileURL.resolvingSymlinksInPath().path
                guard file.hasPrefix(root) else { throw StudioError.message("Choose EXRs within this workspace.") }
                return String(file.dropFirst(root.count))
            }.sorted()
            return paths
        } catch {
            editor.report(error)
            return nil
        }
    }
}
#endif
