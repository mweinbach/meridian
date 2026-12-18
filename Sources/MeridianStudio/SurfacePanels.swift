#if os(macOS)
import Meridian
import SwiftUI

struct TextureDimensions: View {
    let texture: Texture2D

    var body: some View {
        if let level = texture.levels.first {
            let bytes = ByteCountFormatter.string(fromByteCount: Int64(texture.storageByteCount), countStyle: .memory)
            Text(verbatim: "\(level.width)×\(level.height)")
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted).fixedSize()
                .help("\(level.width) × \(level.height) pixels · Mip levels \(texture.levels.count) · \(bytes) CPU storage")
        }
    }
}

/// Inspector counts come from immutable source buffers, without posing the
/// model or building draw lists, even when the selected asset has millions of faces.
struct ModelGeometrySummary {
    var vertices = 0, triangles = 0, coarsestTriangles = 0, reducedParts = 0

    init(_ model: Model) {
        for part in model.parts {
            let mesh = part.mesh
            vertices += mesh.vertexCount
            triangles += mesh.indexCount / 3
            coarsestTriangles += (mesh.detailLevels.last?.mesh ?? mesh).indices.count / 3
            if !mesh.detailLevels.isEmpty { reducedParts += 1 }
        }
    }
}

struct ModelGeometryPanel<Footer: View>: View {
    let model: Model
    let footer: Footer

    init(model: Model, @ViewBuilder footer: () -> Footer) {
        self.model = model
        self.footer = footer()
    }

    var body: some View {
        let summary = ModelGeometrySummary(model)
        GroupPanel("Geometry", "square.3.layers.3d") {
            LabeledContent("Model parts", value: model.parts.count.formatted())
            LabeledContent("Vertices", value: summary.vertices.formatted())
            LabeledContent("Triangles", value: summary.triangles.formatted())
            if summary.reducedParts > 0 {
                if model.parts.count == 1, let part = model.parts.first {
                    LabeledContent("Detail levels", value: (part.mesh.detailLevels.count + 1).formatted())
                } else {
                    LabeledContent("Parts with lower detail", value: summary.reducedParts.formatted())
                }
                LabeledContent("Coarsest triangles", value: summary.coarsestTriangles.formatted())
                    .help("Total with every part at its coarsest available level. The renderer selects detail by projected size.")
            }
            footer
        }.monospacedDigit()
    }
}

extension ModelGeometryPanel where Footer == EmptyView {
    init(model: Model) { self.init(model: model) { EmptyView() } }
}

struct WallPanel: View {
    @ObservedObject var editor: Editor
    let wall: Fracture

    var body: some View {
        GroupPanel("Breakable wall", "rectangle.split.3x3") {
            layout
            HStack(spacing: 10) {
                count("Columns", wall.columns, other: wall.rows) { value in editor.modify { $0.fracture?.columns = value } }
                count("Rows", wall.rows, other: wall.columns) { value in editor.modify { $0.fracture?.rows = value } }
            }.disabled(wall.isDamaged)
            if wall.isDamaged {
                Text("Undo damage before changing the grid.").font(.system(size: 11)).foregroundStyle(Ink.gold)
            }
            number("Strength", Double(wall.strength)) { value in
                editor.modify { $0.fracture?.strength = Float(min(1e6, max(0.001, value))) }
            }
            number("Density · kg/m³", Double(wall.density)) { value in
                editor.modify { $0.fracture?.density = Float(min(1e6, max(0.001, value))) }
            }
            HStack {
                Button(action: editor.testWall) {
                    Label("Test in Play", systemImage: "play.fill").foregroundStyle(Ink.mint)
                }.help("Frame this wall in Fly mode. Aim with the center reticle and press G. Esc restores your scene.")
                Spacer()
                Button("Make solid") { editor.modify { $0.fracture = nil } }
                    .disabled(wall.isDamaged).help("Convert to a solid cube without fractures")
            }.controlSize(.small)
            Text("G damages the wall under the pointer. In Play, aim at the center of the view instead; Esc discards the damage.")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
        GroupPanel("Impact tool", "scope", expanded: false) {
            number("Radius · m", editor.impactRadius) { value in
                if value > 0 && value <= 1e9 { editor.impactRadius = value }
                else { editor.message = "Impact radius must be positive and at most 1 billion metres." }
            }
            number("Energy", Double(editor.impactEnergy)) { value in
                if Float(value) > 0 && value <= 1e6 { editor.impactEnergy = Float(value) }
                else { editor.message = "Impact energy must be positive and at most 1 million." }
            }
        }
    }

    private var layout: some View {
        Canvas { context, size in
            let width = size.width / CGFloat(wall.columns), height = size.height / CGFloat(wall.rows)
            let gap = min(1, min(width, height) * 0.12)
            for row in 0..<wall.rows {
                for column in 0..<wall.columns {
                    let damage = wall.damage?[row * wall.columns + column] ?? 0
                    if damage == 1 { continue }
                    let rect = CGRect(x: CGFloat(column) * width, y: CGFloat(wall.rows - 1 - row) * height,
                                      width: width, height: height).insetBy(dx: gap, dy: gap)
                    let tint = damage == 0 ? Ink.mint : Ink.gold
                    context.fill(Path(roundedRect: rect, cornerRadius: gap), with: .color(tint.opacity(0.72 - Double(damage) * 0.48)))
                }
            }
        }.padding(6).frame(height: 78).well().accessibilityLabel("Wall fracture grid, damaged cells in gold")
    }

    private func count(_ title: String, _ value: Int, other: Int, update: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(Ink.muted)
            NumberField(value: Double(value)) { v in
                let limit = min(32, 512 / other)
                guard let n = Int(exactly: v), (1...limit).contains(n) else {
                    editor.message = "\(title) must be a whole number from 1 to \(limit). A wall holds up to 512 blocks."
                    return
                }
                update(n)
            }
        }
    }
}

