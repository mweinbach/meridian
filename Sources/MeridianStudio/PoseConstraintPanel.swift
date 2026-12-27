#if os(macOS)
import Meridian
import SwiftUI

/// Chain IK, aim, copy-transform and rotation-limit constraints of the edited stack.
struct PoseConstraintPanel: View {
    @ObservedObject var editor: Editor
    @State private var showBake = false
    @State private var first = 0
    @State private var last = 0
    @State private var takeName = ""
    @State private var replacing = false
    @State private var selectedOnly = false

    var body: some View {
        let list = editor.editedStack.constraints ?? []
        ForEach(list.indices, id: \.self) { i in constraint(i, list[i]) }
        HStack(spacing: 6) {
            Menu("Add") {
                ForEach(PoseConstraintKind.allCases, id: \.self) { kind in Button(kind.title) { editor.addPoseConstraint(kind) } }
            }.fixedSize().disabled(editor.editedBones.isEmpty).help("Constrain the active bone; rotation limits take every selected bone")
            Spacer()
            Button("Bake to keys…") {
                first = 0
                last = editor.poseBakeEnd
                takeName = ""
                replacing = false
                selectedOnly = list.isEmpty
                showBake = true
            }.disabled(list.isEmpty && editor.editedBones.isEmpty).popover(isPresented: $showBake) { bakeForm }
        }.controlSize(.small)
        ForEach(editor.editedStack.bakes, id: \.title) { take in
            HStack(spacing: 5) {
                Button(take.title) { editor.selectPoseBake(take) }.lineLimit(1).truncationMode(.tail)
                    .help("Select this take’s bones and sequence keys")
                Text("\(take.from)–\(take.to)").monospacedDigit()
                Spacer()
                GlyphButton(take.muted == true ? "speaker.slash" : "speaker.wave.2", take.muted == true ? "Unmute" : "Mute") {
                    editor.mutePoseBake(take.title, muted: take.muted != true)
                }
                Menu {
                    Button("Replace from live pose…") {
                        takeName = take.title
                        first = take.from
                        last = take.to
                        selectedOnly = false
                        replacing = true
                        showBake = true
                    }
                    Button("Remove take") { editor.removePoseBake(named: take.title) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
            }.controlSize(.small).help(take.joints.map(\.joint).joined(separator: ", "))
        }
    }

    private var bakeForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(replacing ? "Replace \(takeName)" : "Bake pose take").font(.headline)
            if !replacing { TextField("Take name (optional)", text: $takeName) }
            HStack {
                Text("From")
                TextField("First tick", value: $first, format: .number.grouping(.never))
                Text("Through")
                TextField("Last tick", value: $last, format: .number.grouping(.never))
            }
            Toggle("Selected bones only (\(editor.editedBones.count))", isOn: $selectedOnly)
            Text(replacing ? "Record live motion over this take’s keys. Keep its bones or use the current selection."
                           : "Both ticks are included. Each bone can belong to one take at a time.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { showBake = false }
                Button(replacing ? "Replace" : "Bake") {
                    showBake = false
                    editor.bakePoseConstraints(from: first, through: last, name: takeName.isEmpty ? nil : takeName,
                                               joints: selectedOnly ? editor.editedBones : nil, replace: replacing)
                }.disabled(first < 0 || last < first || (editor.poseStackTarget == .sequence && last > editor.poseBakeEnd)
                    || (selectedOnly && editor.editedBones.isEmpty))
            }
        }.frame(width: 260).padding()
    }

