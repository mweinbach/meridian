#if os(macOS)
import Meridian
import SwiftUI

extension Entity {
    /// The map is drawn in tank coordinates. The engine accepts world XZ for
    /// both gauges and impulses, even when the basin is turned around Y.
    func basinOffset(_ local: V2) -> SIMD2<Double> {
        let c = cos(Double(yaw)), s = sin(Double(yaw))
        return SIMD2(c * Double(local.x) - s * Double(local.y), s * Double(local.x) + c * Double(local.y))
    }
}

extension BasinSettings {
    static var damBreak: Self { Self(fillMax: V2(0.5, 1)) }

    func point(at uv: V2) -> V2 {
        center(column: min(columns - 1, max(0, Int(uv.x * Float(columns)))),
               row: min(rows - 1, max(0, Int(uv.y * Float(rows)))))
    }
}

extension Editor {
    /// A probe belongs to the inspector and never changes the saved scene.
    func placeBasinProbe(_ hit: SurfaceHit) {
        guard testingPhysics, let item = entity, item.id == hit.id, let basin = item.basin else { return }
        let local = item.basinPoint(SIMD2(hit.point.x, hit.point.z))
        basinProbe = (local / basin.size + 0.5).clamped(lowerBound: .zero, upperBound: V2(repeating: 1))
    }

    var basinProbePosition: D3? {
        guard let item = entity, let settings = item.basin else { return nil }
        let point = settings.point(at: basinProbe)
        guard let sample = game.basinState(item.id)?.sample(at: point, settings: settings) else { return nil }
        let offset = item.basinOffset(point)
        return item.position + D3(offset.x, Double(sample.elevation), offset.y)
    }

    func updateBasin(_ change: (inout BasinSettings) -> Void) {
        guard var next = entity?.basin else { return }
        change(&next)
        guard next.isValid else {
            message = "Use 2–512 cells per side, up to 65,536 cells in all. Fill bounds must increase from 0 to 1. Limit depth to 100 m and speed to 100 m/s."
            return
        }
        modify { $0.basin = next }
    }

    func resizeBasin(axis: Int, cells: Double) {
        guard let count = Int(exactly: cells), (2...512).contains(count) else {
            message = "Enter a whole number from 2 to 512."
            return
        }
        updateBasin { if axis == 0 { $0.columns = count } else { $0.rows = count } }
    }

    func editPatch(_ index: Int, change: (inout BasinPatch) -> Void) {
        guard entity?.basin?.patches.indices.contains(index) == true else { return }
        updateBasin { change(&$0.patches[index]) }
    }

    @discardableResult
    func disturbBasin(point: V2, radius: Float, volume: Double = 0, velocity: V2 = .zero) throws -> Double {
        guard testingPhysics, let item = entity, item.basin != nil else { return 0 }
        let world = SIMD2(item.position.x, item.position.z) + item.basinOffset(point)
        let added = try game.adjustBasin(item.id, at: world, radius: radius, volume: volume, velocity: V2(item.basinOffset(velocity)))
        invalidate()
        return added
    }
}

struct BasinPanel: View {
    @ObservedObject var editor: Editor
    let id: String
    let settings: BasinSettings
    @State private var patchIndex = 0

    var body: some View {
        GroupPanel("Shallow basin", "water.waves") {
            HStack {
                Text("\(settings.size.x, specifier: "%.4g") × \(settings.size.y, specifier: "%.4g") m")
                    .monospacedDigit()
                Spacer()
                Button("Test flow", action: editor.testPhysics).disabled(editor.loadingScene != nil)
                    .help("Run a separate simulation. Probe, pour and drain without changing the saved water.")
            }
            if let state = editor.game.basinState(id) {
                BasinChart(settings: settings, state: state, cursor: $editor.basinProbe)
            }
            number("Water level · m", Double(settings.level)) { value in
                editor.updateBasin { $0.level = Float(value) }
            }.help("Initial elevation in local Y, measured from the basin origin.")
            number("Bed friction", Double(settings.friction)) { value in
                editor.updateBasin { $0.friction = Float(value) }
            }.help("Manning roughness from 0 to 1. A value of 0 disables bed drag.")
            Toggle("Second-order flow", isOn: Binding(get: { settings.highResolution }, set: { enabled in
                editor.updateBasin { $0.highResolution = enabled }
            })).help("Use two integration stages to retain wave detail. This increases CPU time without changing the grid.")
            DisclosureGroup("Foam and spray") {
                number("Work to spray · %", Double(settings.spray) * 100) { value in
                    editor.updateBasin { $0.spray = Float(value / 100) }
                }.help("Use a share of dissipated wave energy to lift water into the air. Try 0.2 percent.")
                number("Work to bubbles · %", Double(settings.aeration) * 100) { value in
                    editor.updateBasin { $0.aeration = Float(value / 100) }
                }
                number("Foam half-life · s", Double(settings.foamHalfLife)) { value in
                    editor.updateBasin { $0.foamHalfLife = Float(value) }
                }
            }
            DisclosureGroup("Grid and initial flow") { gridFields }
            DisclosureGroup("Bed patches · \(settings.patches.count)") { patches }
            BasinBedPicker(editor: editor, baked: settings.bed != nil)
            Button("Convert to cube") { editor.modify { $0.basin = nil } }
                .help("Remove the basin and its water. Undo restores the simulation.")
        }.controlSize(.small)
    }

