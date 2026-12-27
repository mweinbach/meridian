#if os(macOS)
import AppKit
import Meridian
import SwiftUI

extension Editor {
    @discardableResult func applyLogic(_ graph: LogicGraph?, on owner: String) -> Bool {
        guard !playing, game.entities[owner] != nil else { return false }
        edit(graph == nil ? "Detach gameplay graph" : "Edit gameplay graph") { try $0.setLogic(graph, on: owner) }
        return game.logic[owner]?.graph == graph
    }
}

struct LogicPanel: View {
    @ObservedObject var editor: Editor
    let owner: String
    @State private var editing = false

    var body: some View {
        let graph = editor.game.logic[owner]?.graph
        GroupPanel("Gameplay graph", "point.3.connected.trianglepath.dotted", expanded: graph != nil || isTrigger) {
            if let graph {
                Text(graph.name).fontWeight(.medium)
                Text("\(graph.nodes.count) nodes · \(graph.parameters.count) inputs · \(graph.locals.count) locals")
                    .font(.caption).foregroundStyle(Ink.muted)
            }
            HStack {
                Button(graph == nil ? "Create graph…" : "Edit nodes…") { editing = true }
                if graph != nil { Button("Detach") { editor.applyLogic(nil, on: owner) } }
            }.controlSize(.small)
        }
        .sheet(isPresented: $editing) {
            LogicEditor(editor: editor, owner: owner, trigger: isTrigger, graph: graph)
        }
    }

    private var isTrigger: Bool { editor.game.entities[owner]?.body?.kind == .trigger }
}

/// The sheet can hold an incomplete graph while connecting nodes. Apply
/// validates it and records one ordinary scene edit, including canvas layout.
private struct LogicEditor: View {
    let editor: Editor
    let owner: String
    let trigger: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LogicGraph
    @State private var selection: String?
    @State private var undo: [LogicGraph] = []
    @State private var redo: [LogicGraph] = []
    @State private var problem: String?

    init(editor: Editor, owner: String, trigger: Bool, graph: LogicGraph?) {
        self.editor = editor
        self.owner = owner
        self.trigger = trigger
        let initial = graph ?? LogicGraph(name: "Behavior", nodes: [
            LogicNode("start", trigger ? .enter : .tick, next: "action1"), LogicNode("action1", .action)
        ])
        _draft = State(initialValue: initial)
        _selection = State(initialValue: initial.nodes.last?.id)
    }

    private var document: Binding<LogicGraph> {
        Binding(get: { draft }, set: { next in
            guard draft != next else { return }
            if undo.count == 64 { undo.removeFirst() }
            undo.append(draft)
            redo.removeAll()
            draft = next
            problem = nil
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(owner, systemImage: "point.3.connected.trianglepath.dotted").lineLimit(1)
                TextField("Component name", text: document.name).frame(width: 170)
                Menu("Add node") {
                    ForEach(LogicNode.Kind.allCases, id: \.rawValue) { kind in
                        Button(kind.rawValue.capitalized) { add(kind) }
                            .disabled(kind.isEvent && ((!trigger && kind != .tick) || draft.nodes.contains { $0.kind == kind }))
                    }
                }.fixedSize().disabled(draft.nodes.count >= LogicGraph.maximumNodes)
                Spacer()
                Button("Undo", systemImage: "arrow.uturn.backward") {
                    if let prior = undo.popLast() { redo.append(draft); draft = prior; problem = nil }
                }.disabled(undo.isEmpty)
                Button("Redo", systemImage: "arrow.uturn.forward") {
                    if let next = redo.popLast() { undo.append(draft); draft = next; problem = nil }
                }.disabled(redo.isEmpty)
            }.padding(12)
            Divider()
            HStack(spacing: 0) {
                LogicCanvas(graph: document, selection: $selection)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let selected = draft.nodes.first(where: { $0.id == selection }) {
                            LogicNodeFields(editor: editor, graph: document, selection: $selection, node: selected)
                            Button("Remove node", role: .destructive) { remove(selected.id) }
                            Divider()
                        }
                        LogicDeclarations(graph: document)
                    }.padding(14)
                }.frame(width: 280)
            }
            Divider()
            HStack {
                Text(problem ?? "Drag cards to move them. Select a node and choose its outputs on the right.")
                    .foregroundStyle(problem == nil ? Ink.muted : Ink.gold).font(.caption).lineLimit(3)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    if editor.applyLogic(draft, on: owner) { dismiss() }
                    else { problem = editor.message ?? "Could not apply the graph." }
                }.keyboardShortcut(.defaultAction)
            }.padding(12)
        }.frame(width: 960, height: 610).background(Ink.surface)
    }

    private func add(_ kind: LogicNode.Kind) {
        var graph = draft
        let ids = Set(graph.nodes.map(\.id))
        guard let id = (1...LogicGraph.maximumNodes).map({ kind.rawValue + String($0) }).first(where: { !ids.contains($0) }) else { return }
        var node = LogicNode(id, kind)
        switch kind {
        case .wait: node.value = .integer(60)
        case .branch, .set:
            node.variable = graph.locals.keys.sorted().first ?? (kind == .branch ? graph.parameters.keys.sorted().first : nil)
            node.value = node.variable.flatMap { graph.locals[$0] ?? graph.parameters[$0] } ?? .flag(true)
        default: break
        }
        if !kind.isEvent, let i = graph.nodes.firstIndex(where: { $0.id == selection }) {
            if graph.nodes[i].next == nil { graph.nodes[i].next = id }
            else if graph.nodes[i].kind == .branch && graph.nodes[i].otherwise == nil { graph.nodes[i].otherwise = id }
        }
        graph.nodes.append(node)
        document.wrappedValue = graph
        selection = id
    }

    private func remove(_ id: String) {
        var graph = draft
        graph.nodes.removeAll { $0.id == id }
        for i in graph.nodes.indices {
            if graph.nodes[i].next == id { graph.nodes[i].next = nil }
            if graph.nodes[i].otherwise == id { graph.nodes[i].otherwise = nil }
        }
        document.wrappedValue = graph
        selection = nil
    }
}

