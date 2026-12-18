#if os(macOS)
import Meridian
import SwiftUI

/// The points of a skin shape: place and radii (across and optional through) of
/// each, whether a free end is flat, a button that grows a new point from it and
/// one that removes it, and a skeleton made from the graph.
/// Every change rebuilds the shape through `modelShape`, as the agent's `shape` does.
struct SkinGraphFields: View {
    let editor: Editor
    let key: String
    let graph: SkinGraph

    private func change(_ next: () throws -> SkinGraph) {
        editor.edit {
            guard var recipe = $0.shapes[key] else { return }
            recipe.skin = try next()
            try $0.modelShape(recipe, as: key)
        }
    }

    var body: some View {
        ForEach(graph.points.indices, id: \.self) { i in
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(graph.names?[i] ?? "Point \(i)").font(.system(size: 11, weight: .semibold))
                    Text(graph.neighbours(of: i).map(String.init).joined(separator: ", ")).font(.system(size: 10))
                        .foregroundStyle(Ink.muted).help("The points this one links to")
                    Spacer()
                    GlyphButton("plus", "Grow a new point from this one") { change { try graph.branching(from: i) } }
                        .disabled(graph.points.count >= SkinGraph.maximumPoints)
                    GlyphButton("minus", "Remove this point; its neighbours stay joined") { change { try graph.removing(point: i) } }
                        .disabled(graph.points.count <= 1)
                }
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { axis in
                        NumberField(value: Double(graph.points[i][axis]), axis: axis) { v in
                            change { var next = graph; next.points[i][axis] = Float(v); return next }
                        }
                    }
                }
                HStack(spacing: 4) {
                    Text("Radius · m").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
                    NumberField(value: Double(graph.radii[i]), fieldLabel: "Radius across") { v in
                        change {
                            var next = graph
                            next.radii[i] = Float(v)
                            if next.secondRadii?[i] == next.radii[i] { next = try next.settingSecondRadius(i, nil) }
                            return next
                        }
                    }
                    NumberField(value: Double(graph.secondRadius(at: i)), fieldLabel: "Radius through") { v in
                        change { try graph.settingSecondRadius(i, Float(v)) }
                    }
                }
                .help("First radius (across) and optional second radius (through: world Z, or Y for a tube along Z). Match them for round.")
                if graph.neighbours(of: i).count == 1 {
                    Toggle("Flat end", isOn: Binding(get: { graph.flatEnds?.contains(i) == true }, set: { on in
                        change { try graph.settingFlatEnd(i, on) }
                    }))
                    .controlSize(.small)
                    .help("Close this end flat at its point instead of rounding it a radius past")
                }
            }
        }
        Button("Make skeleton") {
            editor.edit { try $0.setSkeleton($0.skeleton(ofSkin: key), named: key + " Skeleton") }
        }
        .controlSize(.small)
        .help("A skeleton with one joint per point, named \(key) Skeleton, ready to bind this shape to")
    }
}
#endif