    private var gridFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                basinPair("Cells", V2(Float(settings.columns), Float(settings.rows)), set: editor.resizeBasin)
                number("Cell size · m", Double(settings.cellSize)) { v in editor.updateBasin { $0.cellSize = Float(v) } }
                    .help("Square cells, 0.05 to 100 metres wide.")
            }.disabled(settings.bed != nil)
            if settings.bed != nil {
                Text("Clear the baked bed to resize the grid.").font(.caption).foregroundStyle(Ink.muted)
            }
            basinPair("Fill from", settings.fillMin) { i, v in editor.updateBasin { $0.fillMin[i] = Float(v) } }
            basinPair("Fill to", settings.fillMax) { i, v in editor.updateBasin { $0.fillMax[i] = Float(v) } }
            basinPair("Flow · m/s", settings.initialVelocity) { i, v in
                editor.updateBasin { $0.initialVelocity[i] = Float(v) }
            }
            HStack {
                Button("Fill all") { editor.updateBasin { $0.fillMin = .zero; $0.fillMax = V2(repeating: 1) } }
                Button("Fill left half") { editor.updateBasin { $0.fillMin = .zero; $0.fillMax = V2(0.5, 1) } }
            }
        }.padding(.top, 5)
    }

    @ViewBuilder private var patches: some View {
        let count = settings.patches.count
        let index = min(patchIndex, max(0, count - 1))
        HStack {
            Button("Add at probe") {
                let center = settings.point(at: editor.basinProbe)
                editor.updateBasin {
                    $0.patches.append(BasinPatch(center: center, size: V2(repeating: 3 * $0.cellSize),
                                                height: min(1000, $0.level + 0.1)))
                }
                patchIndex = count
            }.disabled(count >= 256)
            if count > 0 {
                Button("Remove") {
                    editor.updateBasin { $0.patches.remove(at: index) }
                    patchIndex = max(0, index - 1)
                }
            }
        }
        if count > 0 {
            let patch = settings.patches[index]
            Stepper("Patch \(index + 1) of \(count)", value: Binding(get: { index }, set: { patchIndex = $0 }),
                    in: 0...(count - 1))
            basinPair("Center · m", patch.center) { i, v in editor.editPatch(index) { $0.center[i] = Float(v) } }
            basinPair("Size · m", patch.size) { i, v in editor.editPatch(index) { $0.size[i] = Float(v) } }
            number("Height · m", Double(patch.height)) { v in editor.editPatch(index) { $0.height = Float(v) } }
        }
        Text("Patches set local bed height. Later patches cover earlier ones.")
            .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
    }
}

private struct BasinBedPicker: View {
    @ObservedObject var editor: Editor
    let baked: Bool
    @State private var expanded = false
    @State private var terrain = false
    @State private var filter = ""
    @State private var selected = Set<String>()
    @State private var baking: Task<Void, Never>?
    @State private var issue: String?

    var body: some View {
        DisclosureGroup(baked ? "Baked bed" : "Bake bed from scene", isExpanded: $expanded) {
            if expanded {
                let sources = editor.game.basinBedSources
                let chosen = sources.filter(selected.contains)
                let useTerrain = terrain && editor.game.terrainEnabled
                VStack(alignment: .leading, spacing: 7) {
                    if editor.game.terrainEnabled { Toggle("Include terrain", isOn: $terrain) }
                    if !sources.isEmpty {
                        TextField("Find a static mesh", text: $filter)
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 5) {
                                ForEach(sources.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }, id: \.self) { name in
                                    Toggle(name, isOn: Binding(get: { selected.contains(name) }, set: { enabled in
                                        if enabled { selected.insert(name) } else { selected.remove(name) }
                                    })).lineLimit(1).truncationMode(.middle).help(name)
                                }
                            }.padding(6)
                        }.frame(height: 108).well()
                        Text("\(chosen.count) selected").font(.caption).foregroundStyle(Ink.muted)
                    } else if !editor.game.terrainEnabled {
                        Text("Add a static mesh to sample its surface.").font(.caption).foregroundStyle(Ink.muted)
                    }
                    HStack {
                        if let baking {
                            ProgressView().controlSize(.small)
                            Button("Cancel bake") { baking.cancel() }
                        } else {
                            Button("Bake bed") { bake(sources: chosen, terrain: useTerrain) }
                                .disabled(chosen.isEmpty && !useTerrain)
                            if baked {
                                Button("Clear bake") { editor.updateBasin { $0.bed = nil } }
                            }
                        }
                    }
                    if let issue {
                        Text(issue).font(.caption).foregroundStyle(Ink.gold).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Baking resets the water and keeps patches. Bake again after moving the basin or a source.")
                        .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 5)
            }
        }.onDisappear { baking?.cancel() }
    }

    private func bake(sources: [String], terrain: Bool) {
        guard baking == nil else { return }
        issue = nil
        baking = Task {
            defer { baking = nil }
            do { try await editor.bakeBasin(sources: sources, terrain: terrain) }
            catch is CancellationError {}
            catch {
                issue = (error as? StudioError)?.errorDescription ?? "Check the selected surfaces and the 100 m depth limit."
            }
        }
    }
}

@MainActor func basinPair(_ label: String, _ value: V2, set: @escaping (Int, Double) -> Void) -> some View {
    HStack(spacing: 4) {
        Text(label).font(.caption).foregroundStyle(Ink.muted).frame(width: 59, alignment: .leading)
        ForEach(0..<2, id: \.self) { axis in
            NumberField(value: Double(value[axis]), axis: axis, labels: ["X", "Z"], fieldLabel: label) { set(axis, $0) }
        }
    }
}
#endif
