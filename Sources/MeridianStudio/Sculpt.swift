#if os(macOS)
import Foundation
import Meridian
import SwiftUI

struct TerrainBrush {
    enum Action: String, CaseIterable {
        case raise = "Raise", lower = "Lower", flatten = "Flatten", smooth = "Smooth", clear = "Clear"
        case paint = "Biome", exclude = "Exclude", path = "Road or river"

        func applyingShift(_ shift: Bool) -> Action {
            if shift && self == .raise { return .lower }
            if shift && self == .lower { return .raise }
            return self
        }
    }

    var action = Action.raise
    var radius = 4.0
    var falloff = 0.65
    var height = 0.45
    var blend = 0.5
    var removal = 1.0
    var biome = TerrainBiome(.woodland)
    var sampleElevation = true
    var elevation = 0.0
}

/// Distribute stamps by distance travelled, not by the mouse's polling rate.
/// Carry the remaining distance around corners, but never bridge a miss or a
/// discontinuity at the horizon. Flatten samples once, before the first edit.
struct TerrainStroke {
    let brush: TerrainBrush
    private var previous: SIMD2<Double>?
    private var remaining: Double = 0
    private var level: Double?

    init(brush: TerrainBrush) { self.brush = brush }

    mutating func sample(_ hit: D3?, shift: Bool, apply: (TerrainEdit) throws -> Void) rethrows {
        guard let hit else { previous = nil; return }
        let point = SIMD2(hit.x, hit.z)
        let spacing = brush.radius * 0.45
        if level == nil { level = brush.sampleElevation ? hit.y : brush.elevation }
        let mode: TerrainEdit.Mode
        let value: Double
        switch brush.action.applyingShift(shift) {
        case .raise: mode = .raise; value = brush.height
        case .lower: mode = .raise; value = -brush.height
        case .flatten: mode = .flatten; value = level ?? hit.y
        case .smooth: mode = .smooth; value = brush.blend
        case .clear: mode = .clear; value = brush.removal
        case .paint: mode = .paint; value = brush.removal
        case .exclude: mode = .exclude; value = 1
        case .path: return
        }
        func stamp(_ center: SIMD2<Double>) throws {
            try apply(TerrainEdit(center: center, radius: brush.radius, mode: mode, value: value, falloff: brush.falloff,
                                  biome: mode == .paint ? brush.biome : nil))
        }
        defer { previous = point }
        if let previous {
            let delta = point - previous
            let distance = hypot(delta.x, delta.y)
            if distance < remaining { remaining -= distance; return }
            if distance <= spacing * 64 {
                let direction = delta / distance
                while remaining <= distance {
                    try stamp(previous + direction * remaining)
                    remaining += spacing
                }
                remaining -= distance
                return
            }
        }
        try stamp(point)
        remaining = spacing
    }
}

