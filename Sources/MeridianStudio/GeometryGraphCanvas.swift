#if os(macOS)
import Meridian
import SwiftUI

extension GeometrySocket {
    var geometryColor: Color {
        switch self {
        case .mesh: .mint
        case .points: .cyan
        case .selection: .orange
        case .number: .purple
        case .field: .indigo
        case .color: .pink
        case .mask: .yellow
        case .motion: .blue
        }
    }
}

/// Socket coordinates are derived from the same port list as the inspector.
/// Place nodes without saved positions in columns ordered by the longest input path.
struct GeometryGraphLayout {
    static let width: CGFloat = 174, header: CGFloat = 46, row: CGFloat = 23
    var origins: [String: CGPoint] = [:]
    var size = CGSize(width: 720, height: 420)

    init(_ graph: GeometryGraph) {
        var depths = [String: Int](), path = Set<String>()
        func depth(_ key: String) -> Int {
            if let value = depths[key] { return value }
            guard let node = graph.nodes[key], path.insert(key).inserted else { return 0 }
            let value = node.inputs.values.map { depth($0) + 1 }.max() ?? 0
            path.remove(key)
            depths[key] = value
            return value
        }
        var nextY = [Int: CGFloat]()
        for key in graph.nodes.keys.sorted() {
            guard let node = graph.nodes[key] else { continue }
            let level = depth(key)
            let point = node.position.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
                ?? CGPoint(x: 24 + CGFloat(level) * (Self.width + 54), y: nextY[level] ?? 24)
            let bottom = point.y + Self.header + CGFloat(node.kind.ports.count) * Self.row + 36
            origins[key] = point
            nextY[level] = max(nextY[level] ?? 0, bottom)
            size.width = max(size.width, point.x + Self.width + 60)
            size.height = max(size.height, bottom + 36)
        }
    }
}

struct GeometryGraphCanvas: View {
    @ObservedObject var state: GeometryGraphEditing
    let graph: GeometryGraph
    var zoom: CGFloat
    @State private var moving: String?
    @State private var delta: CGSize = .zero

    private func origin(_ key: String, _ layout: GeometryGraphLayout) -> CGPoint {
        var point = layout.origins[key] ?? .zero
        if moving == key { point.x += delta.width; point.y += delta.height }
        return point
    }

    var body: some View {
        let layout = GeometryGraphLayout(graph)
        ScrollView([.vertical, .horizontal]) {
            ZStack(alignment: .topLeading) {
                links(layout).allowsHitTesting(false)
                ForEach(graph.nodes.keys.sorted(), id: \.self) { key in
                    if let node = graph.nodes[key] {
                        let p = origin(key, layout)
                        card(node, key, layout)
                            .offset(x: p.x, y: p.y)
                            .zIndex(moving == key || state.selected == key ? 1 : 0)
                    }
                }
            }
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
            .scaleEffect(zoom, anchor: .topLeading)
            .frame(width: layout.size.width * zoom, height: layout.size.height * zoom, alignment: .topLeading)
        }
    }

    private func links(_ layout: GeometryGraphLayout) -> some View {
        Canvas { context, _ in
            for (name, node) in graph.nodes {
                let p = origin(name, layout)
                for (i, port) in node.kind.ports.enumerated() {
                    guard let from = node.inputs[port.name], let source = graph.nodes[from] else { continue }
                    let q = origin(from, layout)
                    let a = CGPoint(x: q.x + GeometryGraphLayout.width - 10, y: q.y + 23)
                    let b = CGPoint(x: p.x + 10, y: p.y + GeometryGraphLayout.header + (CGFloat(i) + 0.5) * GeometryGraphLayout.row)
                    let reach = max(42, abs(b.x - a.x) / 2)
                    var path = Path()
                    path.move(to: a)
                    path.addCurve(to: b, control1: CGPoint(x: a.x + reach, y: a.y), control2: CGPoint(x: b.x - reach, y: b.y))
                    let color = source.kind.output == port.type ? port.type.geometryColor : Color.red
                    context.stroke(path, with: .color(color), lineWidth: 2)
                }
            }
        }
    }

    private func card(_ node: GeometryNode, _ key: String, _ layout: GeometryGraphLayout) -> some View {
        let accent = node.kind.output.geometryColor
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(key).fontWeight(.semibold).lineLimit(1)
                    Text(node.group ?? node.kind.rawValue).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if graph.output == key { Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint) }
                Button {
                    state.selected = key
                    state.source = state.source == key ? nil : key
                } label: {
                    Circle().fill(accent).frame(width: 10, height: 10).padding(5)
                        .overlay(Circle().stroke(accent, lineWidth: state.source == key ? 2 : 0))
                }.help("Connect \(node.kind.output.rawValue) from \(key)")
            }
            .padding(.leading, 10)
            .frame(height: GeometryGraphLayout.header)
            .background(accent.opacity(0.14)).contentShape(Rectangle())
            .onTapGesture { state.selected = key }
            .gesture(drag(key, layout))
            ForEach(node.kind.ports, id: \.name) { port in
                socket(key, node, port)
            }
        }
        .buttonStyle(.plain)
        .frame(width: GeometryGraphLayout.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(state.selected == key ? accent : Color.secondary.opacity(0.4)))
        .contextMenu {
            if node.kind.output == .mesh { Button("Use as Output") { state.output(key) } }
            Button("Remove Node", role: .destructive) { state.remove(key) }
        }
    }

    private func socket(_ key: String, _ node: GeometryNode, _ port: GeometryPort) -> some View {
        let wire = node.inputs[port.name]
        let available = state.source.flatMap { graph.nodes[$0]?.kind.output } == port.type
        return Button {
            state.selected = key
            if available { state.connect(state.source, to: key, port: port.name) }
        } label: {
            HStack(spacing: 5) {
                Circle().strokeBorder(port.type.geometryColor, lineWidth: 2)
                    .background(Circle().fill(wire != nil || available ? port.type.geometryColor : Color.clear))
                    .frame(width: 10, height: 10)
                Text(port.name)
                Spacer(minLength: 2)
                if let wire {
                    Text(wire).lineLimit(1).foregroundStyle(port.type.geometryColor)
                } else if let value = node.values[port.name] ?? port.defaultValue {
                    Text(String(format: "%.4g", value)).monospacedDigit().foregroundStyle(.secondary)
                } else if port.required { Text("Required").foregroundStyle(.orange) }
            }
            .padding(.leading, 5).padding(.trailing, 9)
            .frame(height: GeometryGraphLayout.row)
            .contentShape(Rectangle())
        }
        .help("\(port.name) · \(port.type.rawValue)")
        .contextMenu {
            if wire != nil { Button("Disconnect") { state.connect(nil, to: key, port: port.name) } }
        }
    }

    private func drag(_ key: String, _ layout: GeometryGraphLayout) -> some Gesture {
        DragGesture().onChanged { value in
            state.selected = key
            moving = key
            delta = value.translation
        }.onEnded { _ in
            let p = origin(key, layout)
            moving = nil
            delta = .zero
            state.update(key) { $0.position = V2(Float(max(0, p.x)), Float(max(0, p.y))) }
        }
    }
}
#endif
