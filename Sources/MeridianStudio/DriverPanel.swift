#if os(macOS)
import Foundation
import Meridian
import SwiftUI

extension Editor {
    var sortedDrivers: [PropertyDriver] {
        (game.drivers ?? []).sorted { $0.name < $1.name }
    }

    func toggleDrivers() {
        focusViewport()
        finishGesture()
        showingDrivers.toggle()
        if showingDrivers {
            showingDirector = false
            showingCompositor = false
            showingMission = false
            showingMaterials = false
        }
        if tool == .sculpt { tool = .move }
    }

    func driverEvaluations() -> [String: DriverEvaluation] {
        let seq = (showingDirector || (showingTimeline && sequence != nil)) ? sequenceName : nil
        let tick = seq != nil ? sequenceTick : nil
        let list = (try? game.evaluateDrivers(sequence: seq, tick: tick)) ?? []
        return Dictionary(uniqueKeysWithValues: list.map { ($0.name, $0) })
    }

    func validateDriverDraft(_ driver: PropertyDriver) -> String? {
        do {
            try game.validateDriver(driver)
            return nil
        } catch {
            return String(describing: error)
        }
    }

    func saveDriver(_ driver: PropertyDriver, label: String? = nil) {
        edit(label ?? "Edit driver \(driver.name)") { try $0.setDriver(driver) }
    }

    func removeDriver(_ name: String) {
        edit("Remove driver \(name)") { try $0.removeDriver(name) }
    }

    func toggleDriverEnabled(_ name: String, _ enabled: Bool) {
        guard var driver = sortedDrivers.first(where: { $0.name == name }) else { return }
        driver.enabled = enabled ? nil : false
        saveDriver(driver, label: enabled ? "Enable driver \(name)" : "Disable driver \(name)")
    }

    @discardableResult
    func addDefaultDriver() -> PropertyDriver? {
        let names = Set(sortedDrivers.map(\.name))
        var index = 1
        while names.contains("driver_\(index)") { index += 1 }
        let name = "driver_\(index)"
        guard let targetEntity = posed?.entity ?? entity?.id ?? game.entities.keys.sorted().first else {
            message = "Add an entity before creating a property driver."
            return nil
        }
        let candidates: [(String, Int?)] = [
            ("yaw", nil), ("pitch", nil), ("roll", nil),
            ("position", 1), ("position", 2), ("position", 0),
            ("scale", 0), ("scale", 1), ("scale", 2),
            ("emissionStrength", nil), ("roughness", nil), ("metallic", nil),
        ]
        var chosen: (String, Int?)?
        for cand in candidates {
            let probe = PropertyDriver(
                name: name,
                target: .property(target: .entity(targetEntity), path: cand.0, channel: cand.1),
                variables: [.property("x", target: .entity(targetEntity), path: "position", channel: cand.0 == "position" && cand.1 == 0 ? 1 : 0)],
                expression: "x"
            )
            if (try? game.validateDriver(probe)) != nil {
                chosen = cand
                break
            }
        }
        guard let (path, channel) = chosen else {
            message = "No free default property channel left on \(targetEntity)."
            return nil
        }
        let sourceCh = (path == "position" && channel == 0) ? 1 : 0
        let driver = PropertyDriver(
            name: name,
            target: .property(target: .entity(targetEntity), path: path, channel: channel),
            variables: [.property("x", target: .entity(targetEntity), path: "position", channel: sourceCh)],
            expression: "x"
        )
        saveDriver(driver, label: "Add driver \(name)")
        return game.drivers?.first { $0.name == name }
    }
}

/// Inspector-column panel for authoring, toggling and inspecting property drivers.
struct DriverPanel: View {
    @ObservedObject var editor: Editor
    @State private var selectedOnly = false

    private var activeEntityID: String? { editor.posed?.entity ?? editor.entity?.id }

    private var visibleDrivers: [PropertyDriver] {
        let all = editor.sortedDrivers
        guard selectedOnly, let id = activeEntityID else { return all }
        return all.filter { $0.references(anyOf: [id]) }
    }

