#if os(macOS)
import Meridian
import SwiftUI

/// The pins of a cloth, rope or soft body: a mode in which the viewport picks
/// its particles, buttons that hold the picked ones in place, make them follow
/// another object or one of its joints, attach them to a dynamic body or let
/// them go, and the list of pins.
struct PinFields: View {
    @ObservedObject var editor: Editor
    let item: Entity
    @Binding var refused: String?
    /// What the picked points follow or attach to. Nil holds them in place.
    @State private var target: String?
    @State private var joint: String?

    var body: some View {
        let picking = editor.pinTarget == item.id, pins = item.deformable?.pins ?? []
        Divider()
        HStack {
            Text("Pins").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.muted)
            Spacer()
            Button(picking ? "Done" : "Pick points") { editor.togglePinMode() }
                .disabled(editor.playing)
                .help(picking ? "Go back to selecting objects in the viewport."
                      : "Click points in the viewport, or drag a box around them. Shift adds; Command toggles.")
        }
        if picking { tools }
        ForEach(Array(pins.enumerated()), id: \.offset) { index, pin in
            HStack(spacing: 6) {
                Image(systemName: pin.attach == true ? "link" : pin.to == nil ? "pin.fill" : "arrow.triangle.turn.up.right.circle")
                    .foregroundStyle(pin.attach == true ? Color.teal : Color.orange).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(PinRules.target(pin)).lineLimit(1).truncationMode(.middle)
                    Text(points(pin)).font(.caption).foregroundStyle(Ink.muted)
                }
                Spacer(minLength: 0)
                GlyphButton("trash", "Remove this pin") { refused = editor.removePin(index) }
            }
        }
        if pins.isEmpty && !picking {
            Text("Nothing holds it: it falls freely.").font(.system(size: 11)).foregroundStyle(Ink.muted)
        }
    }

    private func points(_ pin: DeformablePin) -> String {
        guard let layout = editor.game.deformableLayout(item.id) else { return "" }
        let count = PinRules.particles(of: pin, layout: layout).count
        return count == 1 ? "1 point" : "\(count.formatted()) points"
    }

    @ViewBuilder private var tools: some View {
        let picked = editor.physicsTools.picked
        HStack {
            Text(picked.isEmpty ? "No points picked" : picked.count == 1 ? "1 point picked" : "\(picked.count.formatted()) points picked")
                .foregroundStyle(Ink.muted)
            Spacer()
            if let ends = RopeRules.ends(item) {
                Button("Start") { editor.pickParticles([ends.start], mode: .replace) }.help("Pick the rope's first point.")
                Button("End") { editor.pickParticles([ends.end], mode: .replace) }.help("Pick the rope's last point.")
            }
        }
        HStack {
            Button("Pin in place") { refused = editor.pinPicked() }
                .help("Hold the picked points where they are now, in the object's own frame.")
            Button("Release") { refused = editor.releasePicked() }.help("Let the picked points go from every pin.")
        }.disabled(picked.isEmpty)
        let targets = PinRules.targets(for: item.id, in: editor.game)
        choice("Target", value: target, options: targets, fallback: "None", labelWidth: 50) { id in
            target = id
            joint = nil
        }.help("The object the picked points follow or attach to.")
        let joints = PinRules.joints(of: target, in: editor.game)
        if !joints.isEmpty {
            choice("Joint", value: joint, options: joints, fallback: "Whole object", labelWidth: 50) { joint = $0 }
                .help("Follow one joint of the rigged model as it is animated.")
        }
        HStack {
            Button("Pin to target") { refused = editor.pinPicked(to: target, joint: joint) }
                .help("The picked points follow the target without pulling on it.")
            Button("Attach to target") { refused = editor.pinPicked(to: target, attach: true) }
                .disabled(joint != nil)
                .help("Tie the picked points to a dynamic body both ways: the body carries them and they pull on it.")
        }.disabled(picked.isEmpty || target == nil)
    }
}

/// A whole-number row laid out like the section's other settings.
@MainActor private func whole(_ label: String, _ value: Int, set: Bool = true, update: @escaping (Double) -> Void) -> some View {
    HStack(spacing: 6) {
        Text(label).foregroundStyle(set ? Ink.text : Ink.muted)
        Spacer(minLength: 4)
        NumberField(value: Double(value), fieldLabel: label, update: update).frame(width: 92)
        Color.clear.frame(width: 16, height: 22)
    }
}

/// A rope's own fields: its segments, length and sides, and the points of
/// its path in the world, each of which can be moved, added after or removed.
struct RopeFields: View {
    @ObservedObject var editor: Editor
    let item: Entity
    @Binding var refused: String?

    var body: some View {
        if let path = item.deformable?.rope, let world = editor.game.worldEntity(item.id) {
            whole("Segments", path.segments) { v in
                guard let count = Int(exactly: v), (1...RopeRules.segmentLimit).contains(count) else {
                    refused = "Segments is a whole number from 1 to \(RopeRules.segmentLimit.formatted())."
                    return
                }
                refused = editor.changeRope("segments") { RopeRules.resegmenting($0, to: count) }
            }.help("Links along the rope. More bends more smoothly and costs more.")
            HStack(spacing: 6) {
                Text("Length · m").foregroundStyle(path.length == nil ? Ink.muted : Ink.text)
                Spacer(minLength: 4)
                NumberField(value: path.length ?? RopeRules.length(of: path), fieldLabel: "Length · m") { v in
                    guard v >= RopeRules.length(of: path) * (1 - 1e-9), v <= RopeRules.length(of: path) * 8 else {
                        refused = String(format: "A rope's length is from its path's, %.4g m, to 8 times that.", RopeRules.length(of: path))
                        return
                    }
                    refused = editor.changeRope("length") { RopeRules.length($0, v <= RopeRules.length(of: path) ? nil : v) }
                }.frame(width: 92)
                Button { refused = editor.changeRope { RopeRules.length($0, nil) } } label: {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 10)).foregroundStyle(Ink.muted)
                        .frame(width: 16, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).opacity(path.length == nil ? 0 : 1).disabled(path.length == nil)
                    .help("Pull it taut: as long as its path")
            }.help("Longer than the path, the rope hangs in a sag between its points.")
            whole("Sides", path.sides ?? 8, set: path.sides != nil) { v in
                guard let count = Int(exactly: v), (3...32).contains(count) else {
                    refused = "A rope is drawn with 3 to 32 sides."
                    return
                }
                refused = editor.changeRope("sides") { RopeRules.sides($0, count) }
            }.help("Sides of the tube it is drawn as. It does not change how it moves.")
            Text("Path points · m, in the world. Drag the rings in the viewport.")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            let points = RopeRules.points(world)
            ForEach(points.indices, id: \.self) { i in
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { axis in
                        NumberField(value: points[i][axis], axis: axis, fieldLabel: "Point \(i + 1)") { v in
                            var moved = points[i]
                            moved[axis] = v
                            refused = editor.changeRope { RopeRules.moving($0, world: world, point: i, to: moved) }
                        }
                    }
                    GlyphButton("plus", "Add a point after this one") {
                        refused = editor.changeRope { RopeRules.inserting($0, after: i) }
                    }.disabled(points.count >= RopeRules.pointLimit)
                    GlyphButton("minus", "Remove this point") {
                        refused = editor.changeRope { RopeRules.removing($0, point: i) }
                    }.disabled(points.count <= 2)
                }
            }
        }
    }
}
#endif
