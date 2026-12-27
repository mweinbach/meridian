#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// The validated DAG supplies a stable left-to-right layout, including when a
/// project was written by an agent and has no editor-specific data.
private struct ShaderLayout {
    static let width: CGFloat = 204
    static let surface = "@surface" // not a legal node ID
    var origins = [String: CGPoint]()
    var size = CGSize.zero

    init(_ g: ShaderWiring) {
        var columns = [String: Int](), rows = [Int: Int]()
        func column(_ id: String) -> Int {
            if let known = columns[id] { return known }
            guard let node = g.nodes[id], let kind = ShaderGraph.Kind(rawValue: node.kind) else { return 0 }
            var depth = 0
            for port in kind.ports {
                if case .text(let from) = node.inputs[port.name] { depth = max(depth, column(from) + 1) }
            }
            columns[id] = depth
            return depth
        }
        for id in g.nodes.keys.sorted() {
            let x = column(id)
            origins[id] = CGPoint(x: 22 + CGFloat(x) * 266, y: 22 + CGFloat(rows[x, default: 0]) * 166)
            rows[x, default: 0] += 1
        }
        let end = 22 + CGFloat((columns.values.max() ?? -1) + 1) * 266
        origins[Self.surface] = CGPoint(x: end, y: 22)
        let surfaceHeight = 130 + 28 * CGFloat(ShaderGraph.surface.count)
        size = CGSize(width: end + Self.width + 22, height: max(surfaceHeight, 32 + CGFloat(rows.values.max() ?? 1) * 166))
    }
}

struct ShaderGraphPanel: View {
    @ObservedObject var editor: Editor
    let name: String
    @State private var linkStart: String?
    @State private var error: String?