    var body: some View {
        let evals = editor.driverEvaluations()
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "function").foregroundStyle(Ink.mint)
                Text("Drivers").font(.system(size: 13, weight: .semibold))
                Spacer()
                GlyphButton("plus", "Add property driver") { _ = editor.addDefaultDriver() }
                GlyphButton("xmark", "Close drivers", action: editor.toggleDrivers)
            }.padding(.horizontal, 12).frame(height: 42)
            HStack(spacing: 6) {
                Picker("Filter", selection: $selectedOnly) {
                    Text("All").tag(false)
                    Text("Selected").tag(true)
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                    .disabled(activeEntityID == nil && !selectedOnly)
                Spacer(minLength: 4)
                Text("\(visibleDrivers.count)").font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
            }.padding(.horizontal, 12).padding(.bottom, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if visibleDrivers.isEmpty {
                        Text(selectedOnly ? "No drivers reference the selected entity." : "No property drivers yet. Click + to add one.")
                            .font(.system(size: 11)).foregroundStyle(Ink.muted)
                            .padding(.top, 12)
                    } else {
                        ForEach(visibleDrivers, id: \.name) { driver in
                            DriverCard(editor: editor, driver: driver, evaluation: evals[driver.name])
                        }
                    }
                }.padding(12)
            }
        }
    }
}

private struct DriverCard: View {
    @ObservedObject var editor: Editor
    let driver: PropertyDriver
    let evaluation: DriverEvaluation?
    @State private var expressionDraft: String = ""
    @State private var validationError: String?

    private var entityIDs: [String] { editor.game.entities.keys.sorted() }
    private var materialNames: [String] { editor.game.visualMaterials.keys.sorted() }

    private func shapeKeys(for entityID: String) -> [String] {
        guard let mesh = editor.game.entities[entityID]?.mesh else { return [] }
        return editor.game.model(mesh)?.shapeKeyNames ?? []
    }

    private func jointNames(for entityID: String) -> [String] {
        guard let mesh = editor.game.entities[entityID]?.mesh else { return [] }
        return editor.game.model(mesh)?.jointNames ?? []
    }

    private func propertyPaths(for target: AnimationTarget) -> [String] {
        let base = AnimationRegistry.properties(for: target).map(\.path)
        if case .entity(let id) = target {
            return base + shapeKeys(for: id).map(AnimationRegistry.shapeKeyPath)
        }
        return base
    }

    private func commit(_ next: PropertyDriver, label: String? = nil) {
        if let err = editor.validateDriverDraft(next) {
            validationError = err
            return
        }
        validationError = nil
        editor.saveDriver(next, label: label)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Toggle("", isOn: Binding(get: { driver.isEnabled }, set: { on in
                    var next = driver
                    next.enabled = on ? nil : false
                    commit(next, label: on ? "Enable driver \(driver.name)" : "Disable driver \(driver.name)")
                })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Enable \(driver.name)")
                Text(driver.name).font(.system(size: 11, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let ev = evaluation, ev.enabled {
                    Text(String(format: "= %.4g", ev.value))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.mint)
                } else {
                    Text("off").font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                }
                GlyphButton("trash", "Remove driver") { editor.removeDriver(driver.name) }
            }

            targetEditor

            Divider().opacity(0.4)
            HStack {
                Text("Variables").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.muted)
                Spacer()
                Button("+ Var") { addVariable() }.controlSize(.mini)
                    .disabled(driver.variables.count >= PropertyDriver.maximumVariables)
            }
            ForEach(driver.variables.indices, id: \.self) { i in
                variableRow(i, driver.variables[i])
            }

            Divider().opacity(0.4)
            VStack(alignment: .leading, spacing: 3) {
                Text("Expression").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.muted)
                TextField("e.g. clamp(x * 2, 0, 1)", text: $expressionDraft)
                    .textFieldStyle(.plain).font(.system(size: 11, design: .monospaced))
                    .padding(.horizontal, 7).padding(.vertical, 5).well()
                    .onAppear { expressionDraft = driver.expression ?? "" }
                    .onChange(of: driver.expression) { _, newVal in
                        let text = newVal ?? ""
                        if text != expressionDraft { expressionDraft = text }
                    }
                    .onChange(of: expressionDraft) { _, text in
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty {
                            if driver.curve == nil { validationError = "Enter an expression or attach a curve." }
                            else { validationError = nil }
                            return
                        }
                        var probe = driver
                        probe.expression = text
                        validationError = editor.validateDriverDraft(probe)
                    }
                    .onSubmit {
                        var next = driver
                        let trimmed = expressionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        next.expression = trimmed.isEmpty ? nil : expressionDraft
                        commit(next, label: "Driver expression")
                    }
                if let err = validationError {
                    Text(err).font(.system(size: 10)).foregroundStyle(Ink.gold)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            clampEditor

            if let ev = evaluation, ev.enabled, !ev.variables.isEmpty {
                let summary = ev.variables.keys.sorted().map { "\($0)=\(String(format: "%.3g", ev.variables[$0] ?? 0))" }.joined(separator: "  ")
                Text("\(summary)  →  \(String(format: "%.4g", ev.value))")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                    .lineLimit(2).textSelection(.enabled)
            }
        }.padding(8).well().controlSize(.small)
    }