extension UVMapping {
    static let blendHelp = "Fades each projection into the next where the surface turns from one to the other. At 0 they meet in a hard line."

    /// Only a box has directions to blend, so another projection drops it.
    mutating func project(_ mode: Projection) {
        projection = mode
        if mode != .box { blend = 0 }
    }
}

struct MappingPanel: View {
    let editor: Editor
    let mapping: UVMapping

    var body: some View {
        GroupPanel("UV mapping", "square.grid.3x3", expanded: editor.entity?.uv != nil) {
            choice("Project", value: mapping.projection.rawValue, options: UVMapping.Projection.allCases.map(\.rawValue), optional: false) { name in
                if let name, let mode = UVMapping.Projection(rawValue: name) { change { $0.project(mode) } }
            }
            coordinates("Scale", mapping.scale) { axis, v in change { $0.scale[axis] = v } }
            coordinates("Offset", mapping.offset) { axis, v in change { $0.offset[axis] = v } }
            number("Rotation · °", Double(mapping.rotation) * 180 / .pi) { v in change { $0.rotation = Float(v * .pi / 180) } }
            if mapping.projection == .box {
                factorSlider(editor, "Blend", mapping.blend, maximum: UVMapping.blendRange.upperBound, label: "Box projection blend") { v in change { $0.blend = v } }
                    .help(UVMapping.blendHelp)
            }
            HStack {
                Text(description).font(.system(size: 10)).foregroundStyle(Ink.muted)
                Spacer()
                Button("Reset") { editor.modify { $0.uv = nil } }.controlSize(.small).disabled(editor.entity?.uv == nil)
            }
        }
    }

    private var description: String {
        switch mapping.projection {
        case .original: editor.entity?.isFluid == true ? "Liquid surface · local XZ metres" : "Use mesh coordinates"
        case .box: mapping.blends ? "By normal · 1 repeat per metre" : "Per face · 1 repeat per metre"
        case .planar: "XZ plane · 1 repeat per metre"
        case .cylindrical: "Y axis · seam at −Z"
        }
    }

    private func coordinates(_ title: String, _ values: V2, set: @escaping (Int, Float) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
            ForEach(0..<2, id: \.self) { axis in
                NumberField(value: Double(values[axis]), axis: axis, labels: ["U", "V"]) { set(axis, Float($0)) }
            }
        }
    }

    private func change(_ edit: (inout UVMapping) -> Void) {
        var next = editor.entity?.uv ?? UVMapping()
        edit(&next)
        guard next.isValid else { editor.message = "Check the UV values. Scale must be nonzero on both axes."; return }
        editor.modify { $0.uv = next == UVMapping() ? nil : next }
    }
}
#endif
