#if os(macOS)
import Meridian
import SwiftUI

/// Right-hand inspector panel while grooming hair in Studio.
struct GroomModePanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let mode = editor.grooming
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "wind").foregroundStyle(Ink.mint)
                Text(mode?.name ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Done") { editor.leaveGroomMode() }.controlSize(.small)
            }.padding(.horizontal, 12).frame(height: 42)
            if let mode {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        GroupPanel("Groom", "wind") { groomHeader(mode) }
                        GroupPanel("Tools", "hammer") { toolGrid(mode) }
                        GroupPanel("Brush", "circle.dashed") { brushFields(mode) }
                        GroupPanel("Symmetry", "arrow.left.and.right.righttriangle.left.righttriangle.right") { symmetryFields(mode) }
                    }.padding(.bottom, 14)
                }
            }
        }
    }

    @ViewBuilder private func groomHeader(_ mode: GroomMode) -> some View {
        if mode.candidates.count > 1 {
            choice("Layer", value: mode.entity, options: mode.candidates, optional: false, labelWidth: 66) { picked in
                if let picked { editor.switchGroomEntity(picked) }
            }
        }
        choice("Surface", value: mode.surfaceKey, options: editor.groomSurfaceKeys, fallback: "None", labelWidth: 66) { picked in
            editor.setGroomSurface(picked)
        }
        if let groom = editor.game.groom(mode.name) {
            let pts = groom.guides.reduce(0) { $0 + $1.points.count }
            Text("\(groom.guides.count) guides · \(pts) points")
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(Ink.muted)
        }
    }

    @ViewBuilder private func toolGrid(_ mode: GroomMode) -> some View {
        let columns = [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)]
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(GroomToolEntry.all, id: \.tool) { entry in
                let active = mode.brush.tool == entry.tool
                Button {
                    editor.changeGroom { $0.brush.tool = entry.tool }
                } label: {
                    VStack(spacing: 3) {
                        HStack(spacing: 2) {
                            Image(systemName: entry.symbol).font(.system(size: 12))
                            Spacer(minLength: 0)
                            Text(entry.key).font(.system(size: 9, design: .monospaced)).foregroundStyle(Ink.muted)
                        }
                        Text(entry.title).font(.system(size: 11, weight: active ? .semibold : .regular)).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(6)
                    .background(active ? Ink.mint.opacity(0.22) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("\(entry.hint) (\(entry.key))")
            }
        }
    }

    @ViewBuilder private func brushFields(_ mode: GroomMode) -> some View {
        let b = mode.brush
        paintSlider("Radius · m", b.radius, 0.001...1.0) { v in editor.changeGroom { $0.brush.radius = v } }
        paintSlider("Strength", b.strength, 0...1) { v in editor.changeGroom { $0.brush.strength = v } }
        choice("Falloff", value: b.falloff.rawValue, options: BrushFalloff.allCases.map(\.rawValue), optional: false, labelWidth: 66) { name in
            if let name, let f = BrushFalloff(rawValue: name) { editor.changeGroom { $0.brush.falloff = f } }
        }
        paintSlider("Hardness", b.hardness, 0...0.99) { v in editor.changeGroom { $0.brush.hardness = v } }
        paintSlider("Spacing", b.spacing, 0.05...2) { v in editor.changeGroom { $0.brush.spacing = v } }
        if b.tool == .length {
            paintSlider("Amount · m", b.amount, -0.5...0.5) { v in editor.changeGroom { $0.brush.amount = v } }
        }
        if b.tool == .add {
            HStack(spacing: 7) {
                Text("Density / m²").lineLimit(1).frame(width: 66, alignment: .leading).foregroundStyle(Ink.muted)
                NumberField(value: Double(b.density), fieldLabel: "Density") { v in
                    editor.changeGroom { $0.brush.density = min(1e8, max(0.01, Float(v))) }
                }
            }
        }
        HStack(spacing: 6) {
            Toggle("Scalp collision", isOn: Binding(get: { b.collision }, set: { on in
                editor.changeGroom { $0.brush.collision = on }
            }))
            .toggleStyle(.checkbox).controlSize(.small)
            .help("Keep combed, puffed, smoothed, clumped and parted points outside the scalp mesh")
            Spacer()
        }
        Divider()
        paintSlider("Press. size", b.pressureRadius, 0...1) { v in editor.changeGroom { $0.brush.pressureRadius = v } }
        paintSlider("Press. str.", b.pressureStrength, 0...1) { v in editor.changeGroom { $0.brush.pressureStrength = v } }
    }

    @ViewBuilder private func symmetryFields(_ mode: GroomMode) -> some View {
        HStack(spacing: 6) {
            Text("Mirror").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            ForEach(["x", "y", "z"], id: \.self) { axis in
                let on = mode.brush.mirror.contains(axis)
                Button(axis.uppercased()) {
                    editor.changeGroom {
                        if on { $0.brush.mirror.removeAll { $0 == axis } }
                        else { $0.brush.mirror.append(axis) }
                    }
                }
                .buttonStyle(.bordered)
                .tint(on ? Ink.mint : nil)
                .controlSize(.small)
            }
        }
        Stepper("Radial: \(mode.brush.radial)", value: Binding(
            get: { mode.brush.radial },
            set: { v in editor.changeGroom { $0.brush.radial = v } }
        ), in: 1...16).controlSize(.small)
    }
}
#endif
