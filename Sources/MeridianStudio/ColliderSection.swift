#if os(macOS)
import Meridian
import SwiftUI

/// The collider part of "Motion & collision": the shape, only the settings
/// that shape takes, what the engine built from the mesh, and the reason when
/// it refuses a shape.
struct ColliderSection: View {
    @ObservedObject var editor: Editor
    let item: Entity
    /// The last change the engine refused, shown until another succeeds.
    @State private var refused: String?
    @State private var retrySolid = false

    private func attempt(_ reason: String?) { refused = reason }

    var body: some View {
        let shape = item.body?.shape ?? .box, settings = item.body?.collider
        let titles = Meridian.Body.Shape.allCases.map(ColliderRules.title)
        VStack(alignment: .leading, spacing: 7) {
            choice("Collider", value: ColliderRules.title(shape), options: titles, optional: false) { title in
                guard let next = Meridian.Body.Shape.allCases.first(where: { ColliderRules.title($0) == title }) else { return }
                attempt(editor.setCollider(next))
                retrySolid = false
                if next == .concave, refused != nil,
                   case .poorFit? = editor.game.colliderFault(for: ColliderRules.changing(item, to: next)) {
                    retrySolid = true
                }
            }.help("Concave solid fits convex pieces to a closed mesh. Triangle mesh keeps the actual sheet for kinematic bodies.")
            if let reason = refused ?? ColliderRules.refusal(item, in: editor.game) {
                Label(reason, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(Ink.gold)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if retrySolid {
                Menu("Retry with up to 32 pieces") {
                    ForEach(ColliderSettings.Quality.allCases, id: \.self) { level in
                        Button(level.rawValue.capitalized) {
                            attempt(editor.setCollider(.concave, settings: ColliderSettings(parts: 32, quality: level)))
                            retrySolid = refused != nil
                        }
                    }
                }
            }
            if ColliderRules.takesAxis(shape) {
                HStack {
                    Text("Long axis").foregroundStyle(Ink.muted)
                    Spacer()
                    Picker("Long axis", selection: Binding(get: { settings?.axis ?? .y }, set: { axis in
                        attempt(editor.setColliderSetting { $0.axis = axis })
                    })) {
                        ForEach(ColliderSettings.Axis.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 111)
                }.help("The object's own axis the \(shape.rawValue) lies along. Its length is the scale on that axis.")
            }
            if shape == .concave {
                let quality = settings?.quality ?? .balanced
                Picker("Fit", selection: Binding(get: { quality }, set: { next in
                    attempt(editor.setColliderSetting { $0.quality = next })
                })) {
                    ForEach(ColliderSettings.Quality.allCases, id: \.self) { level in
                        Text("\(level.rawValue.capitalized) · \(Int(level.tolerance * 100))%").tag(level)
                    }
                }.help("Maximum volume difference. The fit also checks how far the pieces fill openings or miss the surface.")
            }
            if ColliderRules.takesCorners(shape) {
                let corners = settings?.vertices ?? (shape == .concave ? ColliderSettings.solidVertices : ColliderSettings.defaultVertices)
                Stepper("Corners at most · \(corners)", value: Binding(get: { corners }, set: { count in
                    attempt(editor.setColliderSetting { $0.vertices = count })
                }), in: ColliderSettings.vertexBudget)
                .help("More corners follow a curved mesh more closely and cost more to collide.")
            }
            if ColliderRules.takesPieces(shape) {
                let parts = settings?.parts ?? (shape == .concave ? ColliderSettings.solidParts : ColliderSettings.defaultParts)
                Stepper("Pieces at most · \(parts)", value: Binding(get: { parts }, set: { count in
                    attempt(editor.setColliderSetting { $0.parts = count })
                }), in: ColliderSettings.partBudget)
                .help("The mesh is cut into up to this many convex pieces, fewer when more would not fit it better.")
            }
            if ColliderRules.takesSides(shape) {
                Toggle("Collide from both sides", isOn: Binding(get: { settings?.twoSided == true }, set: { on in
                    attempt(editor.setColliderSetting { $0.twoSided = on })
                })).help("Off: bodies behind a face pass through it, which lets them leave a closed mesh.")
            }
            ForEach(ColliderRules.summary(item, in: editor.game), id: \.self) { line in
                Text(line).font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
            }
            Toggle("Show colliders in the viewport", isOn: Binding(get: { editor.physicsTools.showColliders },
                                                                    set: { editor.physicsTools.showColliders = $0 }))
                .help("Draw the collision shape of the selected bodies as wireframe, also while playing.")
        }.controlSize(.small)
            .onChange(of: item.body?.shape) { refused = nil; retrySolid = false }
            .onChange(of: item.id) { refused = nil; retrySolid = false }
    }
}
#endif
