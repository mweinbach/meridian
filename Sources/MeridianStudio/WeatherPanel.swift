#if os(macOS)
import Meridian
import SwiftUI

struct EnvironmentPresetPanel: View {
    @ObservedObject var editor: Editor
    @State private var name = ""

    var body: some View {
        let game = editor.game
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        GroupPanel("Environment presets", "cloud.sun") {
            if !game.environmentPresets.isEmpty {
                choice("Apply", value: game.currentPreset ?? "Custom", options: game.environmentPresets.keys.sorted(),
                       optional: false) { selected in
                    guard let selected else { return }
                    name = selected
                    editor.edit { try $0.applyEnvironment(named: selected) }
                }
            }
            HStack(spacing: 6) {
                TextField("New preset", text: $name)
                Button(game.environmentPresets[key] == nil ? "Store" : "Update") {
                    editor.edit { try $0.storeEnvironment(as: key) }
                }.disabled(key.isEmpty)
                GlyphButton("minus", "Remove the named preset. The current lighting stays in place.") {
                    editor.edit { $0.removeEnvironment(named: key) }
                    name = ""
                }.disabled(game.environmentPresets[key] == nil)
            }
            Text("Recall light, sky, water and weather together. Press T in the player to cycle presets.")
                .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }.controlSize(.small)
    }
}

struct WeatherPanel: View {
    @ObservedObject var editor: Editor
    @State private var index = 0
    @State private var waterProbe: String?

    private var cycle: DayCycle? { editor.game.environment.cycle }
    private var selected: Int { min(index, max(0, (cycle?.keys.count ?? 1) - 1)) }
    private var key: SkyKey? { cycle?.keys[selected] }

    var body: some View {
        GroupPanel("Weather & daylight", "cloud.rain") {
            let env = editor.game.environment
            let state = key?.weather ?? env.weather ?? Weather()
            if let cycle, let key {
                number("Cycle · s", Double(cycle.duration) / 60) { seconds in
                    guard let ticks = Int(exactly: (seconds * 60).rounded()), ticks > cycle.keys.last!.tick,
                          ticks <= 5184000 else { editor.message = "End the cycle after its last key, within one day."; return }
                    editor.environment { $0.cycle?.duration = ticks }
                }
                HStack {
                    Picker("Key", selection: Binding(get: { selected }, set: { index = $0 })) {
                        ForEach(cycle.keys.indices, id: \.self) { i in
                            Text("Key \(i + 1)   ·   \(cycle.keys[i].tick) ticks").tag(i)
                        }
                    }.labelsHidden()
                    GlyphButton("plus", "Insert a key after this one") { insertKey(cycle) }.disabled(cycle.keys.count == 4096)
                    GlyphButton("minus", "Remove this daylight key") {
                        let i = selected
                        editor.environment { $0.cycle?.keys.remove(at: i) }
                        index = max(0, i - 1)
                    }.disabled(selected == 0)
                }
                number("Key tick", Double(key.tick)) { v in
                    if let time = Int(exactly: v) { editKey { $0.tick = time } }
                }.disabled(selected == 0)
                choice("Curve", value: (key.interpolation ?? .linear).rawValue, options: Interpolation.allCases.map(\.rawValue),
                       optional: false) { name in editKey { $0.interpolation = name.flatMap(Interpolation.init(rawValue:)) } }
                vector("Sun direction", key.sunDirection) { i, v in editKey { $0.sunDirection[i] = v } }
                vector("Sunlight · linear RGB", key.sunColor) { i, v in editKey { $0.sunColor[i] = v } }
                number("Fog density", Double(key.fogDensity)) { v in editKey { $0.fogDensity = Float(v) } }
            }
            vector("Wind · m/s", state.wind) { i, v in editWeather { $0.wind[i] = v } }
            level("Rain", state.rain) { v in editWeather { $0.rain = v } }
            level("Wetness", state.wetness) { v in editWeather { $0.wetness = v } }
            if cycle == nil {
                HStack {
                    Button("Animate daylight") {
                        let sky = SkyKey(tick: 0, sunDirection: env.sunDirection, sunColor: env.sunColor,
                                         fogDensity: env.fogDensity, weather: env.weather, interpolation: .smooth)
                        editor.environment { $0.cycle = DayCycle(duration: 3600, keys: [sky]) }
                        index = 0
                    }
                    Button("Reset weather") { editor.environment { $0.weather = nil } }.disabled(env.weather == nil)
                }
            } else {
                Button("Use static environment") { editor.environment { $0.cycle = nil } }
                    .help("Remove the cycle. Undo restores all its keys.")
            }
        }.controlSize(.small)
        dynamics
        water
        skin
        finish
    }

