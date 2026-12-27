#if os(macOS)
import Meridian
import SwiftUI

/// The right column in curve edit mode: the tool, which splines, and the
/// selected point's position, handle kind, radius and tilt. Each button and
/// field is one edit through `Game.editCurve`, one undo step.
struct CurveEditPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let mode = editor.curveEditing
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(Ink.mint)
                Text(mode?.key ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Done") { editor.leaveCurveEdit() }.controlSize(.small)
            }.padding(.horizontal, 12).frame(height: 42)
            if let mode {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        GroupPanel("Tool", "hand.point.up.left") { tools(mode) }
                        GroupPanel("Splines", "scribble") { splines(mode) }
                        if let i = mode.point, let spline = editor.editedSplines[safe: mode.spline], let point = spline.points[safe: i] {
                            GroupPanel("Point \(i)", "smallcircle.filled.circle") { selected(mode, spline, i, point) }
                        }
                    }.padding(.bottom, 14)
                }
            }
        }
    }

    private func change(_ update: (inout CurveEditing) -> Void) {
        guard var mode = editor.curveEdit else { return }
        update(&mode)
        editor.curveEdit = mode
    }

    @ViewBuilder private func tools(_ mode: CurveEditing) -> some View {
        Picker("Tool", selection: Binding(get: { mode.tool }, set: { picked in change { $0.tool = picked } })) {
            ForEach(CurveEditing.Tool.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
        Text(help(mode.tool)).font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        let targets = SplineTarget.allCases.filter { target in
            guard let recipe = editor.game.shapes[mode.key] else { return false }
            return (try? target.splines(in: recipe)) != nil
        }
        if targets.count > 1 {
            choice("Edit", value: mode.target.rawValue, options: targets.map(\.rawValue), optional: false) { picked in
                change {
                    $0.target = picked.flatMap(SplineTarget.init(rawValue:)) ?? $0.target
                    $0.spline = 0
                    $0.point = nil
                }
            }
        }
    }

    private func help(_ tool: CurveEditing.Tool) -> String {
        switch tool {
        case .move: "Drag points and the orange handles of the selected point. Option-drag orbits."
        case .add: "Click the curve to insert a point there without changing its shape; click elsewhere to extend the selected spline."
        case .radius: "Drag a point left or right to shrink or grow the section there."
        case .tilt: "Drag a point left or right to turn the section about the curve."
        }
    }

    @ViewBuilder private func splines(_ mode: CurveEditing) -> some View {
        let list = editor.editedSplines
        ForEach(list.indices, id: \.self) { s in
            Button { change { $0.spline = s; $0.point = nil } } label: {
                HStack {
                    Text("Spline \(s)")
                    Spacer(minLength: 0)
                    Text("\(list[s].points.count) points\(list[s].isClosed ? " · closed" : "")").foregroundStyle(Ink.muted)
                }.padding(.horizontal, 8).frame(height: 22)
                    .background(s == mode.spline ? Ink.mint.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        if let spline = list[safe: mode.spline] {
            HStack(spacing: 6) {
                Button(spline.isClosed ? "Open" : "Close") {
                    editor.applyCurveEdit(SplineEdit(spline.isClosed ? .open : .close, spline: mode.spline), label: spline.isClosed ? "Open spline" : "Close spline")
                }
                Button("Reverse") { editor.applyCurveEdit(SplineEdit(.reverse, spline: mode.spline), label: "Reverse spline") }
                Button("Delete") {
                    editor.applyCurveEdit(SplineEdit(.removeSpline, spline: mode.spline), label: "Delete spline")
                    change { $0.point = nil }
                }.disabled(list.count < 2 && mode.target != .bevel && mode.target != .path && mode.target != .rail)
            }.controlSize(.small)
        }
        Button("New spline") {
            let base = list.last?.points.last?.position ?? .zero
            var add = SplineEdit(.addSpline)
            add.points = [SplinePoint(base + V3(0, -0.5, 0)), SplinePoint(base + V3(0.5, -0.5, 0))]
            editor.applyCurveEdit(add, label: "Add spline")
            change { $0.spline = max(0, editor.editedSplines.count - 1); $0.point = 0 }
        }.controlSize(.small).disabled(!list.isEmpty && [.bevel, .path, .rail].contains(mode.target))
    }

    @ViewBuilder private func selected(_ mode: CurveEditing, _ spline: Spline, _ i: Int, _ point: SplinePoint) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { axis in
                NumberField(value: Double(point.position[axis]), axis: axis, labels: ["X", "Y", "Z"]) { v in
                    var moved = point.position
                    moved[axis] = Float(v)
                    editor.applyCurveEdit(SplineEdit(.move, spline: mode.spline, point: i, position: moved), label: "Move curve point")
                }
            }
        }
        if spline.type == .bezier {
            choice("Handles", value: point.kind.rawValue, options: SplineHandle.allCases.map(\.rawValue), optional: false) { picked in
                guard let kind = picked.flatMap(SplineHandle.init(rawValue:)) else { return }
                var edit = SplineEdit(.handle, spline: mode.spline, point: i)
                edit.kind = kind
                editor.applyCurveEdit(edit, label: "Set handle kind")
            }
        }
        number("Radius", Double(point.radius ?? 1)) { v in
            var edit = SplineEdit(.radius, spline: mode.spline, point: i)
            edit.value = Float(v)
            editor.applyCurveEdit(edit, label: "Change curve radius")
        }
        number("Tilt · rad", Double(point.tilt ?? 0)) { v in
            var edit = SplineEdit(.tilt, spline: mode.spline, point: i)
            edit.value = Float(v)
            editor.applyCurveEdit(edit, label: "Tilt curve point")
        }
        if spline.type == .nurbs {
            number("Weight", Double(point.weight ?? 1)) { v in
                var edit = SplineEdit(.weight, spline: mode.spline, point: i)
                edit.value = Float(v)
                editor.applyCurveEdit(edit, label: "Change point weight")
            }
        }
        HStack(spacing: 6) {
            Button("Insert after") {
                var edit = SplineEdit(.insert, spline: mode.spline)
                edit.t = Double(i) + 0.5
                if Double(i) + 0.5 <= Double(spline.spanCount) {
                    editor.applyCurveEdit(edit, label: "Insert curve point")
                    change { $0.point = i + 1 }
                }
            }.disabled(Double(i) + 0.5 > Double(spline.spanCount))
            Button("Delete") {
                editor.applyCurveEdit(SplineEdit(.remove, spline: mode.spline, point: i), label: "Delete curve point")
                change { $0.point = max(0, i - 1) }
            }.disabled(spline.points.count <= 2)
        }.controlSize(.small)
        HStack(spacing: 6) {
            Button("Split here") {
                editor.applyCurveEdit(SplineEdit(.split, spline: mode.spline, point: i), label: "Split spline")
                change { $0.point = nil }
            }.disabled(!spline.isClosed && (i == 0 || i == spline.points.count - 1))
            Button("Fillet") {
                var edit = SplineEdit(.fillet, spline: mode.spline, point: i)
                edit.value = filletRadius(spline, i)
                editor.applyCurveEdit(edit, label: "Fillet corner")
            }.disabled(!spline.isCorner(i)).help("Round this corner with an arc a quarter of its shorter side")
        }.controlSize(.small)
    }

    private func filletRadius(_ spline: Spline, _ i: Int) -> Float {
        let p = spline.points
        let a = p[(i + p.count - 1) % p.count].position, b = p[i].position, c = p[(i + 1) % p.count].position
        return max(0.0001, min(length(b - a), length(c - b)) / 4)
    }
}

/// Inspector fields of curve, text and loft shapes; text edits live as it is typed.
struct GeneratedShapeFields: View {
    let editor: Editor
    let key: String
    let recipe: ShapeRecipe
    @State private var draft: String?

    var body: some View {
        Button {
            editor.enterCurveEdit()
        } label: {
            Label(recipe.kind == "text" ? "Edit path" : "Edit curves", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
        }.controlSize(.small).disabled(!editor.canEditCurves || editor.entity?.mesh != key)
        if let text = recipe.text { textFields(text) }
        if let curve = recipe.curve { curveFields(curve) }
        if let loft = recipe.loft { loftFields(loft) }
    }

    private func change(_ label: String, coalesce: String? = nil, _ action: (inout ShapeRecipe) -> Void) {
        var next = recipe
        action(&next)
        editor.edit(label, coalesce: coalesce) { try $0.modelShape(next, as: key) }
    }

    @ViewBuilder private func textFields(_ text: TextShape) -> some View {
        // Each keystroke rebuilds the text; typing in one field is one undo step.
        TextField("Text", text: Binding(get: { draft ?? text.string }, set: { value in
            draft = value
            guard !value.isEmpty else { return }
            change("Edit text", coalesce: "text \(key)") { $0.text?.string = value }
        }), axis: .vertical).lineLimit(1...6).textFieldStyle(.roundedBorder)
            .onSubmit { draft = nil }
        if let font = text.font {
            let fonts = editor.game.meridianAssets.filter { $0.value.kind == "font" }.map(\.key).sorted()
            choice("Font", value: font, options: fonts, optional: false) { picked in change("Change font") { $0.text?.font = picked } }
            choice("Fallback", value: text.fallback?.first, options: fonts.filter { $0 != font }) { picked in
                change("Fallback font") { $0.text?.fallback = picked.map { [$0] } }
            }
        } else {
            SystemFontField(name: text.systemFont ?? "") { name in
                change("Change font") {
                    $0.text?.systemFont = name
                    $0.text?.glyphs = nil
                }
            }
        }
        VariationField(variation: text.variation) { variation in change("Font variation") { $0.text?.variation = variation } }
        number("Size · m", Double(text.size ?? 1)) { v in change("Text size") { $0.text?.size = Float(v) } }
        number("Depth · m", Double(text.depth ?? 0)) { v in change("Text depth") { $0.text?.depth = Float(v) } }
        number("Bevel · m", Double(text.bevel?.width ?? 0)) { v in
            change("Text bevel") {
                let old = $0.text?.bevel
                $0.text?.bevel = v > 0 ? PlanarBevel(width: Float(v), depth: old?.depth, segments: old?.segments, clamp: old?.clamp) : nil
            }
        }
        if let bevel = text.bevel {
            Toggle("Narrow bevel at thin strokes", isOn: Binding(get: { bevel.clamp ?? true }, set: { on in
                change("Bevel narrowing") { $0.text?.bevel?.clamp = on ? nil : false }
            })).toggleStyle(.checkbox).controlSize(.small).help("Off refuses outlines too thin for the full bevel instead")
        }
        choice("Align", value: (text.alignment ?? .left).rawValue, options: TextShape.Alignment.allCases.map(\.rawValue), optional: false) { picked in
            change("Align text") { $0.text?.alignment = picked.flatMap(TextShape.Alignment.init(rawValue:)) }
        }
        number("Tracking · em", Double(text.tracking ?? 0)) { v in change("Text tracking") { $0.text?.tracking = Float(v) } }
        number("Line spacing", Double(text.lineSpacing ?? 1)) { v in change("Line spacing") { $0.text?.lineSpacing = Float(v) } }
        number("Wrap width · m", Double(text.width ?? 0)) { v in change("Wrap width") { $0.text?.width = v > 0 ? Float(v) : nil } }
        Toggle("Kerning", isOn: Binding(get: { text.kerning ?? true }, set: { on in change("Kerning") { $0.text?.kerning = on ? nil : false } }))
            .toggleStyle(.checkbox).controlSize(.small)
        Toggle("Ligatures", isOn: Binding(get: { text.ligatures ?? true }, set: { on in
            change("Ligatures") { $0.text?.ligatures = on ? nil : false }
        })).toggleStyle(.checkbox).controlSize(.small)
        Toggle("Along a path", isOn: Binding(get: { text.path != nil }, set: { on in
            change("Text path") {
                let width = Float(text.size ?? 1) * Float(max(text.string.count, 2)) * 0.6
                $0.text?.path = on ? Spline(points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(width / 2, width / 4, 0)),
                                                     SplinePoint(V3(width, 0, 0))]) : nil
                if !on { $0.text?.deform = nil }
            }
        })).toggleStyle(.checkbox).controlSize(.small)
        if text.path != nil {
            Toggle("Bend letters along the path", isOn: Binding(get: { text.deform ?? false }, set: { on in
                change("Bend text") { $0.text?.deform = on ? true : nil }
            })).toggleStyle(.checkbox).controlSize(.small)
        }
    }

    @ViewBuilder private func curveFields(_ curve: CurveShape) -> some View {
        number("Tube radius · m", Double(curve.bevel?.radius ?? 0)) { v in
            change("Curve radius") {
                let sides = $0.curve?.bevel?.sides
                $0.curve?.bevel = v > 0 ? CurveBevel(radius: Float(v), sides: sides) : nil
            }
        }
        if curve.bevel?.radius != nil {
            number("Sides", Double(curve.bevel?.sides ?? 16)) { v in change("Curve sides") { $0.curve?.bevel?.sides = Int(v) } }
        }
        Toggle("Fill closed splines", isOn: Binding(get: { curve.fill != nil }, set: { on in
            change("Curve fill") { $0.curve?.fill = on ? CurveFill() : nil }
        })).toggleStyle(.checkbox).controlSize(.small)
        if let fill = curve.fill {
            number("Fill depth · m", Double(fill.depth ?? 0)) { v in change("Fill depth") { $0.curve?.fill?.depth = Float(v) } }
            number("Fill bevel · m", Double(fill.bevel?.width ?? 0)) { v in
                change("Fill bevel") {
                    let clamp = $0.curve?.fill?.bevel?.clamp
                    $0.curve?.fill?.bevel = v > 0 ? PlanarBevel(width: Float(v), clamp: clamp) : nil
                }
            }
            if let bevel = fill.bevel {
                Toggle("Narrow bevel at thin parts", isOn: Binding(get: { bevel.clamp ?? true }, set: { on in
                    change("Bevel narrowing") { $0.curve?.fill?.bevel?.clamp = on ? nil : false }
                })).toggleStyle(.checkbox).controlSize(.small).help("Off refuses outlines too thin for the full bevel instead")
            }
        }
    }

    @ViewBuilder private func loftFields(_ loft: LoftShape) -> some View {
        number("Steps", Double(loft.steps ?? 8)) { v in change("Loft steps") { $0.loft?.steps = Int(v) } }
        let style = loft.interpolation ?? (loft.smooth == false ? .linear : .smooth)
        choice("Between", value: style.rawValue, options: LoftInterpolation.allCases.map(\.rawValue), optional: false) { picked in
            change("Loft interpolation") {
                $0.loft?.smooth = nil
                $0.loft?.interpolation = picked.flatMap(LoftInterpolation.init(rawValue:)).flatMap { $0 == .smooth ? nil : $0 }
            }
        }
        Toggle("Caps", isOn: Binding(get: { loft.caps?.start ?? true }, set: { on in
            change("Loft caps") { $0.loft?.caps = on ? nil : LoftCaps(start: false, end: false) }
        })).toggleStyle(.checkbox).controlSize(.small)
    }
}

/// A variable font's design, typed as a named instance ("Bold") or axis values ("wght=650 wdth=90"),
/// or both; applied when entered, cleared when emptied.
private struct VariationField: View {
    let variation: TextVariation?
    let apply: (TextVariation?) -> Void
    @State private var text: String?

    static func describe(_ v: TextVariation?) -> String {
        guard let v else { return "" }
        let axes = (v.axes ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.formatted())" }
        return ([v.instance].compactMap { $0 } + axes).joined(separator: " ")
    }

    var body: some View {
        HStack {
            Text("Variation").foregroundStyle(Ink.muted)
            Spacer()
            TextField("Bold, or wght=650", text: Binding(get: { text ?? Self.describe(variation) }, set: { text = $0 }))
                .textFieldStyle(.roundedBorder).frame(width: 150)
                .onSubmit {
                    guard let text else { return }
                    self.text = nil
                    var instance: [String] = [], axes: [String: Float] = [:]
                    for word in text.split(separator: " ") {
                        let pair = word.split(separator: "=")
                        if pair.count == 2, let value = Float(pair[1]) { axes[String(pair[0])] = value } else { instance.append(String(word)) }
                    }
                    let next = instance.isEmpty && axes.isEmpty ? nil
                        : TextVariation(instance: instance.isEmpty ? nil : instance.joined(separator: " "), axes: axes.isEmpty ? nil : axes)
                    if next != variation { apply(next) }
                }
        }
    }
}

/// An installed font's name, applied when entered.
private struct SystemFontField: View {
    let name: String
    let apply: (String) -> Void
    @State private var text: String?

    var body: some View {
        HStack {
            Text("System font").foregroundStyle(Ink.muted)
            Spacer()
            TextField("Georgia", text: Binding(get: { text ?? name }, set: { text = $0 }))
                .textFieldStyle(.roundedBorder).frame(width: 150)
                .onSubmit {
                    if let text, !text.isEmpty, text != name { apply(text) }
                    text = nil
                }
        }
    }
}

extension Editor {
    /// Starting recipes for the New menu's curve, text and loft.
    static func starterRecipe(_ kind: String) -> ShapeRecipe? {
        var recipe = ShapeRecipe(kind: kind)
        switch kind {
        case "sketch": recipe.sketch = .bracket
        case "curve":
            recipe.curve = CurveShape(splines: [Spline(points: [V3(-0.6, 0, 0), V3(-0.2, 0.35, 0), V3(0.25, -0.1, 0), V3(0.6, 0.3, 0)]
                .map { SplinePoint($0) })], bevel: CurveBevel(radius: 0.04, sides: 12))
        case "text":
            recipe.text = TextShape(string: "Text", systemFont: "Georgia", size: 0.5, depth: 0.08,
                                    bevel: PlanarBevel(width: 0.008, segments: 2), alignment: .center)
        case "loft":
            func ring(_ r: Float, _ y: Float) -> Spline {
                Spline(points: [V3(r, y, 0), V3(0, y, -r), V3(-r, y, 0), V3(0, y, r)].map { SplinePoint($0) }, closed: true)
            }
            recipe.loft = LoftShape(sections: [ring(0.3, -0.5), ring(0.32, 0.1), ring(0.1, 0.35), ring(0.11, 0.5)])
        default: return nil
        }
        return recipe
    }
}
#endif