private struct LogicCanvas: View {
    @Binding var graph: LogicGraph
    @Binding var selection: String?
    @State private var moving: String?
    @State private var translation: CGSize = .zero

    private func origin(_ i: Int) -> CGPoint {
        let node = graph.nodes[i]
        let p = node.position ?? V2(Float(28 + (i % 3) * 214), Float(28 + (i / 3) * 114))
        let delta = node.id == moving ? translation : .zero
        let limit = CGFloat(LogicGraph.canvasLimit)
        return CGPoint(x: min(limit, max(0, CGFloat(p.x) + delta.width)),
                       y: min(limit, max(0, CGFloat(p.y) + delta.height)))
    }

    var body: some View {
        let points = graph.nodes.indices.map(origin)
        let width = max(680, (points.map(\.x).max() ?? 0) + 220)
        let height = max(510, (points.map(\.y).max() ?? 0) + 130)
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for i in graph.nodes.indices {
                        let node = graph.nodes[i]
                        for (port, target) in [node.next, node.otherwise].enumerated() {
                            guard let target, let j = graph.nodes.firstIndex(where: { $0.id == target }) else { continue }
                            let a = CGPoint(x: points[i].x + 168, y: points[i].y + (port == 0 ? 30 : 58))
                            let b = CGPoint(x: points[j].x, y: points[j].y + 38)
                            let curve = max(30, abs(a.x - b.x) * 0.45)
                            var path = Path()
                            path.move(to: a)
                            path.addCurve(to: b, control1: CGPoint(x: a.x + curve, y: a.y),
                                          control2: CGPoint(x: b.x - curve, y: b.y))
                            context.stroke(path, with: .color(port == 0 ? Ink.mint : Ink.gold), lineWidth: 2)
                        }
                    }
                }.frame(width: width, height: height)
                ForEach(graph.nodes.indices, id: \.self) { i in
                    let node = graph.nodes[i]
                    card(node)
                        .offset(x: points[i].x, y: points[i].y)
                        .onTapGesture { selection = node.id }
                        .gesture(DragGesture(coordinateSpace: .named("logicCanvas"))
                            .onChanged { value in
                                selection = node.id
                                moving = node.id
                                translation = value.translation
                            }
                            .onEnded { _ in
                                let point = origin(i)
                                graph.nodes[i].position = V2(Float(point.x), Float(point.y))
                                moving = nil
                                translation = .zero
                            })
                }
            }.coordinateSpace(name: "logicCanvas")
        }.background(Ink.inset)
    }

    private func card(_ node: LogicNode) -> some View {
        let tint = node.kind.isEvent ? Ink.gold : Ink.mint
        return VStack(alignment: .leading, spacing: 4) {
            Text(node.kind.rawValue.uppercased()).panelHeading()
            Text(node.id).fontWeight(.semibold)
            Text(node.summary).font(.caption).foregroundStyle(Ink.muted)
        }.lineLimit(1).padding(.horizontal, 12).frame(width: 168, height: 76, alignment: .leading)
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selection == node.id ? tint : Ink.border, lineWidth: 2))
            .overlay(alignment: .leading) { if !node.kind.isEvent { Circle().fill(Ink.text).frame(width: 8).offset(x: -4) } }
            .overlay(alignment: .trailing) {
                Circle().fill(Ink.mint).frame(width: 9).offset(x: 4, y: -8)
                if node.kind == .branch { Circle().fill(Ink.gold).frame(width: 9).offset(x: 4, y: 20) }
            }.contentShape(Rectangle())
    }
}

private extension LogicNode {
    var summary: String {
        let operand = source ?? value?.label ?? "?"
        switch kind {
        case .branch: return "\(variable ?? "?") \((comparison ?? .equal).rawValue) \(operand)"
        case .set: return "\(variable ?? "?") ← \(operand)"
        case .wait: return "\(operand) ticks"
        case .action:
            guard let a = action else { return "Choose an action" }
            return [a.show, a.hide, a.sound, a.slide?.target, a.cutscene].compactMap { $0 }.joined(separator: " · ")
        default: return next.map { "→ " + $0 } ?? "Choose an output"
        }
    }
}
#endif