struct BrushPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        GroupPanel("Sculpt terrain", "mountain.2.fill") {
            Picker("Brush", selection: $editor.brush.action) {
                ForEach(TerrainBrush.Action.allCases, id: \.self) { action in
                    Text(action.rawValue).tag(action)
                }
            }.pickerStyle(.menu).controlSize(.small)
            if editor.brush.action == .path {
                GradePanel(editor: editor)
            } else {
                disk
            }
            Divider()
            HStack {
                Text("\(TerrainEdit.count(in: editor.game.terrainEdits)) / \(TerrainEdit.maximumCount) stamps + controls")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(Ink.muted)
                Spacer()
                Button("Reset terrain") { editor.edit { try $0.replaceTerrainEdits([]) } }
                    .controlSize(.small).disabled(editor.game.terrainEdits.isEmpty)
                    .help("Remove all terrain edits in one undoable change")
            }
        }
    }

    @ViewBuilder private var disk: some View {
            Canvas { context, size in
                let center = size.width / 2
                let base = size.height - 9
                var path = Path()
                path.move(to: CGPoint(x: 0, y: base))
                for i in -60...60 {
                    let r = abs(Double(i) / 60)
                    let t = editor.brush.falloff == 0 ? 1 : min(1, (1 - r) / editor.brush.falloff)
                    let weight = t * t * (3 - 2 * t)
                    path.addLine(to: CGPoint(x: center + CGFloat(i) * center / 75, y: base - (base - 9) * weight))
                }
                path.addLine(to: CGPoint(x: size.width, y: base))
                context.fill(path, with: .color(Ink.mint.opacity(0.14)))
                context.stroke(path, with: .color(Ink.mint), lineWidth: 1.5)
            }.frame(height: 48).well().accessibilityLabel("Brush falloff")
            control("Radius · m", $editor.brush.radius, 0.5...256, logarithmic: true)
            control("Falloff", $editor.brush.falloff, 0...1)
            switch editor.brush.action {
            case .raise, .lower:
                control("Height · m", $editor.brush.height, 0.01...100, logarithmic: true)
                help("Hold Shift to reverse the brush. Height is the change at the center of a single stamp.")
            case .flatten:
                Toggle("Sample height at stroke start", isOn: $editor.brush.sampleElevation)
                    .toggleStyle(.switch).controlSize(.mini)
                if !editor.brush.sampleElevation {
                    number("Elevation · m", editor.brush.elevation) { editor.brush.elevation = min(1024, max(-1024, $0)) }
                }
                help("Drag to cut a level surface. Turn sampling off to use the same elevation for every stroke.")
            case .smooth:
                control("Blend", $editor.brush.blend, 0.01...1)
                help("Blend the surface toward nearby heights to soften ridges and seams.")
            case .clear:
                control("Removal", $editor.brush.removal, 0.01...1)
                help("Remove trees, shrubs and grass for roads or buildings. Rocks and elevation stay in place.")
            case .paint:
                presetMenu
                Picker("Palette", selection: $editor.brush.biome.kind) {
                    ForEach(TerrainBiome.Kind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                control("Weight", $editor.brush.removal, 0.01...1)
                if editor.brush.biome.kind != .natural {
                    number("Seed", Double(editor.brush.biome.seed)) {
                        editor.brush.biome.seed = Int(min(Double(Int32.max), max(0, $0.rounded())))
                    }
                    control("Density", $editor.brush.biome.density, 0...1)
                    control("Slope ° ≤", $editor.brush.biome.maxSlope, 0...90)
                    number("Min Y · m", editor.brush.biome.altitude.x) {
                        editor.brush.biome.altitude.x = max(-1024, min(editor.brush.biome.altitude.y, $0))
                    }
                    number("Max Y · m", editor.brush.biome.altitude.y) {
                        editor.brush.biome.altitude.y = min(1024, max(editor.brush.biome.altitude.x, $0))
                    }
                    control("Min wet", Binding(get: { editor.brush.biome.moisture.x }, set: {
                        editor.brush.biome.moisture.x = min(editor.brush.biome.moisture.y, $0)
                    }), 0...1)
                    control("Max wet", Binding(get: { editor.brush.biome.moisture.y }, set: {
                        editor.brush.biome.moisture.y = max(editor.brush.biome.moisture.x, $0)
                    }), 0...1)
                }
                help("Drag to blend vegetation. Natural restores the original mix. The cursor reads local moisture and slope.")
            case .exclude:
                help("Reserve a lot. Excludes plants, rocks and street placement without changing the grade.")
            case .path:
                EmptyView()
            }
    }

    private var presetMenu: some View {
        let history = editor.game.terrainEdits
        let indices = history.indices.filter { i in
            guard let rule = history[i].biome else { return false }
            return i == 0 || history[i - 1].biome != rule
        }
        return Menu("Reuse a painted rule") {
            ForEach(indices, id: \.self) { i in
                if let biome = history[i].biome {
                    Button("#\(i) · \(biome.kind.rawValue.capitalized) · Seed \(biome.seed)") {
                        editor.brush.biome = biome
                    }
                }
            }
        }.controlSize(.small).disabled(indices.isEmpty)
    }

    private func help(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
    }

    private func control(_ label: String, _ binding: Binding<Double>, _ bounds: ClosedRange<Double>,
                         logarithmic: Bool = false) -> some View {
        let low = logarithmic ? log2(bounds.lowerBound) : bounds.lowerBound
        let high = logarithmic ? log2(bounds.upperBound) : bounds.upperBound
        return HStack(spacing: 7) {
            Text(label).foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            Slider(value: Binding(get: {
                logarithmic ? log2(binding.wrappedValue) : binding.wrappedValue
            }, set: { v in
                let value = logarithmic ? exp2(v) : v
                binding.wrappedValue = min(bounds.upperBound, max(bounds.lowerBound, (value * 100).rounded() / 100))
            }), in: low...high).controlSize(.small).accessibilityLabel(label)
            NumberField(value: binding.wrappedValue) { value in
                binding.wrappedValue = min(bounds.upperBound, max(bounds.lowerBound, value))
            }.frame(width: NumberField.sliderWidth(for: binding.wrappedValue, min: 64))
        }
    }
}
#endif
