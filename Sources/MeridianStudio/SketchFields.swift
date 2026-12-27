#if os(macOS)
import AppKit
import Meridian
import SwiftUI

extension Editor {
    @discardableResult func setSketch(_ sketch: SolidSketch, for key: String) -> Bool {
        guard var recipe = game.shapes[key], recipe.sketch != nil else { return false }
        recipe.sketch = sketch
        return editShape(key, to: recipe, label: "Edit sketch")
    }
}

struct SketchFields: View {
    @ObservedObject var editor: Editor
    let key: String
    let sketch: SolidSketch
    @State private var editing = false
    @State private var output = SketchUnit.mm

    var body: some View {
        Button("Edit dimensioned sketch…") { editing = true }
            .disabled(editor.playing)
            .sheet(isPresented: $editing) { SketchPanel(editor: editor, key: key, original: sketch) }
        Text("\(sketch.plane.rawValue.uppercased()) · \(sketch.feature.rawValue) · \(sketch.unit.rawValue)")
        if let solution = try? sketch.solve() {
            Text(solution.status).font(.caption).foregroundStyle(.secondary)
        }
        HStack {
            Button("Export STL…", action: export)
            Picker("STL units", selection: $output) {
                ForEach(SketchUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden()
        }.disabled(editor.playing)
        Text("Local solid including modifiers. Match the selected units when importing.").font(.caption).foregroundStyle(.secondary)
    }

    private func export() {
        guard let mesh = editor.game.mesh(key) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = key + ".stl"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try mesh.exportSTL(unit: output).write(to: url, options: .atomic) }
        catch { editor.report(error) }
    }
}

/// Keep even an incomplete drawing in a draft. Apply is a single atomic shape
/// edit, including the existing modifier stack and every downstream recipe.
private struct SketchPanel: View {
    @ObservedObject var editor: Editor
    let key: String
    let original: SolidSketch
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SolidSketch
    @State private var selection = -1
    @State private var kind = SketchConstraint.Kind.horizontal
    @State private var indices = ""
    @State private var length = ""
    @State private var u = ""
    @State private var v = ""
    @State private var grid = "5 mm"
    @State private var snapping = true
    @State private var notice = ""

    init(editor: Editor, key: String, original: SolidSketch) {
        self.editor = editor
        self.key = key
        self.original = original
        _draft = State(initialValue: original)
    }