    static func open(_ editor: Editor, name: String) -> NSPanel {
        let panel = NSPanel(contentViewController: NSHostingController(rootView: Self(editor: editor, name: name)))
        panel.title = "Live Shader · \(name)"
        panel.styleMask = [.titled, .closable, .resizable, .utilityWindow]
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 616, height: 400)
        panel.setContentSize(NSSize(width: 878, height: 550))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        return panel
    }

    private func images(_ kind: ShaderGraph.Kind) -> [String] {
        let asset = kind == .normalImage ? "normal" : "texture"
        return editor.game.meridianAssets.filter { $0.value.kind == asset }.keys.sorted()
    }

    var body: some View {
        if let look = editor.game.visualMaterials[name] {
            let draft = ShaderWiring(look.shaderGraph)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    editor.swatch(name, size: 58)
                    VStack(alignment: .leading) {
                        Text(name).font(.headline)
                        Text("\(editor.game.visualMaterialUsers(name).count) objects · \(draft.nodes.count)/\(ShaderGraph.maxNodes) nodes")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Assign to selection") { editor.assignMaterial(name, to: editor.selectedIDs) }
                        .disabled(editor.selectedIDs.isEmpty)
                    Button("Undo") { editor.undo() }.disabled(!editor.canUndo)
                    Button("Redo") { editor.redo() }.disabled(!editor.canRedo)
                }
                HStack {
                    Menu("Add node") {
                        ForEach(ShaderGraph.Kind.allCases, id: \.rawValue) { kind in
                            Button(kind.rawValue) {
                                edit { $0.add(kind, texture: kind.defaults["texture"] == nil ? nil : images(kind).first) }
                            }.disabled(kind.defaults["texture"] != nil && images(kind).isEmpty)
                        }
                    }.frame(width: 130).disabled(draft.nodes.count >= ShaderGraph.maxNodes)
                    Menu("Import") {
                        Button("Color…") { editor.importPanel(kind: "texture", assign: false) }
                        Button("Normal…") { editor.importPanel(kind: "normal", assign: false) }
                    }.fixedSize()
                    if draft.nodes.isEmpty {
                        Button("Checker example") { edit { $0 = .example } }
                    } else {
                        Button("Remove graph", role: .destructive) { edit { $0 = ShaderWiring(nil) } }
                    }
                    Spacer()
                    if linkStart != nil {
                        Button("Cancel link") { linkStart = nil }.keyboardShortcut(.cancelAction)
                    }
                }
                if let graph = look.shaderGraph {
                    HStack {
                        Text(graph.delivery).foregroundStyle(.secondary)
                            .help(graph.diagnostics(alphaCutoff: look.alphaCutoff ?? 0).joined(separator: "\n"))
                        Spacer()
                        Picker("UV bake", selection: Binding(get: { draft.bakeSize },
                            set: { size in edit { $0.bakeSize = size } })) {
                            ForEach(ShaderGraph.resolutions, id: \.self) { size in Text("\(size)²").tag(size) }
                        }.fixedSize()
                    }
                }
                board(draft, graph: look.shaderGraph)
                Text(error ?? linkStart.map { "Connect \($0) to a matching input, or press Escape." }
                     ?? "Click an output circle, then an input. Each input menu can also replace or disconnect its wire.")
                    .foregroundStyle(error == nil ? Color.secondary : .orange)
            }.font(.system(size: 12)).controlSize(.small).padding(14).disabled(editor.playing)
        } else { Text("This material is no longer in the library.") }
    }

    private func edit(_ field: String? = nil, _ change: (inout ShaderWiring) -> Void) {
        linkStart = nil
        error = editor.editShader(name, field: field, change)
    }

    private func board(_ g: ShaderWiring, graph: ShaderGraph?) -> some View {
        let layout = ShaderLayout(g)
        let entries = g.nodes.keys.sorted() + [ShaderLayout.surface]
        return ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for id in entries {
                        let kind = g.nodes[id].flatMap { ShaderGraph.Kind(rawValue: $0.kind) }
                        guard let end = layout.origins[id] else { continue }
                        for (index, port) in (kind?.ports ?? ShaderGraph.surface).enumerated() {
                            guard let from = source(g, id, port.name), let start = layout.origins[from] else { continue }
                            let a = CGPoint(x: start.x + ShaderLayout.width, y: start.y + 17)
                            let b = CGPoint(x: end.x, y: end.y + 49 + CGFloat(index) * 28)
                            let handle = (b.x - a.x) * 0.45
                            var line = Path()
                            line.move(to: a)
                            line.addCurve(to: b, control1: CGPoint(x: a.x + handle, y: a.y),
                                          control2: CGPoint(x: b.x - handle, y: b.y))
                            context.stroke(line, with: .color(tone(port.type)), lineWidth: 2)
                        }
                    }
                }.allowsHitTesting(false)
                ForEach(entries, id: \.self) { id in
                    if let point = layout.origins[id] {
                        card(g, id, graph).offset(x: point.x, y: point.y)
                    }
                }
            }.frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        }.background(Ink.inset, in: RoundedRectangle(cornerRadius: 8))
    }

    private func tone(_ type: ShaderGraph.Socket) -> Color {
        switch type { case .uv: .cyan; case .scalar: .orange; case .color: .mint; case .normal: .purple }
    }

    private func source(_ g: ShaderWiring, _ id: String, _ port: String) -> String? {
        if id == ShaderLayout.surface { return g.outputs[port] }
        if case .text(let key) = g.nodes[id]?.inputs[port] { return key }
        return nil
    }

    private func card(_ g: ShaderWiring, _ id: String, _ graph: ShaderGraph?) -> some View {
        let kind = g.nodes[id].flatMap { ShaderGraph.Kind(rawValue: $0.kind) }
        let ports = kind?.ports ?? ShaderGraph.surface
        return VStack(spacing: 0) {
            HStack(spacing: 5) {
                if let kind {
                    Button { edit { $0.remove(id) } } label: { Image(systemName: "xmark") }.help("Delete node and its wires")
                    Text(id).bold().lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 1)
                    Text(kind.rawValue).font(.caption).foregroundStyle(.secondary)
                    Button {
                        linkStart = linkStart == id ? nil : id
                        error = nil
                    } label: {
                        Circle().fill(tone(kind.type)).frame(width: 13, height: 13)
                    }.accessibilityLabel("Connect \(id) · \(kind.type.rawValue)")
                } else { Label("Surface", systemImage: "cube.fill").bold(); Spacer() }
            }.padding(.horizontal, 9).frame(height: 34).background(Ink.border)
            ForEach(ports.indices, id: \.self) { i in
                input(g, id, ports[i]).frame(height: 28)
            }
            if let kind, let node = g.nodes[id] {
                controls(id, node, kind, graph).padding(.horizontal, 9)
            } else {
                Text("Color tints the base. Open inputs keep material settings.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(9)
            }
        }.padding(.bottom, 5).buttonStyle(.plain).frame(width: ShaderLayout.width)
            .background(.background, in: RoundedRectangle(cornerRadius: 8)).clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(linkStart == id ? Color.mint : Ink.border))
    }

    private func input(_ g: ShaderWiring, _ id: String, _ port: ShaderGraph.Port) -> some View {
        let from = source(g, id, port.name)
        let matches = g.nodes.keys.sorted().filter { key in
            key != id && g.nodes[key].flatMap { ShaderGraph.Kind(rawValue: $0.kind) }?.type == port.type
        }
        return HStack(spacing: 4) {
            Button {
                if let linkStart { link(linkStart, id, port.name) }
                else if from != nil { link(nil, id, port.name) }
            } label: {
                Circle().strokeBorder(tone(port.type), lineWidth: 2)
                    .background(Circle().fill(from == nil ? Color.clear : tone(port.type))).frame(width: 13, height: 13)
            }.disabled(linkStart.map { !matches.contains($0) } ?? (from == nil))
                .accessibilityLabel("\(port.name) · \(port.type.rawValue)")
            Text(port.name).lineLimit(1)
            Spacer(minLength: 1)
            Menu {
                Button("Disconnect") { link(nil, id, port.name) }.disabled(from == nil)
                ForEach(matches, id: \.self) { key in Button(key) { link(key, id, port.name) } }
            } label: {
                Text(from ?? (port.type == .uv ? "Mesh UV" : "—")).lineLimit(1).truncationMode(.middle)
            }.frame(maxWidth: 100)
        }.padding(.horizontal, 9)
    }

    private func link(_ from: String?, _ id: String, _ port: String) {
        let target = id == ShaderLayout.surface ? nil : id
        edit { $0.link(from, to: target, port: port) }
    }

    @ViewBuilder private func controls(_ id: String, _ node: TextureNode, _ kind: ShaderGraph.Kind,
                                       _ graph: ShaderGraph?) -> some View {
        ForEach(kind.defaults.keys.sorted(), id: \.self) { key in
            if let value = node.inputs[key] ?? kind.defaults[key] {
                parameter(id, key, value, kind, graph)
            }
        }
    }

    @ViewBuilder private func parameter(_ id: String, _ key: String, _ value: TextureValue,
                                        _ kind: ShaderGraph.Kind, _ graph: ShaderGraph?) -> some View {
        let update: (TextureValue) -> Void = { next in
            edit(id + "." + key) { $0.nodes[id]?.inputs[key] = next }
        }
        if kind == .color, let graph {
            colorWell("RGB", graph.colorValue(id)) { c in
                update(.list([.number(Double(c.x)), .number(Double(c.y)), .number(Double(c.z))]))
            }.frame(height: 32)
        } else if case .number(let x) = value {
            HStack {
                let bounds: ClosedRange<Double> = key == "frequency" ? 0...32 : 0...1
                Slider(value: Binding(get: { min(bounds.upperBound, max(bounds.lowerBound, x)) },
                                      set: { update(.number($0)) }), in: bounds)
                TextField(key, value: Binding(get: { x }, set: { update(.number($0)) }), format: .number)
                    .frame(width: 52)
            }.frame(height: 32)
        } else if case .list(let pair) = value {
            HStack {
                Text(key)
                ForEach(pair.indices, id: \.self) { i in
                    if case .number(let x) = pair[i] {
                        TextField(key, value: Binding(get: { x }, set: { v in
                            var next = pair
                            next[i] = .number(v)
                            update(.list(next))
                        }), format: .number)
                    }
                }
            }.frame(height: 30)
        } else if case .text(let current) = value {
            Picker("Image", selection: Binding(get: { current }, set: { update(.text($0)) })) {
                ForEach(images(kind), id: \.self) { key in Text(key).tag(key) }
            }.frame(height: 30)
        }
    }
}
#endif
