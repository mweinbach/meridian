#if os(macOS)
import Meridian
import SwiftUI

struct LogicNodeFields: View {
    let editor: Editor
    @Binding var graph: LogicGraph
    @Binding var selection: String?
    let node: LogicNode

    private var inputs: [String: LogicValue] { graph.locals.merging(graph.parameters) { a, _ in a } }

    private func change(_ update: (inout LogicNode) -> Void) {
        guard let i = graph.nodes.firstIndex(where: { $0.id == node.id }) else { return }
        var copy = graph.nodes[i]
        update(&copy)
        graph.nodes[i] = copy
    }

    var body: some View {
        Text(node.kind.rawValue.capitalized).panelHeading()
        Entry(value: node.id, numeric: false, fieldLabel: "Node name", submit: rename)
            .padding(6).well().id(node.id)
        if node.kind.isEvent {
            Text(eventHelp).font(.caption).foregroundStyle(Ink.muted)
        } else if node.kind == .action {
            TriggerActionFields(editor: editor, action: node.action ?? TriggerAction()) { edit in
                change { current in
                    var action = current.action ?? TriggerAction()
                    edit(&action)
                    current.action = action
                }
            }
        } else {
            operands
        }
        let destinations = graph.nodes.filter { !$0.kind.isEvent && $0.id != node.id }.map(\.id)
        let branch = node.kind == .branch
        choice(branch ? "True" : "Next", value: node.next, options: destinations, fallback: "Stop") { link in
            change { $0.next = link }
        }
        if branch {
            choice("False", value: node.otherwise, options: destinations, fallback: "Stop") { link in
                change { $0.otherwise = link }
            }
        }
    }

    private var eventHelp: String {
        switch node.kind {
        case .enter: "Player entered this trigger."
        case .exit: "Player left this trigger."
        case .interact: "Player pressed F inside this trigger. Runs on the next gameplay step."
        default: "Runs every gameplay tick at 60 Hz, after crossings and interactions."
        }
    }

    private func rename(_ id: String) {
        guard !id.isEmpty, !graph.nodes.contains(where: { $0.id == id }) else { return }
        var next = graph
        for i in next.nodes.indices {
            if next.nodes[i].id == node.id { next.nodes[i].id = id }
            if next.nodes[i].next == node.id { next.nodes[i].next = id }
            if next.nodes[i].otherwise == node.id { next.nodes[i].otherwise = id }
        }
        graph = next
        selection = id
    }

    @ViewBuilder private var operands: some View {
        let branch = node.kind == .branch, timer = node.kind == .wait
        let available = branch ? inputs : graph.locals
        let initial: LogicValue? = timer ? .integer(60) : node.variable.flatMap { available[$0] }
        if timer {
            Text("One pending wait per node. Further starts leave the deadline intact.")
                .font(.caption).foregroundStyle(Ink.muted)
        } else {
            choice(branch ? "Read" : "Write", value: node.variable, options: available.keys.sorted(), optional: false,
                   fallback: "Choose variable") { key in
                change {
                    $0.variable = key
                    $0.value = key.flatMap { available[$0] }
                    $0.source = nil
                    $0.comparison = nil
                }
            }
            if available.isEmpty { Text("Add a local below to begin.").font(.caption).foregroundStyle(Ink.gold) }
            if branch, case .integer = initial {
                choice("Test", value: (node.comparison ?? .equal).rawValue,
                       options: LogicNode.Comparison.allCases.map(\.rawValue), optional: false) { raw in
                    change { $0.comparison = raw.flatMap(LogicNode.Comparison.init(rawValue:)) }
                }
            }
        }
        if let initial {
            let sources = (timer ? graph.parameters : inputs).filter { $0.value.typeName == initial.typeName }
            choice("Source", value: node.source, options: sources.keys.sorted(), fallback: "Literal") { key in
                change { $0.source = key; $0.value = key == nil ? initial : nil }
            }
            if node.source == nil {
                HStack {
                    Text(timer ? "Ticks" : "Value").foregroundStyle(Ink.muted)
                    LogicScalar(value: node.value ?? initial) { v in change { $0.value = v } }
                }
            }
        }
    }
}

struct LogicDeclarations: View {
    @Binding var graph: LogicGraph

    var body: some View {
        list(parameters: true)
        Divider()
        list(parameters: false)
    }

    private func list(parameters: Bool) -> some View {
        let table = parameters ? graph.parameters : graph.locals
        let path: WritableKeyPath<LogicGraph, [String: LogicValue]> = parameters ? \.parameters : \.locals
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(parameters ? "Parameters" : "Local variables").panelHeading()
                Spacer()
                Menu("Add") {
                    ForEach([LogicValue.flag(false), .integer(1), .text("")], id: \.typeName) { value in
                        Button(value.typeName.capitalized) {
                            let base = parameters ? "input" : "local"
                            guard let key = (1...32).map({ base + String($0) }).first(where: free) else { return }
                            graph[keyPath: path][key] = value
                        }
                    }
                }.fixedSize().disabled(graph.parameters.count + graph.locals.count >= 32)
            }
            Text(parameters ? "Read-only inputs per instance" : "Starting values, writable during play")
                .font(.caption).foregroundStyle(Ink.muted)
            ForEach(table.keys.sorted(), id: \.self) { key in
                if let value = table[key] {
                    HStack {
                        Entry(value: key, numeric: false, fieldLabel: value.typeName) { name in
                            guard free(name) else { return }
                            var next = graph
                            next[keyPath: path][key] = nil
                            next[keyPath: path][name] = value
                            for i in next.nodes.indices {
                                if next.nodes[i].variable == key { next.nodes[i].variable = name }
                                if next.nodes[i].source == key { next.nodes[i].source = name }
                            }
                            graph = next
                        }.padding(6).well()
                        LogicScalar(value: value) { graph[keyPath: path][key] = $0 }.frame(width: 80)
                        Button { graph[keyPath: path][key] = nil } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain).help("Remove \(key)")
                    }
                }
            }
        }
    }

    private func free(_ key: String) -> Bool { !key.isEmpty && graph.parameters[key] == nil && graph.locals[key] == nil }
}

private struct LogicScalar: View {
    let value: LogicValue
    let update: (LogicValue) -> Void

    var body: some View {
        switch value {
        case .flag(let b):
            Toggle(b ? "True" : "False", isOn: Binding(get: { b }, set: { update(.flag($0)) })).controlSize(.small)
        case .integer(let n):
            Entry(value: String(n), fieldLabel: "Integer") { s in
                if let next = Int(s) { update(.integer(next)) }
            }.padding(6).well()
        case .text(let s):
            Entry(value: s, numeric: false, fieldLabel: "Text") { update(.text($0)) }.padding(6).well()
        }
    }
}
#endif