    var body: some View {
        let solution = Result { try draft.solve() }
        let points = (try? solution.get().points) ?? draft.points
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(key).font(.headline)
                Spacer()
                Menu("Start over") {
                    Button("Through-hole bracket") { reset(.bracket) }
                    Button("Draw a new outline") { reset(SolidSketch(points: [], size: "6 mm")) }
                    Button("Turned profile") {
                        reset(SolidSketch(points: [V2(16, 0), V2(16, 8), V2(10, 8), V2(10, 40)], feature: .revolve))
                    }
                    Button("Round sweep") {
                        reset(SolidSketch(points: [V2(0, 0), V2(50, 0), V2(50, 35)], feature: .sweep, size: "3 mm"))
                    }
                }.fixedSize()
            }
            feature
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    SketchDrawing(sketch: draft, points: points, selected: selection, grid: grid, place: place)
                        .frame(height: 250)
                    pointFields(points)
                }.frame(width: 320)
                VStack(alignment: .leading) {
                    Text("Constraints").font(.headline)
                    constraintList
                    constraintInput
                }.frame(width: 282)
            }
            switch solution {
            case .success(let result): Text(result.status).foregroundStyle(.secondary)
            case .failure(let error): Text(error.localizedDescription).foregroundStyle(.orange)
            }
            if !notice.isEmpty { Text(notice).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Text("Changes affect all instances of \(key).").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    if editor.setSketch(draft, for: key) { dismiss() }
                    else { notice = editor.message ?? "Unable to rebuild this sketch." }
                }.keyboardShortcut(.defaultAction).disabled(draft == original || editor.playing)
            }
        }.padding(18).frame(width: 660).controlSize(.small)
    }

    private func reset(_ sketch: SolidSketch) {
        draft = sketch
        selection = -1
        notice = ""
        indices = ""
    }

    @ViewBuilder private var feature: some View {
        HStack {
            Picker("Plane", selection: $draft.plane) {
                ForEach(SolidSketch.Plane.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
            }
            Picker("Feature", selection: $draft.feature) {
                ForEach(SolidSketch.Feature.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }.onChange(of: draft.feature) { _, feature in
                if feature == .revolve { draft.size = nil }
                else if draft.size == nil { draft.size = "5 mm" }
            }
            if draft.feature != .revolve {
                let title = draft.feature == .extrude ? "Depth" : "Sweep radius"
                Text(title)
                TextField(title, text: Binding(get: { draft.size ?? "" }, set: { draft.size = $0 })).frame(width: 84)
            }
        }
        HStack {
            Picker("Point unit", selection: $draft.unit) {
                ForEach(SketchUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.fixedSize().help("Reinterpret numeric coordinates and bare dimensions. Explicit suffixes keep their lengths.")
            Stepper("\(draft.segments ?? 64) sides", value: Binding(get: { draft.segments ?? 64 }, set: { draft.segments = $0 }),
                    in: 12...256)
            Spacer()
            if let hole = draft.hole {
                Text("Hole \(hole.center) · radius")
                TextField("Hole radius", text: Binding(get: { draft.hole?.radius ?? "" }, set: { draft.hole?.radius = $0 }))
                    .frame(width: 80)
                Button("Remove hole") {
                    draft.path = draft.profileIndices
                    draft.hole = nil
                }
            } else if draft.feature == .extrude {
                Button("Hole at selected point") {
                    draft.path = draft.profileIndices.filter { $0 != selection }
                    draft.hole = .init(center: selection, radius: "3 mm")
                }.disabled(!draft.points.indices.contains(selection))
            }
        }
    }

    private func pointFields(_ points: [V2]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Snap", isOn: $snapping)
                TextField("Grid spacing", text: $grid).frame(width: 76)
                Text("Grid · endpoints · midpoints").font(.caption)
            }
            Picker("Point", selection: $selection) {
                Text("Add to path").tag(-1)
                ForEach(points.indices, id: \.self) { i in
                    Text("\(i) · \(points[i].x), \(points[i].y)").tag(i)
                }
            }.onChange(of: selection) { _, i in
                guard points.indices.contains(i) else { return }
                u = String(points[i].x)
                v = String(points[i].y)
            }
            HStack {
                TextField("U", text: $u).accessibilityLabel("Horizontal position")
                TextField("V", text: $v).accessibilityLabel("Vertical position")
                Button(selection < 0 ? "Add" : "Set") {
                    do {
                        let x = try draft.unit.dimension(u), y = try draft.unit.dimension(v)
                        place(V2(Float(x), Float(y)), 0)
                    } catch { notice = error.localizedDescription }
                }
                Button("Remove") { removePoint(selection) }.disabled(!draft.points.indices.contains(selection))
            }
            Text("Click to add or move the selected point. Use U and V for exact input. Suffixes include mm, cm, m, in and ft.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func place(_ position: V2, _ tolerance: Float) {
        let moving = draft.points.indices.contains(selection)
        var p = position
        notice = ""
        if snapping && tolerance > 0 {
            do {
                let spacing = Float(try draft.unit.dimension(grid))
                let hit = try draft.snap(position, grid: spacing, tolerance: tolerance, excluding: moving ? selection : nil)
                p = hit.point
                if hit.target != .none { notice = "Snapped to \(hit.target.rawValue) · \(p.x), \(p.y)" }
            } catch { notice = error.localizedDescription; return }
        }
        if moving {
            draft.points[selection] = p
        } else {
            guard draft.points.count < 64 else { notice = "A sketch has at most 64 points."; return }
            draft.path?.append(draft.points.count)
            draft.points.append(p)
        }
        u = String(p.x)
        v = String(p.y)
    }

    private func removePoint(_ i: Int) {
        guard draft.points.indices.contains(i) else { return }
        func remap(_ index: Int) -> Int { index > i ? index - 1 : index }
        draft.path = draft.profileIndices.filter { $0 != i }.map(remap)
        if let hole = draft.hole {
            draft.hole = hole.center == i ? nil : .init(center: remap(hole.center), radius: hole.radius)
        }
        draft.constraints.removeAll { $0.points.contains(i) }
        for j in draft.constraints.indices { draft.constraints[j].points = draft.constraints[j].points.map(remap) }
        draft.points.remove(at: i)
        selection = -1
    }

    private var constraintList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(draft.constraints.indices, id: \.self) { i in
                    let rule = draft.constraints[i]
                    HStack {
                        Text("\(i)  \(rule.kind.rawValue) \(String(describing: rule.points))").font(.caption.monospacedDigit())
                        Spacer()
                        if let value = rule.value {
                            TextField("Length \(i)", text: Binding(get: {
                                draft.constraints.indices.contains(i) ? draft.constraints[i].value ?? "" : value
                            }, set: { if draft.constraints.indices.contains(i) { draft.constraints[i].value = $0 } }))
                                .frame(width: 74)
                        }
                        Button { draft.constraints.remove(at: i) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain).accessibilityLabel("Remove constraint \(i)")
                    }
                }
            }
        }.frame(height: 232)
    }

    private var constraintInput: some View {
        VStack(alignment: .leading) {
            Picker("Add rule", selection: $kind) {
                ForEach(SketchConstraint.Kind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            Text(kind.pointCount == 4 ? "Enter two pairs, e.g. 0 1 1 2" : "Enter \(kind.pointCount) point indices")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Point indices", text: $indices)
                if kind == .length { TextField("Length", text: $length) }
                Button("Add rule") {
                    let fields = indices.split { $0.isWhitespace || $0 == "," }
                    let ids = fields.compactMap { Int($0) }
                    guard ids.count == kind.pointCount, ids.count == fields.count, ids.allSatisfy(draft.points.indices.contains) else {
                        notice = "\(kind.rawValue) needs \(kind.pointCount) valid point indices."
                        return
                    }
                    draft.constraints.append(.init(kind, ids, kind == .length ? length : nil))
                    notice = ""
                }
            }
        }
    }
}

private struct SketchDrawing: View {
    let sketch: SolidSketch
    let points: [V2]
    let selected: Int
    let grid: String
    let place: (V2, Float) -> Void

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let extent = Float(0.08 / sketch.unit.meters)
            let low = points.reduce(V2.zero) { V2(min($0.x, $1.x), min($0.y, $1.y)) }
            let high = points.reduce(V2(extent, extent * 0.75)) { V2(max($0.x, $1.x), max($0.y, $1.y)) }
            let scale = min((Float(size.width) - 44) / (high.x - low.x), (Float(size.height) - 44) / (high.y - low.y))
            let center = V2(Float(size.width / 2), Float(size.height / 2))
            let origin = center - (low + high) * V2(scale, -scale) / 2
            Canvas { context, _ in
                func screen(_ p: V2) -> CGPoint {
                    let pixel = origin + p * V2(scale, -scale)
                    return CGPoint(x: CGFloat(pixel.x), y: CGFloat(pixel.y))
                }
                if let spacing = try? sketch.unit.dimension(grid) {
                    let pixels = CGFloat(spacing) * CGFloat(scale)
                    if pixels >= 5, pixels.isFinite {
                        var lines = Path()
                        for x in stride(from: CGFloat(origin.x).truncatingRemainder(dividingBy: pixels), to: size.width, by: pixels) {
                            lines.move(to: CGPoint(x: x, y: 0))
                            lines.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        for y in stride(from: CGFloat(origin.y).truncatingRemainder(dividingBy: pixels), to: size.height, by: pixels) {
                            lines.move(to: CGPoint(x: 0, y: y))
                            lines.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        context.stroke(lines, with: .color(.secondary.opacity(0.22)), lineWidth: 0.5)
                    }
                }
                var profile = Path()
                let outline = sketch.profileIndices.filter(points.indices.contains)
                if let first = outline.first {
                    profile.move(to: screen(points[first]))
                    for i in outline.dropFirst() { profile.addLine(to: screen(points[i])) }
                }
                if sketch.feature == .extrude, !profile.isEmpty { profile.closeSubpath() }
                if let hole = sketch.hole, points.indices.contains(hole.center),
                   let r = try? sketch.unit.dimension(hole.radius), r > 0 {
                    let p = screen(points[hole.center]), radius = CGFloat(r) * CGFloat(scale)
                    profile.addEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
                }
                context.stroke(profile, with: .color(.accentColor), lineWidth: 1.5)
                for (i, point) in points.enumerated() {
                    let p = screen(point)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)),
                                 with: .color(i == selected ? .orange : .primary))
                    context.draw(Text(String(i)).font(.caption), at: CGPoint(x: p.x + 9, y: p.y - 10))
                }
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("Profile on the \(sketch.plane.rawValue.uppercased()) plane with \(points.count) points. Edit with the point menu and U and V fields.")
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                let pixel = V2(Float(tap.location.x), Float(tap.location.y))
                place((pixel - origin) / V2(scale, -scale), 9 / scale)
            })
        }
    }
}
#endif