    private var skin: some View {
        let current = editor.game.environment.skin
        return GroupPanel("Skin response", "person.crop.circle", expanded: current != nil) {
            Toggle("Simulate skin oil", isOn: Binding(get: { current != nil }, set: { enabled in
                editor.environment { $0.skin = enabled ? SkinSettings() : nil }
            }))
            if let film = current {
                let seconds = Float(Double(editor.game.tick) * Game.timeStep)
                Text("Oil coverage  ·  \(film.coverage(at: seconds), format: .percent.precision(.fractionLength(0)))")
                    .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                level("Initial oil", film.initialOil, labelWidth: 80) { v in editor.environment { $0.skin?.initialOil = v } }
                level("Equilibrium", film.oil, labelWidth: 80) { v in editor.environment { $0.skin?.oil = v } }
                number("Half-time · s", Double(film.halfTime)) { seconds in
                    guard Float(seconds).isFinite, Float(seconds) > 0 else {
                        editor.message = "Use a positive half-time in seconds."
                        return
                    }
                    editor.environment { $0.skin?.halfTime = Float(seconds) }
                }.help("Time for oil coverage to move halfway toward equilibrium.")
                Toggle("Map oil from ORM blue", isOn: Binding(get: { film.oilMap }, set: { on in
                    editor.environment { $0.skin?.oilMap = on }
                }))
                Text(film.oilMap ? "Use the skin shader with zero metallic. ORM alpha masks the skin response."
                                 : "Applies to objects and model parts using the skin shader.")
                    .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.controlSize(.small)
    }

    @ViewBuilder private var water: some View {
        let current = editor.game.environment.ocean
        GroupPanel("Open water", "water.waves") {
            Toggle("Ocean", isOn: Binding(get: { current != nil }, set: { enabled in
                editor.environment { $0.ocean = enabled ? Ocean() : nil }
            }))
            if let sea = current {
                number("Sea level · m", sea.level) { v in editor.environment { $0.ocean?.level = v } }
                number("Swell · m", Double(sea.height)) { v in editor.environment { $0.ocean?.height = Float(v) } }
                number("Wavelength · m", Double(sea.wavelength)) { v in editor.environment { $0.ocean?.wavelength = Float(v) } }
                number("Travel · °", Double(atan2(sea.direction.y, sea.direction.x)) * 180 / .pi) { v in
                    let a = Float(v * .pi / 180)
                    editor.environment { $0.ocean?.direction = V2(cos(a), sin(a)) }
                }
                level("Chop", sea.chop) { v in editor.environment { $0.ocean?.chop = v } }
                level("Foam", sea.foam) { v in editor.environment { $0.ocean?.foam = v } }
                level("Spray", sea.spray ?? 0) { v in editor.environment { $0.ocean?.spray = v > 0 ? v : nil } }
                number("Sea wind · m/s", Double(sea.windSpeed ?? 0)) { v in
                    editor.environment { $0.ocean?.windSpeed = v > 0 ? Float(min(40, v)) : nil }
                }
                vector("Water color", sea.color) { i, v in editor.environment { $0.ocean?.color[i] = v } }
                Toggle("Planar reflections", isOn: Binding(get: { sea.reflections }, set: { enabled in
                    editor.environment { $0.ocean?.reflections = enabled }
                }))
                breakingWaves(sea)
                ForEach(sea.shoals.indices, id: \.self) { i in
                    HStack(spacing: 4) {
                        ForEach(0..<2, id: \.self) { axis in
                            NumberField(value: sea.shoals[i].center[axis], axis: axis, labels: ["X", "Z"]) { v in
                                editor.environment { $0.ocean?.shoals[i].center[axis] = v }
                            }
                        }
                        GlyphButton("minus", "Remove shoal") { editor.environment { $0.ocean?.shoals.remove(at: i) } }
                    }
                    number("Shoal radius · m", Double(sea.shoals[i].radius)) { v in
                        editor.environment { $0.ocean?.shoals[i].radius = Float(v) }
                    }
                }
                Button("Add shoal in view") {
                    let camera = editor.game.viewCamera
                    let point = camera.position + D3(camera.forward) * 6
                    let shoal = Ocean.Shoal(center: SIMD2(point.x, point.z), radius: 2)
                    editor.environment { $0.ocean?.shoals.append(shoal) }
                }.disabled(sea.shoals.count >= 64)
            }
        }.controlSize(.small)
    }

    @ViewBuilder private func breakingWaves(_ sea: Ocean) -> some View {
        let sources = sea.breakers ?? []
        DisclosureGroup("Breaking waves (\(sources.count))") {
            HStack {
                Button("Add at center", action: editor.addBreakerInView)
                    .disabled(sources.count >= 8)
                    .help("Aim at a surface or open water. A clear sky places the breaker six metres ahead.")
                Button { waterProbe = editor.probeWaterInView() } label: {
                    Label("Probe", systemImage: "scope")
                }.help("Sample the water at the center of the viewport once, without editing the scene.")
            }
            .onHover { editor.viewport?.waterAim = $0 }
            .onDisappear { editor.viewport?.waterAim = false; waterProbe = nil }
            if let waterProbe {
                Text(waterProbe).font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            ForEach(sources.indices, id: \.self) { index in
                breakerControls(sources[index], index: index)
            }
        }
        .onChange(of: editor.game.viewCamera) { waterProbe = nil }
        .onChange(of: sea) { waterProbe = nil }
    }

    @ViewBuilder private func breakerControls(_ wave: Ocean.Breaker, index: Int) -> some View {
        let edit: (@escaping (inout Ocean.Breaker) -> Void) -> Void = { change in
            editor.environment { environment in
                guard environment.ocean?.breakers?.indices.contains(index) == true else { return }
                change(&environment.ocean!.breakers![index])
            }
        }
        HStack(spacing: 4) {
            Text("Impact \(index+1)")
            ForEach(0..<2, id: \.self) { axis in
                NumberField(value: wave.center[axis], axis: axis, labels: ["X", "Z"]) { value in
                    edit { $0.center[axis] = value }
                }
            }
            GlyphButton("minus", "Remove breaker") {
                editor.environment { state in
                    guard var list = state.ocean?.breakers, list.indices.contains(index) else { return }
                    list.remove(at:index)
                    state.ocean?.breakers = list.isEmpty ? nil : list
                }
            }
        }
        number("Height · m", Double(wave.height)) { v in edit { $0.height = Float(v) } }
        number("Span · m", Double(wave.width)) { v in edit { $0.width = Float(v) } }
        number("Travel · °", Double(atan2(wave.direction.y,wave.direction.x)) * 180 / .pi) { value in
            let angle = Float(value * .pi / 180)
            edit { $0.direction = V2(cosf(angle),sinf(angle)) }
        }
        number("Formation · s", Double(wave.formation ?? 0)) { value in
            edit { $0.formation = value <= 0 ? nil : Float(min(2.25,max(0.25,value))) }
        }.help("Zero uses an offshore swell. Set 0.25 to 2.25 seconds for a wave that grows to full height at impact.")
        number("Surge · s", Double(wave.duration)) { v in edit { $0.duration = Float(v) } }
        number("First tick", Double(wave.firstTick)) { value in
            edit { $0.firstTick = Int(min(5_184_000,max(0,value.rounded()))) }
        }
        number("Repeat · s", Double(wave.interval)/60) { value in
            edit { $0.interval = value <= 0 ? 0 : Int(min(5_184_000,max(480,(value*60).rounded()))) }
        }.help("Zero plays once. Repeating waves need at least eight seconds between impacts.")
        level("Shelter", wave.shelter) { value in edit { $0.shelter = value } }
    }

    @ViewBuilder private var dynamics: some View {
        let active = editor.game.environment.weatherSystem
        GroupPanel("Atmosphere", "cloud.bolt.rain") {
            Toggle("Simulate weather", isOn: Binding(get: { active != nil }, set: { enabled in
                editor.environment { $0.weatherSystem = enabled ? WeatherSystem() : nil }
            }))
            if let state = active {
                let sample = editor.game.weatherReport
                Text("\(length(sample.wind), specifier: "%.1f") m/s  ·  \(Int(100 * sample.wetness))% wet  ·  \(sample.sheltered ? "Sheltered" : "Exposed")")
                    .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                number("Max gust · m/s", Double(state.gustSpeed)) { v in editor.environment { $0.weatherSystem?.gustSpeed = Float(v) } }
                number("Gust period · s", Double(state.gustPeriod)) { v in editor.environment { $0.weatherSystem?.gustPeriod = Float(v) } }
                number("Soak · s", Double(state.soakSeconds)) { v in editor.environment { $0.weatherSystem?.soakSeconds = Float(v) } }
                number("Dry · s", Double(state.drySeconds)) { v in editor.environment { $0.weatherSystem?.drySeconds = Float(v) } }
                level("Clouds", state.cloudCover) { v in editor.environment { $0.weatherSystem?.cloudCover = v } }
                number("Rain mist", Double(state.mist)) { v in editor.environment { $0.weatherSystem?.mist = Float(v) } }
                Toggle("Lightning and thunder", isOn: Binding(get: { state.lightning != nil }, set: { enabled in
                    let camera = editor.game.viewCamera
                    var point = camera.position + D3(camera.forward) * 240
                    point.y = editor.game.groundHeight(x: point.x, z: point.z) ?? 0
                    editor.environment { $0.weatherSystem?.lightning = enabled ? LightningStorm(position: point) : nil }
                }))
                if let bolt = state.lightning {
                    vector("Strike center · m", V3(bolt.position)) { i, v in
                        editor.environment { $0.weatherSystem?.lightning?.position[i] = Double(v) }
                    }
                    number("First tick", Double(bolt.firstTick)) { v in
                        if let n = Int(exactly: v) { editor.environment { $0.weatherSystem?.lightning?.firstTick = n } }
                    }
                    number("Interval · s", Double(bolt.interval) / 60) { v in
                        if let n = Int(exactly: (v * 60).rounded()) { editor.environment { $0.weatherSystem?.lightning?.interval = n } }
                    }
                    number("Radius · m", Double(bolt.spread)) { v in editor.environment { $0.weatherSystem?.lightning?.spread = Float(v) } }
                    number("Strength", Double(bolt.intensity)) { v in editor.environment { $0.weatherSystem?.lightning?.intensity = Float(v) } }
                }
            }
        }.controlSize(.small)
    }

    @ViewBuilder private var finish: some View {
        let effects = editor.game.environment.effects
        GroupPanel("Camera finish", "camera.aperture") {
            Toggle("Custom finish", isOn: Binding(get: { effects != nil }, set: { enabled in
                editor.environment { $0.effects = enabled ? SceneEffects() : nil }
            }))
            if let effects {
                number("Sun radius · °", Double(effects.sunAngle) * 180 / .pi) { v in
                    editor.environment { $0.effects?.sunAngle = Float(v * .pi / 180) }
                }
                number("Contact shading", Double(effects.occlusion)) { v in editor.environment { $0.effects?.occlusion = Float(v) } }
                number("Distant shadows · m", Double(effects.farShadowRadius ?? 0)) { v in
                    editor.environment { $0.effects?.farShadowRadius = v == 0 ? nil : Float(v) }
                }.help("Set a second radius larger than the near shadow region, or zero to disable it.")
                number("Saturation", Double(effects.saturation)) { v in editor.environment { $0.effects?.saturation = Float(v) } }
                level("Vignette", effects.vignette) { v in editor.environment { $0.effects?.vignette = v } }
                Toggle("Bloom and edge smoothing", isOn: Binding(get: { effects.bloom }, set: { enabled in
                    editor.environment { $0.effects?.bloom = enabled }
                }))
                Divider()
                let ao = effects.ambientOcclusion
                Toggle("Horizon AO (GTAO)", isOn: Binding(get: { ao?.enabled == true }, set: { enabled in
                    editor.environment { env in
                        var next = env.effects?.ambientOcclusion ?? AmbientOcclusionSettings()
                        next.enabled = enabled
                        env.effects?.ambientOcclusion = enabled ? next : (next == AmbientOcclusionSettings() ? nil : next)
                    }
                })).help("Deterministic horizon-based GTAO. Replaces the legacy contact shading probe when enabled.")
                if let ao, ao.enabled {
                    number("Radius · m", Double(ao.radius)) { v in
                        let clamped = Float(min(20, max(0.05, v)))
                        editor.environment { $0.effects?.ambientOcclusion?.radius = clamped }
                    }
                    number("Strength", Double(ao.strength)) { v in
                        let clamped = Float(min(4, max(0, v)))
                        editor.environment { $0.effects?.ambientOcclusion?.strength = clamped }
                    }
                    number("Bias", Double(ao.bias)) { v in
                        let clamped = Float(min(0.5, max(0, v)))
                        editor.environment { $0.effects?.ambientOcclusion?.bias = clamped }
                    }
                    number("Directions", Double(ao.directions)) { v in
                        editor.environment { $0.effects?.ambientOcclusion?.directions = min(8, max(1, Int(v.rounded()))) }
                    }
                    number("Steps", Double(ao.steps)) { v in
                        editor.environment { $0.effects?.ambientOcclusion?.steps = min(12, max(2, Int(v.rounded()))) }
                    }
                    number("Falloff", Double(ao.falloff)) { v in
                        let clamped = Float(min(100, max(0.1, v)))
                        editor.environment { $0.effects?.ambientOcclusion?.falloff = clamped }
                    }
                    Toggle("Bilateral filter", isOn: Binding(get: { ao.bilateral }, set: { on in
                        editor.environment { $0.effects?.ambientOcclusion?.bilateral = on }
                    }))
                }
            }
        }.controlSize(.small)
    }

    private func vector(_ label: String, _ value: V3, update: @escaping (Int, Float) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).foregroundStyle(Ink.muted)
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    NumberField(value: Double(value[i]), axis: i, fieldLabel: label) { update(i, Float($0)) }
                }
            }
        }
    }

    private func level(_ title: String, _ value: Float, labelWidth: CGFloat = 58, update: @escaping (Float) -> Void) -> some View {
        HStack {
            Text(title).foregroundStyle(Ink.muted).frame(width: labelWidth, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { update($0) }), in: 0...1, step: 0.01) { editing in
                if editing { editor.beginGesture() } else { editor.finishGesture() }
            }.accessibilityLabel(title)
            Text(value, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 40)
        }
    }

    private func insertKey(_ cycle: DayCycle) {
        let i = selected
        let end = i + 1 < cycle.keys.count ? cycle.keys[i + 1].tick : cycle.duration
        var next = cycle.keys[i]
        guard end - next.tick > 1 else { editor.message = "Leave at least one empty tick between keys."; return }
        next.tick = (next.tick + end) / 2
        editor.environment { $0.cycle?.keys.insert(next, at: i + 1) }
        index = i + 1
    }

    private func editKey(_ change: (inout SkyKey) -> Void) {
        let i = selected
        editor.environment { env in
            guard var cycle = env.cycle else { return }
            change(&cycle.keys[i])
            env.cycle = cycle
        }
    }

    private func editWeather(_ change: (inout Weather) -> Void) {
        var weather = key?.weather ?? editor.game.environment.weather ?? Weather()
        change(&weather)
        if cycle != nil { editKey { $0.weather = weather } }
        else { editor.environment { $0.weather = weather } }
    }
}
#endif