    @ViewBuilder private func constraint(_ i: Int, _ c: PoseConstraint) -> some View {
        let joints = editor.presentedRig()?.names ?? []
        VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                Text(c.kind.title).font(.system(size: 11, weight: .semibold))
                Text(c.joint.map(PoseLane.short) ?? (c.kind == .limitRotation ? "" : "Entity")).foregroundStyle(Ink.muted).lineLimit(1)
                Spacer()
                if c.joint != nil, c.target?.offset != nil {
                    GlyphButton("scope", "Move the target to the bone as posed now") { editor.snapConstraintTarget(i) }
                }
                GlyphButton("trash", "Remove constraint") { editor.removePoseConstraint(i) }
            }
            HStack(spacing: 6) {
                Text("Influence").foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
                let value = c.influence?.value(at: editor.stackTick) ?? 1
                Slider(value: Binding(get: { value }, set: { editor.setConstraintInfluence(i, $0) }), in: 0...1) { changing in
                    if changing { editor.beginGesture() } else { editor.finishGesture() }
                }.controlSize(.small).accessibilityLabel("Influence")
                Text(String(format: "%.2f", value)).font(.system(size: 11, design: .monospaced)).frame(width: 36)
                WeightKey(keyed: editor.hasStackKey(c.influence), hint: "Key the influence at the playhead") { editor.setConstraintInfluence(i, value, key: true) }
            }
            switch c.kind {
            case .chain:
                choice("Root", value: c.root, options: c.joint.map { editor.presentedRig()?.ancestors(of: $0) ?? [] } ?? [], optional: false) { root in
                    editor.updatePoseConstraint(i, "Chain root") { $0.root = root }
                }
                target(i, c)
                Toggle("Pole", isOn: Binding(get: { c.pole != nil }, set: { on in
                    let rig = editor.presentedRig()
                    let chain = c.joint.flatMap { tip in c.root.map { root in (rig?.ancestors(of: tip) ?? []).reversed().drop { $0 != root } + [tip] } } ?? []
                    let pole = Editor.bendPole(chain.compactMap { rig?[$0] })
                    editor.updatePoseConstraint(i, on ? "Add pole" : "Remove pole") { $0.pole = on ? pole.map { PoseTarget(offset: $0) } : nil }
                })).disabled(c.pole == nil && c.root == c.joint)
                number("Iterations", Double(c.iterations ?? 16)) { v in editor.updatePoseConstraint(i, "Iterations") { $0.iterations = min(64, max(1, Int(v))) } }
            case .aim:
                target(i, c)
            case .copyTransform:
                target(i, c)
                HStack {
                    Toggle("Location", isOn: Binding(get: { c.position != false }, set: { on in editor.updatePoseConstraint(i, "Copy location") { $0.position = on ? nil : false } }))
                    Toggle("Rotation", isOn: Binding(get: { c.rotation != false }, set: { on in editor.updatePoseConstraint(i, "Copy rotation") { $0.rotation = on ? nil : false } }))
                }
            case .limitRotation:
                ForEach((c.limits ?? []).indices, id: \.self) { n in limit(i, n, c.limits![n]) }
                choice("Add", value: nil, options: joints.filter { j in !(c.limits ?? []).contains { $0.joint == j } }, fallback: "Bone…") { joint in
                    guard let joint else { return }
                    editor.updatePoseConstraint(i, "Limit \(PoseLane.short(joint))") {
                        $0.limits = ($0.limits ?? []) + [JointLimit(joint: joint, min: [-.pi / 4, -.pi / 4, -.pi / 4], max: [.pi / 4, .pi / 4, .pi / 4])]
                    }
                }
            case .childOf:
                target(i, c)
                HStack {
                    Toggle("Loc", isOn: Binding(get: { c.position != false }, set: { on in editor.updatePoseConstraint(i, "ChildOf location") { $0.position = on ? nil : false } }))
                    Toggle("Rot", isOn: Binding(get: { c.rotation != false }, set: { on in editor.updatePoseConstraint(i, "ChildOf rotation") { $0.rotation = on ? nil : false } }))
                    Toggle("Scale", isOn: Binding(get: { c.scale != false }, set: { on in editor.updatePoseConstraint(i, "ChildOf scale") { $0.scale = on ? nil : false } }))
                }
                if let inv = c.inverse {
                    let o = inv.translation
                    Text(String(format: "Offset %.3f, %.3f, %.3f", o.x, o.y, o.z))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                }
                HStack(spacing: 6) {
                    Button("Set Inverse") { editor.setConstraintInverse(i) }
                        .help("Compute the exact inverse offset so enabling this constraint does not pop")
                    Button("Switch Space Here") { editor.switchConstraintSpace(i) }
                        .help("Switch to this parent at the playhead with zero pop and key competing influences")
                }.controlSize(.small)
            case .copyScale:
                target(i, c)
                let mask = c.axes ?? [true, true, true]
                HStack {
                    ForEach(0..<3, id: \.self) { axis in
                        Toggle(["X", "Y", "Z"][axis], isOn: Binding(get: { mask[safe: axis] ?? true }, set: { on in
                            editor.updatePoseConstraint(i, "Copy scale axis") {
                                var next = $0.axes ?? [true, true, true]
                                next[axis] = on
                                if next.contains(true) { $0.axes = next == [true, true, true] ? nil : next }
                            }
                        }))
                    }
                }
            case .limitLocation:
                boundsEditor(i, c, isScale: false)
            case .limitScale:
                boundsEditor(i, c, isScale: true)
            case .floor:
                let entities = editor.game.entities.keys.sorted().filter { $0 != editor.posed?.entity }
                choice("Plane", value: c.target?.entity ?? "World", options: ["World"] + entities, optional: false) { pick in
                    guard let pick else { return }
                    editor.updatePoseConstraint(i, "Floor target") { $0.target = pick == "World" ? nil : PoseTarget(entity: pick) }
                }
                let cardinals = ["+X", "-X", "+Y", "-Y", "+Z", "-Z"]
                choice("Axis", value: floorAxisLabel(c.axis), options: cardinals, optional: false) { pick in
                    guard let pick, let vec = PoseConstraint.cardinalAxis(pick) else { return }
                    editor.updatePoseConstraint(i, "Floor axis") { $0.axis = vec == V3(0, 1, 0) ? nil : vec }
                }
                number("Offset · m", c.floorOffset ?? 0) { v in
                    editor.updatePoseConstraint(i, "Floor offset") { $0.floorOffset = v == 0 ? nil : v }
                }
            case .followPath:
                let curves = editor.game.shapes.keys.sorted().filter { editor.game.shapes[$0]?.curve?.splines.isEmpty == false }
                choice("Curve", value: c.curve, options: curves.isEmpty ? [c.curve ?? ""] : curves, optional: false) { pick in
                    guard let pick, !pick.isEmpty else { return }
                    editor.updatePoseConstraint(i, "Path curve") { $0.curve = pick }
                }
                let entities = editor.game.entities.keys.sorted().filter { $0 != editor.posed?.entity }
                choice("Anchor", value: c.target?.entity ?? "World", options: ["World"] + entities, optional: false) { pick in
                    guard let pick else { return }
                    editor.updatePoseConstraint(i, "Path anchor") { $0.target = pick == "World" ? nil : PoseTarget(entity: pick) }
                }
                HStack(spacing: 6) {
                    Text("Offset").foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
                    let off = c.offset?.value(at: editor.stackTick) ?? 0
                    Slider(value: Binding(get: { Swift.min(1, Swift.max(0, off)) }, set: { editor.setConstraintOffset(i, $0) }), in: 0...1) { changing in
                        if changing { editor.beginGesture() } else { editor.finishGesture() }
                    }.controlSize(.small).accessibilityLabel("Path offset")
                    Text(String(format: "%.2f", off)).font(.system(size: 11, design: .monospaced)).frame(width: 36)
                    WeightKey(keyed: editor.hasStackKey(c.offset), hint: "Key the path offset at the playhead") { editor.setConstraintOffset(i, off, key: true) }
                }
                HStack {
                    Toggle("Follow curve", isOn: Binding(get: { c.followCurve != false }, set: { on in editor.updatePoseConstraint(i, "Follow curve") { $0.followCurve = on ? nil : false } }))
                    Toggle("Loop", isOn: Binding(get: { c.loop == true }, set: { on in editor.updatePoseConstraint(i, "Loop path") { $0.loop = on ? true : nil } }))
                }
            case .copyLocation, .copyRotation:
                target(i, c)
                copyAxisEditor(i, c)
            case .limitDistance:
                target(i, c)
                number("Dist · m", c.distance ?? 1.0) { v in
                    editor.updatePoseConstraint(i, "Limit distance") { $0.distance = Swift.max(0, v) }
                }
                choice("Mode", value: (c.limitMode ?? .inside).rawValue,
                       options: LimitDistanceMode.allCases.map(\.rawValue), optional: false) { pick in
                    guard let pick, let mode = LimitDistanceMode(rawValue: pick) else { return }
                    editor.updatePoseConstraint(i, "Distance mode") { $0.limitMode = mode == .inside ? nil : mode }
                }
            case .dampedTrack:
                target(i, c)
                choice("Track", value: c.trackAxis ?? "+Y",
                       options: PoseConstraint.cardinalAxisLabels, optional: false) { pick in
                    guard let pick else { return }
                    editor.updatePoseConstraint(i, "Track axis") { $0.trackAxis = pick == "+Y" ? nil : pick }
                }
            case .stretchTo:
                target(i, c)
                HStack(spacing: 4) {
                    Toggle("Rest", isOn: Binding(get: { c.restLength != nil }, set: { on in
                        editor.updatePoseConstraint(i, "Rest length") { $0.restLength = on ? 1.0 : nil }
                    })).toggleStyle(.checkbox)
                    if let rl = c.restLength {
                        NumberField(value: rl, fieldLabel: "Rest length m") { v in
                            editor.updatePoseConstraint(i, "Rest length") { $0.restLength = Swift.max(1e-4, v) }
                        }
                    } else {
                        Text("Auto").font(.system(size: 10)).foregroundStyle(Ink.muted)
                    }
                    Spacer()
                }
                choice("Volume", value: (c.volumeMode ?? .xz).rawValue,
                       options: StretchVolumeMode.allCases.map(\.rawValue), optional: false) { pick in
                    guard let pick, let mode = StretchVolumeMode(rawValue: pick) else { return }
                    editor.updatePoseConstraint(i, "Volume mode") { $0.volumeMode = mode == .xz ? nil : mode }
                }
                number("Variation", c.volumeVariation ?? 1.0) { v in
                    editor.updatePoseConstraint(i, "Volume variation") {
                        let clamped = Swift.min(100, Swift.max(0, v))
                        $0.volumeVariation = clamped == 1.0 ? nil : clamped
                    }
                }
                HStack(spacing: 4) {
                    Toggle("Min", isOn: Binding(get: { c.bulgeMin != nil }, set: { on in
                        editor.updatePoseConstraint(i, "Bulge min") { $0.bulgeMin = on ? 0.5 : nil }
                    })).toggleStyle(.checkbox)
                    if let lo = c.bulgeMin {
                        NumberField(value: lo, fieldLabel: "Bulge min") { v in
                            editor.updatePoseConstraint(i, "Bulge min") {
                                let clamped = Swift.min(1e4, Swift.max(1e-4, v))
                                $0.bulgeMin = $0.bulgeMax.map { Swift.min(clamped, $0) } ?? clamped
                            }
                        }
                    }
                    Toggle("Max", isOn: Binding(get: { c.bulgeMax != nil }, set: { on in
                        editor.updatePoseConstraint(i, "Bulge max") { $0.bulgeMax = on ? 2.0 : nil }
                    })).toggleStyle(.checkbox)
                    if let hi = c.bulgeMax {
                        NumberField(value: hi, fieldLabel: "Bulge max") { v in
                            editor.updatePoseConstraint(i, "Bulge max") {
                                let clamped = Swift.min(1e4, Swift.max(1e-4, v))
                                $0.bulgeMax = $0.bulgeMin.map { Swift.max(clamped, $0) } ?? clamped
                            }
                        }
                    }
                }
            case .splineIK:
                let curves = editor.game.shapes.keys.sorted().filter { editor.game.shapes[$0]?.curve?.splines.isEmpty == false }
                choice("Curve", value: c.curve, options: curves.isEmpty ? [c.curve ?? ""] : curves, optional: false) { pick in
                    guard let pick, !pick.isEmpty else { return }
                    editor.updatePoseConstraint(i, "Spline IK curve") { $0.curve = pick }
                }
                let maxDepth = c.joint.map { 1 + (editor.presentedRig()?.ancestors(of: $0).count ?? 0) } ?? 1
                let cap = Swift.min(PoseConstraint.maximumSplineChain, Swift.max(1, maxDepth))
                number("Chain", Double(c.chainLength ?? 1)) { v in
                    editor.updatePoseConstraint(i, "Chain length") {
                        $0.chainLength = Swift.min(cap, Swift.max(1, Int(v.rounded())))
                    }
                }
                choice("Y scale", value: (c.yScaleMode ?? .fitCurve).rawValue,
                       options: SplineYScaleMode.allCases.map(\.rawValue), optional: false) { pick in
                    guard let pick, let mode = SplineYScaleMode(rawValue: pick) else { return }
                    editor.updatePoseConstraint(i, "Y scale mode") { $0.yScaleMode = mode == .fitCurve ? nil : mode }
                }
                Toggle("Even divisions", isOn: Binding(get: { c.evenDivisions == true }, set: { on in
                    editor.updatePoseConstraint(i, "Even divisions") { $0.evenDivisions = on ? true : nil }
                }))
            }
        }.padding(8).well()
    }

    /// A point target, or a joint of this or another entity.
    @ViewBuilder private func target(_ i: Int, _ c: PoseConstraint) -> some View {
        let joints = editor.presentedRig()?.names ?? []
        let entities = editor.game.entities.keys.sorted().filter { $0 != editor.posed?.entity }
        choice("Target", value: c.target?.joint.map(PoseLane.short) ?? c.target?.entity ?? "Point", options: ["Point"] + joints.map(PoseLane.short) + entities, optional: false) { pick in
            guard let pick else { return }
            editor.updatePoseConstraint(i, "Constraint target") { constraint in
                if pick == "Point" { constraint.target = PoseTarget(offset: editor.presentedRig()?[constraint.joint ?? ""]?.tail ?? .zero) }
                else if let joint = joints.first(where: { PoseLane.short($0) == pick }) { constraint.target = PoseTarget(joint: joint) }
                else { constraint.target = PoseTarget(entity: pick) }
            }
        }
        if let point = c.target?.offset, c.target?.entity == nil, c.target?.joint == nil {
            vector("Point · world", point) { axis, v in
                var p = point; p[axis] = v
                editor.updatePoseConstraint(i, "Constraint target") { $0.target?.offset = p }
            }
        }
    }

    @ViewBuilder private func limit(_ i: Int, _ n: Int, _ l: JointLimit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(PoseLane.short(l.joint)).font(.system(size: 11, weight: .medium))
                Spacer()
                GlyphButton("xmark", "Remove limit") {
                    editor.updatePoseConstraint(i, "Remove limit") { c in c.limits?.remove(at: n); if c.limits?.isEmpty == true { c.limits = nil } }
                }
            }
            ForEach(0..<3, id: \.self) { axis in
                HStack(spacing: 5) {
                    Text(["Yaw", "Pitch", "Roll"][axis]).font(.system(size: 10)).foregroundStyle(Ink.axes[axis]).frame(width: 34, alignment: .leading)
                    NumberField(value: (l.min[axis] * 180 / .pi).rounded(), fieldLabel: "Minimum °") { v in set(i, n, axis, min: v) }
                    NumberField(value: (l.max[axis] * 180 / .pi).rounded(), fieldLabel: "Maximum °") { v in set(i, n, axis, max: v) }
                }
            }
        }
    }

    private func set(_ i: Int, _ n: Int, _ axis: Int, min low: Double? = nil, max high: Double? = nil) {
        editor.updatePoseConstraint(i, "Rotation limit") { c in
            guard var l = c.limits?[safe: n] else { return }
            if let low { l.min[axis] = Swift.min(Swift.max(-360, low), l.max[axis] * 180 / .pi) * .pi / 180 }
            if let high { l.max[axis] = Swift.max(Swift.min(360, high), l.min[axis] * 180 / .pi) * .pi / 180 }
            c.limits?[n] = l
        }
    }

    private func floorAxisLabel(_ axis: V3?) -> String {
        let v = normalized(axis ?? V3(0, 1, 0))
        if v.x > 0.7 { return "+X" }
        if v.x < -0.7 { return "-X" }
        if v.y < -0.7 { return "-Y" }
        if v.z > 0.7 { return "+Z" }
        if v.z < -0.7 { return "-Z" }
        return "+Y"
    }

    @ViewBuilder private func copyAxisEditor(_ i: Int, _ c: PoseConstraint) -> some View {
        let ux = c.useX ?? true, uy = c.useY ?? true, uz = c.useZ ?? true
        HStack(spacing: 6) {
            Text("Use").foregroundStyle(Ink.muted).frame(width: 36, alignment: .leading)
            Toggle("X", isOn: Binding(get: { ux }, set: { on in
                guard on || uy || uz else { return }
                editor.updatePoseConstraint(i, "Copy axis X") { $0.useX = on ? nil : false }
            }))
            Toggle("Y", isOn: Binding(get: { uy }, set: { on in
                guard on || ux || uz else { return }
                editor.updatePoseConstraint(i, "Copy axis Y") { $0.useY = on ? nil : false }
            }))
            Toggle("Z", isOn: Binding(get: { uz }, set: { on in
                guard on || ux || uy else { return }
                editor.updatePoseConstraint(i, "Copy axis Z") { $0.useZ = on ? nil : false }
            }))
        }
        HStack(spacing: 6) {
            Text("Invert").foregroundStyle(Ink.muted).frame(width: 36, alignment: .leading)
            Toggle("X", isOn: Binding(get: { c.invertX == true }, set: { on in
                editor.updatePoseConstraint(i, "Invert axis X") { $0.invertX = on ? true : nil }
            }))
            Toggle("Y", isOn: Binding(get: { c.invertY == true }, set: { on in
                editor.updatePoseConstraint(i, "Invert axis Y") { $0.invertY = on ? true : nil }
            }))
            Toggle("Z", isOn: Binding(get: { c.invertZ == true }, set: { on in
                editor.updatePoseConstraint(i, "Invert axis Z") { $0.invertZ = on ? true : nil }
            }))
        }
        Toggle("Offset", isOn: Binding(get: { c.useOffset == true }, set: { on in
            editor.updatePoseConstraint(i, "Copy offset") { $0.useOffset = on ? true : nil }
        }))
        choice("Owner", value: (c.ownerSpace ?? .world).rawValue,
               options: ConstraintSpace.allCases.map(\.rawValue), optional: false) { pick in
            guard let pick, let sp = ConstraintSpace(rawValue: pick) else { return }
            editor.updatePoseConstraint(i, "Owner space") { $0.ownerSpace = sp == .world ? nil : sp }
        }
        choice("Target sp", value: (c.targetSpace ?? .world).rawValue,
               options: ConstraintSpace.allCases.map(\.rawValue), optional: false) { pick in
            guard let pick, let sp = ConstraintSpace(rawValue: pick) else { return }
            editor.updatePoseConstraint(i, "Target space") { $0.targetSpace = sp == .world ? nil : sp }
        }
    }

    @ViewBuilder private func boundsEditor(_ i: Int, _ c: PoseConstraint, isScale: Bool) -> some View {
        let fallbackMin = isScale ? [0.5, 0.5, 0.5] : [-1.0, -1.0, -1.0]
        let fallbackMax = isScale ? [2.0, 2.0, 2.0] : [1.0, 1.0, 1.0]
        Toggle("Minimum", isOn: Binding(get: { c.min != nil }, set: { on in
            editor.updatePoseConstraint(i, "Limit minimum") {
                if on { $0.min = fallbackMin }
                else if $0.max != nil { $0.min = nil }
            }
        }))
        if let lo = c.min, lo.count == 3 {
            vector("Min", D3(lo[0], lo[1], lo[2])) { axis, v in
                editor.updatePoseConstraint(i, "Limit minimum") {
                    var next = $0.min ?? fallbackMin
                    let clamped = isScale ? Swift.max(1e-4, v) : v
                    next[axis] = $0.max.map { Swift.min(clamped, $0[axis]) } ?? clamped
                    $0.min = next
                }
            }
        }
        Toggle("Maximum", isOn: Binding(get: { c.max != nil }, set: { on in
            editor.updatePoseConstraint(i, "Limit maximum") {
                if on { $0.max = fallbackMax }
                else if $0.min != nil { $0.max = nil }
            }
        }))
        if let hi = c.max, hi.count == 3 {
            vector("Max", D3(hi[0], hi[1], hi[2])) { axis, v in
                editor.updatePoseConstraint(i, "Limit maximum") {
                    var next = $0.max ?? fallbackMax
                    let clamped = isScale ? Swift.max(1e-4, v) : v
                    next[axis] = $0.min.map { Swift.max(clamped, $0[axis]) } ?? clamped
                    $0.max = next
                }
            }
        }
    }
}
#endif
