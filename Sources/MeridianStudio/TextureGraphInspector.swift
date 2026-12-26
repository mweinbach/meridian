#if os(macOS)
import Meridian
import SwiftUI

/// Right-hand inspector showing either the selected node's typed parameters or Graph Settings.
struct TextureGraphInspector: View {
    @ObservedObject var state: TextureGraphEditorState
    private static let sizePresets = [64, 128, 256, 512, 1024, 2048, 4096, 8192]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let id = state.primarySelection,
                   id != TextureGraphLayout.outputNodeID,
                   let node = state.graph.nodes[id] {
                    nodeInspector(id: id, node: node)
                } else {
                    graphSettingsInspector()
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Selected Node

    @ViewBuilder
    private func nodeInspector(id: String, node: TextureNode) -> some View {
        let entry = TextureGraphCatalog.entry(for: node.kind)
        let accent = entry?.category.color ?? Ink.mint
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 8, height: 8)
                Text(entry?.category.rawValue ?? "Node")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.9)
                    .textCase(.uppercase)
                    .foregroundStyle(accent)
                Spacer()
                Text(node.kind)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Ink.muted)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Ink.inset, in: RoundedRectangle(cornerRadius: 4))
            }
            Entry(value: id, numeric: false, fieldLabel: "Node name") { next in
                state.renameNode(id, to: next)
            }
            .padding(.horizontal, 8).frame(height: 27).well()
            .id("rename-\(id)")
            if let summary = entry?.spec.summary, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Ink.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if let error = state.nodeErrors[id] {
            banner(error, symbol: "exclamationmark.triangle.fill", color: Color(red: 0.96, green: 0.36, blue: 0.36))
        }
        if let seam = state.seams.first(where: { $0.hasPrefix("\(id):") }) {
            banner(seam, symbol: "scissors", color: Ink.gold)
        }

        if let spec = entry?.spec, !spec.inputs.isEmpty {
            Divider()
            Text("Parameters").panelHeading()
            VStack(alignment: .leading, spacing: 9) {
                ForEach(spec.inputs) { port in
                    portControl(nodeID: id, port: port, value: node.inputs[port.name])
                }
            }
        }

        Divider()
        HStack(spacing: 6) {
            Button {
                state.duplicateSelection()
            } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity).frame(height: 26)
            }
            .buttonStyle(.plain)
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.border))

            Button {
                state.deleteNodes([id])
            } label: {
                Label("Delete", systemImage: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(red: 0.96, green: 0.45, blue: 0.45))
                    .frame(maxWidth: .infinity).frame(height: 26)
            }
            .buttonStyle(.plain)
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.border))
        }
    }

    @ViewBuilder
    private func portControl(nodeID: String, port: TexturePortSpec, value: TextureValue?) -> some View {
        let label = TextureGraphCatalog.prettyTitle(port.name)
        if port.kind.isWireable, let source = state.wireReference(in: nodeID, port: port.name) {
            wiredChipRow(label: label, source: source, missing: state.graph.nodes[source] == nil) {
                if state.graph.nodes[source] != nil { state.selectOnly(source) }
            } disconnect: {
                state.disconnect(node: nodeID, port: port.name)
            }
        } else {
            switch port.kind {
            case .number(let fallback, let minVal, let maxVal):
                let current = numericValue(value) ?? Double(fallback)
                scalarSlider(label: label, value: current, range: Double(minVal)...Double(maxVal),
                             sliderRange: softRange(min: Double(minVal), max: Double(maxVal), fallback: Double(fallback)),
                             note: port.note) { next in
                    state.setInput(.number(next), on: nodeID, port: port.name, recordUndo: false)
                } commit: { next in
                    let clamped = min(max(next, Double(minVal)), Double(maxVal))
                    state.setInput(.number(clamped), on: nodeID, port: port.name, recordUndo: true)
                }
            case .whole(let fallback, let minVal, let maxVal):
                let current = Int((numericValue(value) ?? Double(fallback)).rounded())
                wholeControl(label: label, portName: port.name, value: current, range: minVal...maxVal, note: port.note) { next in
                    let clamped = min(max(next, minVal), maxVal)
                    state.setInput(.number(Double(clamped)), on: nodeID, port: port.name, recordUndo: true)
                }
            case .pair(let dx, let dy, let minVal, let maxVal, let whole):
                let (cx, cy) = pairValue(value, fallbackX: Double(dx), fallbackY: Double(dy))
                pairControl(label: label, portName: port.name, x: cx, y: cy, range: Double(minVal)...Double(maxVal),
                            whole: whole, note: port.note) { nx, ny in
                    let rx = whole ? nx.rounded() : nx
                    let ry = whole ? ny.rounded() : ny
                    let cx = min(max(rx, Double(minVal)), Double(maxVal))
                    let cy = min(max(ry, Double(minVal)), Double(maxVal))
                    state.setInput(.list([.number(cx), .number(cy)]), on: nodeID, port: port.name)
                }
            case .choice(let options):
                let current = choiceValue(value) ?? (options.first ?? "")
                if options == ["false", "true"] {
                    HStack {
                        Text(label).foregroundStyle(Ink.muted)
                        Spacer()
                        Toggle("", isOn: Binding(get: { current == "true" }, set: {
                            state.setInput(.text($0 ? "true" : "false"), on: nodeID, port: port.name)
                        }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    }.help(port.note)
                } else {
                    choice(label, value: current, options: options, optional: false, labelWidth: 74) { picked in
                        if let picked { state.setInput(.text(picked), on: nodeID, port: port.name) }
                    }.help(port.note)
                }
            case .colourField:
                colorControl(label: label, value: value ?? .text("#808080")) { next in
                    state.setInput(next, on: nodeID, port: port.name)
                }
            case .scalarField(let fallback):
                let current = numericValue(value) ?? Double(fallback ?? 0.5)
                scalarSlider(label: label, value: current, range: -100...100,
                             sliderRange: 0...max(1, ceil(abs(current))), note: port.note) { next in
                    state.setInput(.number(next), on: nodeID, port: port.name, recordUndo: false)
                } commit: { next in
                    state.setInput(.number(next), on: nodeID, port: port.name, recordUndo: true)
                }
            case .field(let fallback):
                let effective = value ?? fallback ?? .number(0)
                let isColor = effective.linearRGB != nil
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(label).foregroundStyle(Ink.muted).lineLimit(1)
                        Spacer()
                        HStack(spacing: 1) {
                            modePill("Val", active: !isColor) {
                                state.setInput(.number(Double(effective.linearRGB?.x ?? Float(numericValue(effective) ?? 0))),
                                               on: nodeID, port: port.name)
                            }
                            modePill("Col", active: isColor) {
                                let v = Float(numericValue(effective) ?? 0.5)
                                let hex = TextureGraphCatalog.hex(fromLinear: SIMD3(v, v, v))
                                state.setInput(.text(hex), on: nodeID, port: port.name)
                            }
                        }
                    }
                    if isColor {
                        colorControl(label: nil, value: effective) { next in
                            state.setInput(next, on: nodeID, port: port.name)
                        }
                    } else {
                        let current = numericValue(effective) ?? 0
                        scalarSlider(label: nil, value: current, range: -1000...1000,
                                     sliderRange: min(0, floor(current))...max(1, ceil(current)), note: port.note) { next in
                            state.setInput(.number(next), on: nodeID, port: port.name, recordUndo: false)
                        } commit: { next in
                            state.setInput(.number(next), on: nodeID, port: port.name, recordUndo: true)
                        }
                    }
                }
            case .stops:
                rampStopsControl(value: value) { next in
                    state.setInput(next, on: nodeID, port: port.name)
                }
            }
        }
    }

    // MARK: - Graph Settings

    @ViewBuilder
    private func graphSettingsInspector() -> some View {
        Text("Graph Settings").panelHeading()

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Name").foregroundStyle(Ink.muted).frame(width: 64, alignment: .leading)
                Entry(value: state.name, numeric: false, fieldLabel: "Graph name") { next in
                    let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                    if TextureGraphEditorState.validGraphName(trimmed) { state.name = trimmed }
                }
                .padding(.horizontal, 8).frame(height: 25).well()
            }
            .disabled(state.isPaintFill)

            HStack(spacing: 6) {
                Text("Size").foregroundStyle(Ink.muted).frame(width: 64, alignment: .leading)
                sizeMenu(label: "Width", value: state.graph.width) { w in
                    state.updateGraphSettings {
                        $0.width = w
                        if state.isPaintFill { $0.height = w }
                    }
                }
                if !state.isPaintFill {
                    Text("×").foregroundStyle(Ink.muted)
                    sizeMenu(label: "Height", value: state.graph.height) { h in
                        state.updateGraphSettings { $0.height = h }
                    }
                }
            }

            HStack(spacing: 6) {
                Text("Seed").foregroundStyle(Ink.muted).frame(width: 64, alignment: .leading)
                Entry(value: "\(state.graph.seed)", numeric: true, fieldLabel: "Seed") { text in
                    if let parsed = UInt32(text.trimmingCharacters(in: .whitespaces)) {
                        state.updateGraphSettings { $0.seed = parsed }
                    }
                }
                .padding(.horizontal, 8).frame(height: 25).well()
                GlyphButton("die.face.5", "Randomize seed") {
                    state.updateGraphSettings { $0.seed = UInt32.random(in: 1...999_999) }
                }
            }

            if !state.isPaintFill { mapSettings }
        }

        outputSettings
        if !state.isPaintFill { bakeSettings }
    }

    @ViewBuilder private var mapSettings: some View {
        Group {
            let strength = Double(state.graph.normalStrength ?? 1)
            scalarSlider(label: "Normals", value: strength, range: 0...64, sliderRange: 0...8,
                         note: "Normal strength derived from height (default 1)") { next in
                state.updateGraphSettings(recordUndo: false) { $0.normalStrength = Float(next) }
            } commit: { next in
                let clamped = min(max(next, 0), 64)
                state.updateGraphSettings(recordUndo: true) { $0.normalStrength = clamped == 1 ? nil : Float(clamped) }
            }

            HStack(spacing: 6) {
                Text("EXR").foregroundStyle(Ink.muted).frame(width: 64, alignment: .leading)
                exrToggle("height")
                exrToggle("emission")
                Spacer()
            }

            choice("Surface", value: state.graph.surface?.rawValue,
                   options: FootstepSurface.allCases.map(\.rawValue), optional: true, fallback: "None", labelWidth: 64) { picked in
                state.updateGraphSettings { $0.surface = picked.flatMap(FootstepSurface.init(rawValue:)) }
            }

            choice("Physics", value: state.graph.physicalMaterial,
                   options: state.editor?.physicalMaterialKeys ?? [], optional: true, fallback: "None", labelWidth: 64) { picked in
                state.updateGraphSettings { $0.physicalMaterial = picked }
            }
        }
    }

    @ViewBuilder private var outputSettings: some View {
        if let error = state.validationError {
            banner(error, symbol: "exclamationmark.triangle.fill", color: Color(red: 0.96, green: 0.36, blue: 0.36))
        }
        if !state.seams.isEmpty {
            banner("Seams: \(state.seams.joined(separator: "; "))", symbol: "scissors", color: Ink.gold)
        }

        Divider()
        Text("Outputs").panelHeading()
        VStack(alignment: .leading, spacing: 5) {
            ForEach(TextureGraph.outputNames, id: \.self) { map in
                outputRow(map)
            }
        }
    }

    @ViewBuilder private var bakeSettings: some View {
        Divider()
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Create / update material on bake", isOn: $state.createMaterialOnBake)
                .font(.system(size: 11))
                .toggleStyle(.checkbox)
            if let root = state.editor?.root {
                Text("Folder: \(TextureGraphEditorState.texturesBase(for: root))/\(state.name)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Ink.muted)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    @ViewBuilder
    private func outputRow(_ map: String) -> some View {
        let value = state.graph.outputs[map]
        let tone = TextureGraphCatalog.wireTone(forGraphOutput: map).color
        HStack(spacing: 6) {
            Circle().fill(value != nil ? tone : Ink.muted.opacity(0.35)).frame(width: 6, height: 6)
            Text(map).font(.system(size: 11)).foregroundStyle(value != nil ? Ink.text : Ink.muted)
                .frame(width: 68, alignment: .leading)
            if let source = TextureGraphCatalog.referenceName(in: value) {
                Button {
                    if state.graph.nodes[source] != nil { state.selectOnly(source) }
                } label: {
                    Text(source).font(.system(size: 10.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 6).frame(height: 20)
                        .background(tone.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(tone)
                }.buttonStyle(.plain)
                Spacer(minLength: 0)
                Button { state.disconnect(node: TextureGraphLayout.outputNodeID, port: map) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.muted)
                }.buttonStyle(.plain).help("Disconnect \(map)")
            } else if let value {
                if let rgb = value.linearRGB {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(.sRGBLinear, red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z)))
                        .frame(width: 18, height: 12)
                    Text(TextureGraphCatalog.hex(fromLinear: rgb))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                } else if case .number(let x) = value {
                    Text(TextureGraphCatalog.formatNumber(x))
                        .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Ink.muted)
                }
                Spacer(minLength: 0)
                Button { state.setOutput(nil, for: map) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.muted)
                }.buttonStyle(.plain).help("Clear \(map)")
            } else {
                Text("unconnected").font(.system(size: 10)).foregroundStyle(Ink.muted.opacity(0.55))
                Spacer()
            }
        }
    }

    private func sizeMenu(label: String, value: Int, set: @escaping (Int) -> Void) -> some View {
        Menu {
            ForEach(Self.sizePresets.filter { !state.isPaintFill || $0 <= 4096 }, id: \.self) { preset in
                Button("\(String(preset)) px") { set(preset) }
            }
        } label: {
            Text(String(value))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Ink.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.borderlessButton)
        .tint(Ink.text)
        .padding(.horizontal, 8).frame(height: 24).frame(maxWidth: .infinity).well()
        .accessibilityLabel(label)
    }

    private func exrToggle(_ map: String) -> some View {
        let enabled = state.graph.outputs[map] != nil
        let active = (state.graph.exr ?? []).contains(map)
        return Button {
            state.updateGraphSettings { g in
                var list = g.exr ?? []
                if let i = list.firstIndex(of: map) { list.remove(at: i) } else { list.append(map) }
                g.exr = list.isEmpty ? nil : list.sorted()
            }
        } label: {
            Text(map)
                .font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 8).frame(height: 22)
                .foregroundStyle(active ? Ink.inset : Ink.muted)
                .background(active ? Ink.mint : Ink.inset, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(active ? Ink.mint : Ink.border))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .help(enabled ? "Also write 32-bit linear OpenEXR for \(map)" : "Connect \(map) output to enable EXR export")
    }

    // MARK: - Typed Input Widgets

    private func wiredChipRow(label: String, source: String, missing: Bool,
                              focus: @escaping () -> Void, disconnect: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(Ink.muted).lineLimit(1).frame(width: 68, alignment: .leading)
            Button(action: focus) {
                HStack(spacing: 4) {
                    Image(systemName: missing ? "exclamationmark.triangle" : "link")
                        .font(.system(size: 9))
                    Text("Wired from \(source)")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1).truncationMode(.middle)
                }
                .padding(.horizontal, 7).frame(height: 22)
                .foregroundStyle(missing ? Color(red: 0.96, green: 0.36, blue: 0.36) : Ink.mint)
                .background((missing ? Color.red : Ink.mint).opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            }.buttonStyle(.plain)
            Spacer(minLength: 0)
            Button(action: disconnect) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.muted)
            }.buttonStyle(.plain).help("Disconnect \(label)")
        }
    }

    private func scalarSlider(label: String?, value: Double, range: ClosedRange<Double>,
                              sliderRange: ClosedRange<Double>, note: String,
                              drag: @escaping (Double) -> Void, commit: @escaping (Double) -> Void) -> some View {
        let clampedSlider = min(max(value, sliderRange.lowerBound), sliderRange.upperBound)
        return HStack(spacing: 6) {
            if let label {
                Text(label).foregroundStyle(Ink.muted).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(width: 68, alignment: .leading)
            }
            Slider(value: Binding(get: { clampedSlider }, set: { drag($0) }), in: sliderRange) { editing in
                if editing { state.beginContinuousEdit() } else { state.endContinuousEdit() }
            }.controlSize(.mini)
            Entry(value: TextureGraphCatalog.formatNumber(value), numeric: true, fieldLabel: label ?? "Value") { text in
                if let parsed = Double(text.trimmingCharacters(in: .whitespaces)) {
                    commit(min(max(parsed, range.lowerBound), range.upperBound))
                }
            }
            .padding(.horizontal, 5).frame(width: 48, height: 22).well()
        }.help(note)
    }

    private func wholeControl(label: String, portName: String, value: Int, range: ClosedRange<Int>,
                              note: String, commit: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(Ink.muted).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 68, alignment: .leading)
            if range.upperBound - range.lowerBound <= 24 {
                Slider(value: Binding(get: { Double(value) }, set: { commit(Int($0.rounded())) }),
                       in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
                    .controlSize(.mini)
            }
            Entry(value: "\(value)", numeric: true, fieldLabel: label) { text in
                if let parsed = Double(text.trimmingCharacters(in: .whitespaces)) {
                    commit(min(max(Int(parsed.rounded()), range.lowerBound), range.upperBound))
                }
            }
            .padding(.horizontal, 6).frame(width: 56, height: 22).well()
            if portName == "seed" {
                GlyphButton("die.face.5", "Randomize node seed") {
                    commit(Int.random(in: range))
                }
            } else {
                Stepper("", value: Binding(get: { value }, set: { commit($0) }), in: range)
                    .labelsHidden().controlSize(.mini)
            }
            Spacer(minLength: 0)
        }.help(note)
    }

    private func pairControl(label: String, portName: String, x: Double, y: Double, range: ClosedRange<Double>,
                             whole: Bool, note: String, commit: @escaping (Double, Double) -> Void) -> some View {
        let (ax, ay) = (portName == "from" || portName == "to") ? ("Lo", "Hi") : (portName == "count" || portName == "scale") ? ("U", "V") : ("X", "Y")
        return HStack(spacing: 5) {
            Text(label).foregroundStyle(Ink.muted).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 68, alignment: .leading)
            HStack(spacing: 3) {
                Text(ax).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Ink.muted)
                Entry(value: whole ? "\(Int(x.rounded()))" : TextureGraphCatalog.formatNumber(x), numeric: true, fieldLabel: "\(label) \(ax)") { text in
                    if let parsed = Double(text.trimmingCharacters(in: .whitespaces)) {
                        commit(min(max(parsed, range.lowerBound), range.upperBound), y)
                    }
                }
            }.padding(.horizontal, 5).frame(height: 22).frame(maxWidth: .infinity).well()
            HStack(spacing: 3) {
                Text(ay).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Ink.muted)
                Entry(value: whole ? "\(Int(y.rounded()))" : TextureGraphCatalog.formatNumber(y), numeric: true, fieldLabel: "\(label) \(ay)") { text in
                    if let parsed = Double(text.trimmingCharacters(in: .whitespaces)) {
                        commit(x, min(max(parsed, range.lowerBound), range.upperBound))
                    }
                }
            }.padding(.horizontal, 5).frame(height: 22).frame(maxWidth: .infinity).well()
        }.help(note)
    }

    private func colorControl(label: String?, value: TextureValue, commit: @escaping (TextureValue) -> Void) -> some View {
        let rgb = value.linearRGB ?? SIMD3<Float>(0.5, 0.5, 0.5)
        let isHDR = rgb.max() > 1.001
        let swatch = Color(.sRGBLinear, red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let label {
                    Text(label).foregroundStyle(Ink.muted).frame(width: 68, alignment: .leading)
                }
                RoundedRectangle(cornerRadius: 4).fill(swatch)
                    .frame(maxWidth: .infinity).frame(height: 18)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.18)))
                Text(isHDR ? "HDR" : TextureGraphCatalog.hex(fromLinear: rgb))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(isHDR ? Ink.gold : Ink.muted)
                    .frame(width: isHDR ? 30 : 54, alignment: .trailing)
                ColorPicker(label ?? "Color", selection: Binding(get: { swatch }, set: { picked in
                    let resolved = picked.resolve(in: EnvironmentValues())
                    let linear = SIMD3<Float>(max(0, resolved.linearRed), max(0, resolved.linearGreen), max(0, resolved.linearBlue))
                    commit(.text(TextureGraphCatalog.hex(fromLinear: linear)))
                }), supportsOpacity: false).labelsHidden()
            }
            if isHDR {
                HStack(spacing: 4) {
                    ForEach([(0, "R"), (1, "G"), (2, "B")], id: \.0) { idx, ch in
                        HStack(spacing: 2) {
                            Text(ch).font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.muted)
                            Entry(value: TextureGraphCatalog.formatNumber(Double(rgb[idx])), numeric: true) { text in
                                guard let v = Float(text.trimmingCharacters(in: .whitespaces)), v >= 0 else { return }
                                var copy = rgb; copy[idx] = v
                                commit(.list([.number(Double(copy.x)), .number(Double(copy.y)), .number(Double(copy.z))]))
                            }
                        }.padding(.horizontal, 4).frame(height: 20).well()
                    }
                }
            }
        }
    }

    private func rampStopsControl(value: TextureValue?, commit: @escaping (TextureValue) -> Void) -> some View {
        let stops = TextureGraphCatalog.parseStops(value)
        let gradientStops = stops.map { stop in
            Gradient.Stop(color: TextureGraphCatalog.swiftUIColor(from: .text(stop.hex)), location: stop.position)
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Stops").foregroundStyle(Ink.muted)
                Spacer()
                Button {
                    var next = stops
                    let pos = stops.count >= 2 ? (stops[stops.count - 2].position + stops[stops.count - 1].position) * 0.5 : 0.5
                    next.append((pos, "#909090"))
                    commit(TextureGraphCatalog.encodeStops(next))
                } label: {
                    Label("Add", systemImage: "plus").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Ink.mint)
                }.buttonStyle(.plain)
            }
            RoundedRectangle(cornerRadius: 4)
                .fill(LinearGradient(stops: gradientStops, startPoint: .leading, endPoint: .trailing))
                .frame(height: 18)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.18)))
            ForEach(Array(stops.enumerated()), id: \.offset) { idx, stop in
                HStack(spacing: 5) {
                    Entry(value: String(format: "%.2f", stop.position), numeric: true, fieldLabel: "Stop position") { text in
                        guard let p = Double(text.trimmingCharacters(in: .whitespaces)) else { return }
                        var next = stops
                        next[idx].position = min(max(p, 0), 1)
                        commit(TextureGraphCatalog.encodeStops(next))
                    }
                    .padding(.horizontal, 5).frame(width: 46, height: 21).well()
                    let swatch = TextureGraphCatalog.swiftUIColor(from: .text(stop.hex))
                    ColorPicker("", selection: Binding(get: { swatch }, set: { picked in
                        let resolved = picked.resolve(in: EnvironmentValues())
                        var next = stops
                        next[idx].hex = TextureGraphCatalog.hex(fromLinear: SIMD3(max(0, resolved.linearRed),
                                                                                  max(0, resolved.linearGreen),
                                                                                  max(0, resolved.linearBlue)))
                        commit(TextureGraphCatalog.encodeStops(next))
                    }), supportsOpacity: false).labelsHidden()
                    Text(stop.hex).font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                    Spacer()
                    if stops.count > 1 {
                        Button {
                            var next = stops; next.remove(at: idx)
                            commit(TextureGraphCatalog.encodeStops(next))
                        } label: {
                            Image(systemName: "minus.circle").font(.system(size: 11)).foregroundStyle(Ink.muted)
                        }.buttonStyle(.plain).help("Remove stop")
                    }
                }
            }
        }
    }

    private func modePill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 9.5, weight: .semibold))
                .padding(.horizontal, 6).frame(height: 17)
                .foregroundStyle(active ? Ink.inset : Ink.muted)
                .background(active ? Ink.mint : Ink.inset, in: RoundedRectangle(cornerRadius: 3))
        }.buttonStyle(.plain)
    }

    private func banner(_ text: String, symbol: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(color).padding(.top, 1)
            Text(text).font(.system(size: 10.5)).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(color.opacity(0.45)))
    }

    // MARK: - Helpers

    private func numericValue(_ value: TextureValue?) -> Double? {
        if case .number(let x)? = value { return x }
        return nil
    }

    private func pairValue(_ value: TextureValue?, fallbackX: Double, fallbackY: Double) -> (Double, Double) {
        switch value {
        case .number(let x)?: return (x, x)
        case .list(let items)?:
            let nums: [Double] = items.compactMap { if case .number(let x) = $0 { x } else { nil } }
            if nums.count == 2 { return (nums[0], nums[1]) }
            if nums.count == 1 { return (nums[0], nums[0]) }
            return (fallbackX, fallbackY)
        default: return (fallbackX, fallbackY)
        }
    }

    private func choiceValue(_ value: TextureValue?) -> String? {
        switch value {
        case .text(let s)?: return s
        case .flag(let b)?: return b ? "true" : "false"
        default: return nil
        }
    }

    private func softRange(min lo: Double, max hi: Double, fallback: Double) -> ClosedRange<Double> {
        if hi - lo <= 16 { return lo...hi }
        let cap = max(fallback * 4, 8)
        let upper = min(hi, cap)
        let lower = max(lo, lo < 0 ? -cap : lo)
        return lower < upper ? lower...upper : lo...hi
    }
}
#endif