    @ViewBuilder private var targetEditor: some View {
        let targetKindLabel: String = {
            switch driver.target {
            case .property: "Property"
            case .shapeKey: "Shape key"
            case .joint: "Joint"
            }
        }()
        choice("Target", value: targetKindLabel, options: ["Property", "Shape key", "Joint"], optional: false) { pick in
            guard let pick else { return }
            var next = driver
            if pick == "Shape key" {
                let ent = entityIDs.first { !shapeKeys(for: $0).isEmpty } ?? entityIDs.first ?? ""
                let sk = shapeKeys(for: ent).first ?? ""
                guard !sk.isEmpty else { validationError = "No entity with a shape key in this scene."; return }
                next.target = .shapeKey(entity: ent, shapeKey: sk)
            } else if pick == "Joint" {
                let ent = entityIDs.first { !jointNames(for: $0).isEmpty } ?? ""
                let joint = jointNames(for: ent).first ?? ""
                guard !ent.isEmpty, !joint.isEmpty else { validationError = "No rigged entity in this scene."; return }
                next.target = .joint(entity: ent, joint: joint, channel: .rotX)
            } else {
                let ent = entityIDs.first ?? ""
                next.target = .property(target: ent.isEmpty ? .environment : .entity(ent), path: ent.isEmpty ? "fogDensity" : "yaw")
            }
            commit(next, label: "Driver target")
        }
        switch driver.target {
        case .property(let animTarget, let path, let channel):
            animTargetPicker(label: "Subject", value: animTarget) { newTarget in
                let paths = propertyPaths(for: newTarget)
                let nextPath = paths.contains(path) ? path : (paths.first ?? "yaw")
                var next = driver
                next.target = .property(target: newTarget, path: nextPath, channel: nil)
                commit(next, label: "Driver target")
            }
            let paths = propertyPaths(for: animTarget)
            choice("Path", value: path, options: paths.isEmpty ? [path] : paths, optional: false) { pick in
                guard let pick else { return }
                var next = driver
                next.target = .property(target: animTarget, path: pick, channel: nil)
                commit(next, label: "Driver target path")
            }
            if let prop = AnimationRegistry.property(path, on: animTarget), prop.kind.channels > 1 {
                let labels = prop.kind == .color ? ["R (0)", "G (1)", "B (2)"] : ["X (0)", "Y (1)", "Z (2)"]
                let ch = channel ?? 0
                choice("Channel", value: labels[safe: ch] ?? "\(ch)", options: labels, optional: false) { pick in
                    guard let pick, let idx = labels.firstIndex(of: pick) else { return }
                    var next = driver
                    next.target = .property(target: animTarget, path: path, channel: idx == 0 ? nil : idx)
                    commit(next, label: "Driver target channel")
                }
            }
        case .shapeKey(let ent, let key):
            let holders = entityIDs.filter { !shapeKeys(for: $0).isEmpty }
            choice("Entity", value: ent, options: holders.isEmpty ? [ent] : holders, optional: false) { pick in
                guard let pick else { return }
                let nextKey = shapeKeys(for: pick).first ?? key
                var next = driver
                next.target = .shapeKey(entity: pick, shapeKey: nextKey)
                commit(next, label: "Driver target entity")
            }
            let keys = shapeKeys(for: ent)
            choice("Key", value: key, options: keys.isEmpty ? [key] : keys, optional: false) { pick in
                guard let pick else { return }
                var next = driver
                next.target = .shapeKey(entity: ent, shapeKey: pick)
                commit(next, label: "Driver shape key")
            }
        case .joint(let ent, let joint, let channel):
            let rigged = entityIDs.filter { !jointNames(for: $0).isEmpty }
            choice("Entity", value: ent, options: rigged.isEmpty ? [ent] : rigged, optional: false) { pick in
                guard let pick else { return }
                let nextJoint = jointNames(for: pick).first ?? joint
                var next = driver
                next.target = .joint(entity: pick, joint: nextJoint, channel: channel)
                commit(next, label: "Driver target entity")
            }
            let joints = jointNames(for: ent)
            choice("Joint", value: joint, options: joints.isEmpty ? [joint] : joints, optional: false) { pick in
                guard let pick else { return }
                var next = driver
                next.target = .joint(entity: ent, joint: pick, channel: channel)
                commit(next, label: "Driver target joint")
            }
            choice("Channel", value: channel.rawValue, options: DriverJointChannel.allCases.map(\.rawValue), optional: false) { pick in
                guard let pick, let ch = DriverJointChannel(rawValue: pick) else { return }
                var next = driver
                next.target = .joint(entity: ent, joint: joint, channel: ch)
                commit(next, label: "Driver target channel")
            }
        }
    }

