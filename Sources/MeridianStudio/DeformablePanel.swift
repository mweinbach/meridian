#if os(macOS)
import Meridian
import SwiftUI

/// The inspector's section for a cloth, rope or soft body: what the object
/// simulates as, only the settings that kind takes, what the engine reports,
/// a way to try it, and its pins. A refused change is explained beside the
/// controls and leaves the scene as it was.
struct DeformablePanel: View {
    @ObservedObject var editor: Editor
    let item: Entity
    /// The last change the engine refused, shown until another succeeds.
    @State private var refused: String?

    static func shows(_ item: Entity, in game: Game) -> Bool { DeformableRules.offered(item, in: game) }

    private func attempt(_ reason: String?) { refused = reason }

    var body: some View {
        let settings = item.deformable
        GroupPanel(settings?.kind == .rope ? "Rope" : "Cloth and soft body", "wind", expanded: settings != nil) {
            kindRow(settings?.kind)
            if let reason = refused ?? DeformableRules.refusal(item, in: editor.game) {
                Label(reason, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(Ink.gold)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let settings {
                if settings.kind == .rope { RopeFields(editor: editor, item: item, refused: $refused) }
                ForEach(DeformableRules.fields(settings.kind), id: \.key) { field in
                    if field.key == "stiffness" { firmness(field, settings) } else { row(field, settings) }
                }
                Toggle("Collide with the world", isOn: Binding(get: { settings.collisions != false }, set: { on in
                    attempt(editor.setDeformableSwitch { $0.collisions = on })
                })).help("Off: it passes through colliders, terrain and bodies.")
                Toggle("Collide with itself", isOn: Binding(get: { settings.selfCollision == true }, set: { on in
                    attempt(editor.setDeformableSwitch { $0.selfCollision = on })
                })).help("Keeps a folding cloth or a piling rope out of itself. Costs about five times as much.")
                Toggle("Collide with other deformables", isOn: Binding(get: { settings.collideOthers == true }, set: { on in
                    attempt(editor.setDeformableSwitch { $0.collideOthers = on })
                })).help("Two-way collision and friction with other deformables that also turn this on.")
                if settings.kind == .soft {
                    DisclosureGroup("Soft-body damping") {
                        Toggle("Mass-independent shape", isOn: Binding(get: { settings.shapeCompliance != nil }, set: { on in
                            let f = DeformableRules.shapeCompliance
                            attempt(editor.setDeformableField(f, on ? f.defaults(settings.kind) : nil))
                        })).help("Replaces firmness with XPBD shape compliance (m/N) independent of mass and substeps.")
                        if settings.shapeCompliance != nil {
                            row(DeformableRules.shapeCompliance, settings, width: 76)
                        }
                        ForEach(DeformableRules.softDampingFields, id: \.key) { field in
                            row(field, settings, width: 76)
                        }
                    }
                }
                DisclosureGroup("Plasticity & tearing") {
                    if settings.kind != .rope {
                        Toggle("Plastic deformation", isOn: Binding(get: { settings.plasticYield != nil }, set: { on in
                            let f = DeformableRules.plasticYield
                            attempt(editor.setDeformableField(f, on ? f.defaults(settings.kind) : nil))
                        })).help("Lets strain above the yield threshold stay permanently in the rest shape.")
                        if settings.plasticYield != nil || settings.plasticRate != nil || settings.plasticLimit != nil {
                            ForEach(DeformableRules.plasticityFields(settings.kind), id: \.key) { field in
                                row(field, settings, width: 76)
                            }
                        }
                    }
                    if settings.kind != .soft {
                        Toggle("Tearable", isOn: Binding(get: { settings.tearStrain != nil }, set: { on in
                            let f = DeformableRules.tearStrain
                            attempt(editor.setDeformableField(f, on ? f.defaults(settings.kind) : nil))
                        })).help("Splits cloth vertices or snaps rope links once tensile strain passes the threshold.")
                        if settings.tearStrain != nil {
                            row(DeformableRules.tearStrain, settings, width: 76)
                        }
                    }
                }
                report
                PinFields(editor: editor, item: item, refused: $refused)
            }
        }
        .controlSize(.small)
        .onChange(of: item.deformable?.kind) { refused = nil }
        // Pin mode belongs to the object it was entered on; selecting another ends it.
        .onDisappear { if editor.physicsTools.pinning == item.id { editor.physicsTools.pinning = nil } }
    }

    @ViewBuilder private func kindRow(_ kind: Deformable.Kind?) -> some View {
        let kinds: [Deformable.Kind?] = kind == .rope ? [nil, .rope] : [nil, .cloth, .soft]
        choice("Simulate as", value: DeformableRules.title(kind), options: kinds.map(DeformableRules.title),
               optional: false, labelWidth: 74) { title in
            guard let next = kinds.first(where: { DeformableRules.title($0) == title }), next != kind else { return }
            attempt(editor.setDeformableKind(next))
        }.help("Cloth is made from any mesh; a soft body from a closed one. A plain object is not simulated.")
    }

    /// A number with its unit. Unset, it shows the default in grey; set, a
    /// button beside it returns it to the default.
    private func row(_ field: DeformableRules.Field, _ settings: Deformable, width: CGFloat = 92) -> some View {
        let value = field.value(settings), fallback = field.defaults(settings.kind)
        return HStack(spacing: 6) {
            Text(field.label).foregroundStyle(value == nil ? Ink.muted : Ink.text).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            NumberField(value: value ?? fallback, fieldLabel: field.label) { v in
                attempt(editor.setDeformableField(field, v))
            }.frame(width: width)
            reset(field, set: value != nil)
        }.help(field.help + " Default " + DeformableRules.shown(fallback) + ".")
    }

    private func firmness(_ field: DeformableRules.Field, _ settings: Deformable) -> some View {
        let value = field.value(settings) ?? field.defaults(settings.kind)
        return HStack(spacing: 6) {
            Text(field.label).foregroundStyle(field.value(settings) == nil ? Ink.muted : Ink.text).lineLimit(1)
                .frame(width: 60, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { attempt(editor.setDeformableField(field, ($0 * 100).rounded() / 100)) }),
                   in: 0...1) { changing in
                if changing { editor.beginGesture() } else { editor.finishGesture() }
            }.accessibilityLabel(field.label)
            Text(String(format: "%.2f", value)).font(.system(size: 11, design: .monospaced)).frame(width: 32)
            reset(field, set: field.value(settings) != nil)
        }.help(field.help + " Default 0.25.")
    }

    @ViewBuilder private func reset(_ field: DeformableRules.Field, set: Bool) -> some View {
        if set {
            Button { attempt(editor.setDeformableField(field, nil)) } label: {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 10)).foregroundStyle(Ink.muted)
                    .frame(width: 16, height: 22).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Back to the default").accessibilityLabel("Reset \(field.label)")
        } else {
            Color.clear.frame(width: 16, height: 22)
        }
    }

    @ViewBuilder private var report: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(DeformableRules.summary(item.id, in: editor.game), id: \.self) { line in
                Text(line).font(.caption.monospacedDigit()).foregroundStyle(Ink.muted).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
        HStack {
            if editor.testingPhysics {
                Button("Stop the test") { editor.stopPhysicsPreview(apply: false) }
                    .help("End the test. The scene, and this shape, are as they were before it.")
            } else {
                Button("Test physics", action: editor.testPhysics).disabled(editor.playing || editor.loadingScene != nil)
                    .help("Run the simulation from here without changing the scene. Stop puts everything back.")
            }
            Spacer()
            Button("Reset to rest shape", action: editor.resetDeformableShape)
                .help("Put the particles back in the rest shape at the object's place.")
        }
        Toggle("Show thickness in the viewport", isOn: Binding(get: { editor.physicsTools.showColliders },
                                                              set: { editor.physicsTools.showColliders = $0 }))
            .help("Outline how far it keeps from what it touches, with the colliders, also while playing.")
    }
}
#endif
