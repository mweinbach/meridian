#if os(macOS)
import Meridian
import SwiftUI

/// Game mutates on the main thread between draws. Read it at inspector rate
/// without publishing scene-wide editor changes on every fixed step.
struct LogicPlayTrace: View {
    let editor: Editor
    @State private var owner: String?
    @State private var showTicks = false
    @State private var open = true

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            DisclosureGroup("Gameplay trace", isExpanded: $open) {
                TimelineView(.periodic(from: .now, by: 0.12)) { _ in
                    let game = editor.game
                    let ids = game.logic.keys.sorted()
                    let selected = owner ?? editor.entity?.id
                    let key = selected.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
                    if let key, let component = game.logic[key] {
                        VStack(alignment: .leading, spacing: 6) {
                            choice("Owner", value: key, options: ids, optional: false) { owner = $0 }
                            HStack {
                                Text(component.graph.name).lineLimit(1)
                                Spacer()
                                Text("Tick \(game.tick)").foregroundStyle(Ink.mint)
                            }
                            Toggle("Include tick paths", isOn: $showTicks)
                            ScrollView {
                                VStack(alignment: .leading, spacing: 3) {
                                    if component.graph.nodes.contains(where: { $0.kind.isEvent && $0.kind != .tick }) {
                                        Text(component.inside ? "Inside" : "Outside").foregroundStyle(Ink.muted)
                                    }
                                    ForEach(component.graph.parameters.keys.sorted(), id: \.self) { name in
                                        Text("\(name) = \(component.graph.parameters[name]?.label ?? "")").foregroundStyle(Ink.muted)
                                    }
                                    ForEach(component.locals.keys.sorted(), id: \.self) { name in
                                        Text("\(name) = \(component.locals[name]?.label ?? "")")
                                    }
                                    ForEach(component.timers.keys.sorted(), id: \.self) { node in
                                        Text("\(node) · \(component.timers[node] ?? 0) ticks left").foregroundStyle(Ink.gold)
                                    }
                                    Divider()
                                    let tickStart = component.graph.nodes.first { $0.kind == .tick }?.id
                                    let visits = game.logicTrace.filter { $0.owner == key && (showTicks || $0.origin != tickStart) }
                                    if visits.isEmpty { Text("Waiting for events…").foregroundStyle(Ink.muted) }
                                    ForEach(Array(visits.suffix(20).reversed().enumerated()), id: \.offset) { _, visit in
                                        Text("\(visit.tick)  \(visit.node)  \(visit.result)")
                                            .foregroundStyle(visit.kind.isEvent ? Ink.mint : Ink.text)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.font(.system(size: 11, design: .monospaced)).frame(height: 144)
                        }
                    }
                }
            }.padding(12).font(.system(size: 11, weight: .medium))
        }.background(Ink.surface)
    }
}
#endif