    @ViewBuilder private func variableRow(_ i: Int, _ v: DriverVariable) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Entry(value: v.name, numeric: false, fieldLabel: "Variable name") { text in
                    var next = driver
                    next.variables[i].name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    commit(next, label: "Rename variable")
                }.frame(width: 56, height: 22).padding(.horizontal, 4).well()
                Menu(v.kind.rawValue) {
                    ForEach(DriverVariableKind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { switchVariableKind(i, to: kind) }
                    }
                }.fixedSize()
                Spacer()
                if let reading = evaluation?.variables[v.name] {
                    Text(String(format: "%.3g", reading)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                }
                GlyphButton("xmark", "Remove variable") {
                    guard driver.variables.count > 1 else { validationError = "A driver needs at least one variable."; return }
                    var next = driver
                    next.variables.remove(at: i)
                    commit(next, label: "Remove variable")
                }
            }
            switch v.kind {
            case .property:
                let t = v.target ?? .environment
                let p = v.path ?? "fogDensity"
                animTargetPicker(label: "From", value: t) { nt in
                    let paths = propertyPaths(for: nt)
                    var next = driver
                    next.variables[i].target = nt
                    next.variables[i].path = paths.contains(p) ? p : (paths.first ?? "position")
                    next.variables[i].channel = nil
                    commit(next, label: "Variable source")
                }
                let paths = propertyPaths(for: t)
                choice("Path", value: p, options: paths.isEmpty ? [p] : paths, optional: false) { pick in
                    guard let pick else { return }
                    var next = driver
                    next.variables[i].path = pick
                    next.variables[i].channel = nil
                    commit(next, label: "Variable path")
                }
                if let prop = AnimationRegistry.property(p, on: t), prop.kind.channels > 1 {
                    let labels = prop.kind == .color ? ["R (0)", "G (1)", "B (2)"] : ["X (0)", "Y (1)", "Z (2)"]
                    let ch = v.channel ?? 0
                    choice("Ch", value: labels[safe: ch] ?? "\(ch)", options: labels, optional: false) { pick in
                        guard let pick, let idx = labels.firstIndex(of: pick) else { return }
                        var next = driver
                        next.variables[i].channel = idx == 0 ? nil : idx
                        commit(next, label: "Variable channel")
                    }
                }
            case .shapeKey:
                let ent = v.entity ?? ""
                let holders = entityIDs.filter { !shapeKeys(for: $0).isEmpty }
                choice("Entity", value: ent, options: holders.isEmpty ? [ent] : holders, optional: false) { pick in
                    guard let pick else { return }
                    var next = driver
                    next.variables[i].entity = pick
                    next.variables[i].shapeKey = shapeKeys(for: pick).first ?? ""
                    commit(next, label: "Variable entity")
                }
                let keys = shapeKeys(for: ent)
                choice("Key", value: v.shapeKey, options: keys, optional: false) { pick in
                    guard let pick else { return }
                    var next = driver
                    next.variables[i].shapeKey = pick
                    commit(next, label: "Variable shape key")
                }
            case .jointAngle:
                let ent = v.entity ?? ""
                let rigged = entityIDs.filter { !jointNames(for: $0).isEmpty }
                choice("Entity", value: ent, options: rigged.isEmpty ? [ent] : rigged, optional: false) { pick in
                    guard let pick else { return }
                    var next = driver
                    next.variables[i].entity = pick
                    next.variables[i].joint = jointNames(for: pick).first ?? ""
                    commit(next, label: "Variable entity")
                }
                let joints = jointNames(for: ent)
                choice("Joint", value: v.joint, options: joints.isEmpty ? [v.joint ?? ""] : joints, optional: false) { pick in
                    guard let pick else { return }
                    var next = driver
                    next.variables[i].joint = pick
                    commit(next, label: "Variable joint")
                }
                choice("Axis", value: (v.axis ?? .angle).rawValue, options: DriverJointAxis.allCases.map(\.rawValue), optional: false) { pick in
                    guard let pick, let ax = DriverJointAxis(rawValue: pick) else { return }
                    var next = driver
                    next.variables[i].axis = ax
                    commit(next, label: "Variable axis")
                }
            case .distance, .angleBetween:
                poseTargetPicker(label: "A", value: v.a ?? PoseTarget(offset: .zero)) { pt in
                    var next = driver; next.variables[i].a = pt; commit(next, label: "Variable target A")
                }
                poseTargetPicker(label: "B", value: v.b ?? PoseTarget(offset: .zero)) { pt in
                    var next = driver; next.variables[i].b = pt; commit(next, label: "Variable target B")
                }
                if v.kind == .angleBetween {
                    Toggle("Orientation diff", isOn: Binding(get: { v.orientation == true }, set: { on in
                        var next = driver
                        next.variables[i].orientation = on ? true : nil
                        if on { next.variables[i].axisA = nil; next.variables[i].axisB = nil }
                        commit(next, label: "Angle mode")
                    })).toggleStyle(.checkbox)
                }
            }
        }.padding(6).background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 4))
    }

    @ViewBuilder private var clampEditor: some View {
        HStack(spacing: 6) {
            Toggle("Min", isOn: Binding(get: { driver.clampMin != nil }, set: { on in
                var next = driver
                next.clampMin = on ? (driver.clampMax.map { Swift.min(0, $0) } ?? 0) : nil
                commit(next, label: "Clamp min")
            })).toggleStyle(.checkbox)
            if let lo = driver.clampMin {
                NumberField(value: lo, fieldLabel: "Clamp min") { v in
                    var next = driver
                    next.clampMin = v
                    if let hi = next.clampMax, v > hi { next.clampMax = v }
                    commit(next, label: "Clamp min")
                }
            }
            Toggle("Max", isOn: Binding(get: { driver.clampMax != nil }, set: { on in
                var next = driver
                next.clampMax = on ? (driver.clampMin.map { Swift.max(1, $0) } ?? 1) : nil
                commit(next, label: "Clamp max")
            })).toggleStyle(.checkbox)
            if let hi = driver.clampMax {
                NumberField(value: hi, fieldLabel: "Clamp max") { v in
                    var next = driver
                    next.clampMax = v
                    if let lo = next.clampMin, v < lo { next.clampMin = v }
                    commit(next, label: "Clamp max")
                }
            }
        }
    }

    @ViewBuilder private func animTargetPicker(label: String, value: AnimationTarget, update: @escaping (AnimationTarget) -> Void) -> some View {
        let options = entityIDs.map { "entity:\($0)" }
            + (0..<editor.game.environment.lights.count).map { "light:\($0)" }
            + materialNames.map { "material:\($0)" }
            + ["environment", "camera"]
        choice(label, value: value.description, options: options, optional: false) { pick in
            guard let pick, let parsed = AnimationTarget(pick) else { return }
            update(parsed)
        }
    }

    @ViewBuilder private func poseTargetPicker(label: String, value: PoseTarget, update: @escaping (PoseTarget) -> Void) -> some View {
        let options = ["Camera", "Origin"] + entityIDs
        let current = value.camera == true ? "Camera" : (value.entity ?? "Origin")
        choice(label, value: current, options: options, optional: false) { pick in
            guard let pick else { return }
            if pick == "Camera" { update(PoseTarget(camera: true)) }
            else if pick == "Origin" { update(PoseTarget(offset: .zero)) }
            else { update(PoseTarget(entity: pick)) }
        }
        if let ent = value.entity {
            let joints = jointNames(for: ent)
            if !joints.isEmpty {
                choice("\(label) joint", value: value.joint, options: joints, optional: true, fallback: "Entity") { pick in
                    update(PoseTarget(entity: ent, joint: pick))
                }
            }
        }
    }

    private func addVariable() {
        let used = Set(driver.variables.map(\.name))
        var idx = 1
        while used.contains("v\(idx)") { idx += 1 }
        let name = "v\(idx)"
        let fallbackTarget: AnimationTarget = entityIDs.first.map(AnimationTarget.entity) ?? .environment
        let fallbackPath = fallbackTarget == .environment ? "fogDensity" : "position"
        var next = driver
        next.variables.append(.property(name, target: fallbackTarget, path: fallbackPath, channel: 0))
        if next.expression == nil { next.expression = next.variables.map(\.name).joined(separator: " + ") }
        commit(next, label: "Add variable \(name)")
    }

    private func switchVariableKind(_ i: Int, to kind: DriverVariableKind) {
        let name = driver.variables[i].name
        var next = driver
        let firstEnt = entityIDs.first ?? ""
        switch kind {
        case .property:
            next.variables[i] = .property(name, target: firstEnt.isEmpty ? .environment : .entity(firstEnt),
                                          path: firstEnt.isEmpty ? "fogDensity" : "position", channel: 0)
        case .shapeKey:
            guard let ent = entityIDs.first(where: { !shapeKeys(for: $0).isEmpty }),
                  let key = shapeKeys(for: ent).first else {
                validationError = "No entity with a shape key in this scene."
                return
            }
            next.variables[i] = .shapeKey(name, entity: ent, shapeKey: key)
        case .jointAngle:
            guard let ent = entityIDs.first(where: { !jointNames(for: $0).isEmpty }),
                  let joint = jointNames(for: ent).first else {
                validationError = "No rigged entity in this scene."
                return
            }
            next.variables[i] = .jointAngle(name, entity: ent, joint: joint, axis: .angle)
        case .distance:
            let a = firstEnt.isEmpty ? PoseTarget(offset: .zero) : PoseTarget(entity: firstEnt)
            let b = entityIDs.dropFirst().first.map { PoseTarget(entity: $0) } ?? PoseTarget(camera: true)
            next.variables[i] = .distance(name, a: a, b: b)
        case .angleBetween:
            let a = firstEnt.isEmpty ? PoseTarget(offset: .zero) : PoseTarget(entity: firstEnt)
            let b = entityIDs.dropFirst().first.map { PoseTarget(entity: $0) } ?? PoseTarget(camera: true)
            next.variables[i] = .angleBetween(name, a: a, b: b)
        }
        commit(next, label: "Variable kind")
    }
}
#endif
