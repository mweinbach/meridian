#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// An auxiliary editor over the scene. Closing it leaves the live shape, its
/// edits and the viewport alone. History and save belong to the scene window.
@MainActor final class GeometryGraphWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var shapeKey: String?

    func show(editor: Editor, key: String) {
        if let window, shapeKey == key { window.makeKeyAndOrderFront(nil); return }
        close()
        let state = GeometryGraphEditing(editor: editor, key: key)
        let host = NSHostingController(rootView: GeometryGraphPanel(editor: editor, state: state))
        host.sizingOptions = []
        let panel = NSWindow(contentViewController: host)
        panel.setContentSize(NSSize(width: 1040, height: 580))
        panel.contentMinSize = NSSize(width: 800, height: 440)
        panel.styleMask = [.titled, .resizable, .closable, .miniaturizable]
        panel.title = "Geometry Nodes — \(key)"
        shapeKey = key
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()
        window = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) {
        window = nil
        shapeKey = nil
    }
}

struct GeometryGraphPanel: View {
    @ObservedObject var editor: Editor
    @ObservedObject var state: GeometryGraphEditing
    @State private var zoom: CGFloat = 0.85

    var body: some View {
        VStack(spacing: 0) {
            if let graph = state.network, state.live != nil {
                toolbar(graph)
                Divider()
                HStack(spacing: 0) {
                    GeometryGraphCanvas(state: state, graph: graph, zoom: zoom)
                    Divider()
                    ScrollView {
                        if let key = state.selected, let node = graph.nodes[key] {
                            GeometryNodeInspector(state: state, graph: graph, key: key, node: node)
                                .id([state.scope, key])
                                .padding(12)
                        } else { Text("Select a node to edit its inputs.").padding() }
                    }.frame(width: 255).background(.bar)
                }
                Divider()
                status
            } else {
                ContentUnavailableView("No live graph for \(state.key)", systemImage: "cube",
                                       description: Text("Undo Bake to restore the graph, or open a procedural shape in the Inspector."))
                Button("Undo", action: editor.undo).disabled(!editor.canUndo).padding()
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .disabled(editor.playing)
        .onChange(of: state.live) { _, _ in state.refresh() }
    }

    private func toolbar(_ graph: GeometryGraph) -> some View {
        HStack(spacing: 8) {
            Menu {
                Button("Main Graph") { state.enter("") }
                ForEach(state.groups, id: \.self) { name in Button(name) { state.enter(name) } }
                Divider()
                Button("New Group", action: state.makeGroup)
                if !state.scope.isEmpty { Button("Delete Group", role: .destructive, action: state.removeGroup) }
            } label: {
                Label(state.scope.isEmpty ? "Main Graph" : state.scope, systemImage: "square.stack.3d.up")
            }.fixedSize()
            addMenu
            Menu {
                ForEach(graph.nodes.keys.sorted().filter { graph.nodes[$0]?.kind.output == .mesh }, id: \.self) { key in
                    Button(key) { state.output(key) }
                }
            } label: { Label("Output · \(graph.output)", systemImage: "cube") }.fixedSize()
            Spacer()
            Button("Arrange") {
                state.change("Arrange geometry nodes") { graph in
                    for key in graph.nodes.keys.sorted() { graph.nodes[key]?.position = nil }
                }
            }
            Slider(value: $zoom, in: 0.4...1.3).frame(width: 74).help("Zoom")
            Button { editor.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!editor.canUndo || state.draft != nil).help("Undo scene edit")
            Button { editor.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!editor.canRedo || state.draft != nil).help("Redo scene edit")
            Button("Bake to Mesh") { editor.bakeGeometry(state.key) }
                .disabled(state.draft != nil)
                .help("Replace the graph with editable polygons for every user of this shape. Keep the modifier stack.")
        }.padding(10).background(.bar)
    }

    private var addMenu: some View {
        Menu {
            ForEach([GeometrySocket.mesh, .points, .selection, .number, .field, .color, .mask, .motion], id: \.rawValue) { type in
                Menu(type.rawValue.capitalized) {
                    ForEach(GeometryKind.allCases.filter { allowed($0) && $0.output == type }, id: \.rawValue) { kind in
                        Button(kind.rawValue) { state.add(kind) }
                    }
                }
            }
            Divider()
            ForEach(state.groups.filter { $0 != state.scope }, id: \.self) { name in
                Button("Call \(name)") { state.add(.group, group: name) }
            }
        } label: { Label("Add Node", systemImage: "plus") }.fixedSize()
    }

    private func allowed(_ kind: GeometryKind) -> Bool {
        kind != .group && (!state.scope.isEmpty || (kind != .input && kind != .parameter))
    }

    private var status: some View {
        HStack {
            if let problem = state.problem {
                Label("Draft · \(problem)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .lineLimit(3).help(problem)
                Spacer()
                Button("Discard Draft", action: state.discard)
            } else {
                if let source = state.source {
                    Text("Choose an input for \(source)").foregroundStyle(.mint)
                    Button("Cancel") { state.source = nil }
                } else {
                    Text("Click an output circle, then a matching input. Drag headers to move nodes.")
                }
                Spacer()
                if let storage = editor.game.geometryStorage(state.key) {
                    Text("\(storage.instances) instances · \(storage.storedTriangles) source triangles · \(storage.drawnTriangles) drawn")
                        .monospacedDigit()
                        .help("\(storage.meshBytes) mesh bytes · \(storage.placementBytes) placement bytes")
                } else if let mesh = editor.game.mesh(state.key) {
                    Text("\(mesh.indices.count / 3) triangles · \(editor.game.meshUsers(of: state.key).count) live users")
                        .monospacedDigit()
                }
            }
        }.foregroundStyle(.secondary).padding(10)
    }
}

private struct GeometryNodeInspector: View {
    @ObservedObject var state: GeometryGraphEditing
    let graph: GeometryGraph
    let key: String
    let node: GeometryNode
    @State private var proposedName = ""
    @State private var selectorText = ""
    @State private var selectorError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(node.kind.rawValue.capitalized).font(.headline)
            TextField("Node name", text: $proposedName)
                .onSubmit { state.rename(key, to: proposedName) }
                .onAppear { proposedName = key }
            Text("Produces \(node.kind.output.rawValue)").foregroundStyle(node.kind.output.geometryColor)
            if let group = node.group { Button("Edit \(group)") { state.enter(group) } }
            if let selector = node.selector { selectorFields(selector) }
            Divider()
            ForEach(node.kind.ports, id: \.name) { port in
                portEditor(port)
            }
            Divider()
            if node.kind.output == .mesh {
                Button("Use as Output") { state.output(key) }.disabled(key == graph.output)
            }
            Button("Delete Node", role: .destructive) { state.remove(key) }
        }
    }

    private func portEditor(_ port: GeometryPort) -> some View {
        let source = node.inputs[port.name]
        let choices = graph.nodes.keys.sorted().filter { $0 != key && graph.nodes[$0]?.kind.output == port.type }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(port.name).lineLimit(1)
                Spacer()
                Menu {
                    Button(port.type == .number ? "Use Literal" : "Disconnect") { state.connect(nil, to: key, port: port.name) }
                    Divider()
                    ForEach(choices, id: \.self) { name in
                        Button(name) { state.connect(name, to: key, port: port.name) }
                    }
                } label: {
                    Text(source ?? (port.required ? "Connect…" : port.type.rawValue)).lineLimit(1)
                }.frame(width: 126).tint(port.type.geometryColor)
            }
            if source == nil, let initial = port.defaultValue {
                NumberField(value: Double(node.values[port.name] ?? initial), fieldLabel: port.name) { value in
                    state.update(key) { $0.values[port.name] = Float(value) }
                }.help("\(port.integer ? "Integer" : "Number") · \(String(describing: port.range))")
            }
        }
    }

    private func selectorFields(_ selector: PolySelector) -> some View {
        VStack(alignment: .leading) {
            Text("Polygon selector").fontWeight(.medium)
            Menu("Presets") {
                Button("All Faces") { setSelector(.all(.face)) }
                Button("Upward Faces") { setSelector(.faces(facing: V3(0, 1, 0))) }
                Button("Open Edges") { setSelector(PolySelector(kind: "boundary")) }
            }
            TextField("Selector JSON", text: $selectorText, axis: .vertical).lineLimit(2...8)
            Button("Apply Selector") {
                do { setSelector(try JSONDecoder().decode(PolySelector.self, from: Data(selectorText.utf8))) }
                catch { selectorError = error.localizedDescription }
            }
            if let selectorError { Text(selectorError).foregroundStyle(.orange) }
        }
        .onChange(of: selector, initial: true) { _, value in
            if let data = try? JSONEncoder().encode(value) { selectorText = String(decoding: data, as: UTF8.self) }
        }
    }

    private func setSelector(_ selector: PolySelector) {
        selectorError = nil
        state.update(key) { $0.selector = selector }
    }
}
#endif
