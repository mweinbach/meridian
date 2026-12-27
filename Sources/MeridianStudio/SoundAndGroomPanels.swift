#if os(macOS)
import Meridian
import SwiftUI

extension Inspector {
    func audioPanel(_ item: Entity) -> some View {
        GroupPanel("Spatial audio", "speaker.wave.2", expanded: item.audio != nil) {
            HStack(spacing: 3) {
                choice("Clip", value: item.audio?.clip, options: editor.soundKeys) { key in
                    editor.modify { entity in
                        if let key {
                            var emitter = entity.audio ?? SoundEmitter(clip: key, startTick: editor.game.tick)
                            emitter.clip = key
                            entity.audio = emitter
                        } else { entity.audio = nil }
                    }
                }
                GlyphButton("plus", "Import a WAV and attach it here") { editor.importPanel(kind: "audio") }
            }
            if let audio = item.audio {
                choice("Bus", value: audio.bus.rawValue, options: SoundBus.allCases.map(\.rawValue), optional: false) { name in
                    if let name, let bus = SoundBus(rawValue: name) { editor.modify { $0.audio?.bus = bus } }
                }
                Toggle("3D point source", isOn: flag(\.spatial, audio)).controlSize(.small)
                    .disabled(audio.waterline == true)
                if audio.spatial {
                    Toggle("Follow waterline", isOn: Binding(get: { audio.waterline == true }, set: { enabled in
                        editor.modify { $0.audio?.waterline = enabled ? true : nil }
                    })).controlSize(.small)
                    .help("Play where wind waves meet this object. The surface material shapes each impact.")
                }
                Toggle("Mute when hidden", isOn: flag(\.onlyWhenVisible, audio)).controlSize(.small)
                HStack {
                    Toggle("Loop", isOn: flag(\.loop, audio))
                    if audio.spatial {
                        Toggle("Occlude", isOn: flag(\.occlusion, audio))
                        Toggle("Doppler", isOn: flag(\.doppler, audio))
                    }
                }.toggleStyle(.checkbox).controlSize(.small)
                slider("Gain", audio.gain, maximum: 4) { v in editor.modify { $0.audio?.gain = v } }
                number("Pitch ratio", Double(audio.pitch)) { v in editor.modify { $0.audio?.pitch = Float(v) } }
                if audio.spatial {
                    number("Full volume · m", Double(audio.referenceDistance)) { v in editor.modify { $0.audio?.referenceDistance = Float(v) } }
                    number("Cutoff · m", Double(audio.maxDistance)) { v in editor.modify { $0.audio?.maxDistance = Float(v) } }
                }
                number("Start tick", Double(audio.startTick)) { v in
                    if let tick = Int(exactly: v), tick >= 0 { editor.modify { $0.audio?.startTick = tick } }
                }
                if let clip = editor.game.sound(audio.clip) {
                    Text(String(format: "%.2f s   ·   %d Hz", clip.duration, clip.sampleRate))
                        .foregroundStyle(Ink.muted).monospacedDigit()
                }
            } else {
                Text("Attach a WAV to play from this object’s position.").foregroundStyle(Ink.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func flag(_ key: WritableKeyPath<SoundEmitter, Bool>, _ audio: SoundEmitter) -> Binding<Bool> {
        Binding(get: { audio[keyPath: key] }, set: { value in editor.modify { $0.audio?[keyPath: key] = value } })
    }

    func roomPanel(_ item: Entity) -> some View {
        GroupPanel("Room acoustics", "waveform.path", expanded: item.reverb != nil) {
            Toggle("Use as acoustic volume", isOn: Binding(get: { item.reverb != nil },
                set: { value in editor.modify { $0.reverb = value ? ReverbZone() : nil } })).controlSize(.small)
            if let zone = item.reverb {
                Text("Scale sets the room size. Hidden objects still affect sound.")
                    .foregroundStyle(Ink.muted).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                Toggle("Shelter from rain and wind", isOn: Binding(get: { zone.shelter }, set: { enabled in
                    editor.modify { $0.reverb?.shelter = enabled }
                })).controlSize(.small).help("Shelter stops at the room boundary, even when sound blends outside it.")
                slider("Reverb", zone.wet) { v in editor.modify { $0.reverb?.wet = v } }
                number("Decay · s", Double(zone.decay)) { v in editor.modify { $0.reverb?.decay = Float(v) } }
                slider("Damping", zone.damping) { v in editor.modify { $0.reverb?.damping = v } }
                slider("Outdoors", zone.outdoorGain) { v in editor.modify { $0.reverb?.outdoorGain = v } }
                number("Blend · m", Double(zone.blend)) { v in editor.modify { $0.reverb?.blend = Float(v) } }
                number("Priority", Double(zone.priority)) { v in
                    if let i = Int(exactly: v) { editor.modify { $0.reverb?.priority = i } }
                }
            }
        }
    }

    func soundMixer(_ mix: SoundMix) -> some View {
        func gain(_ name: String, _ key: WritableKeyPath<SoundMix, Float>) -> some View {
            slider(name, mix[keyPath: key], maximum: 2) { value in
                editor.environment { env in
                    var current = env.soundMix ?? SoundMix()
                    current[keyPath: key] = value
                    env.soundMix = current
                }
            }
        }
        return GroupPanel("Audio mixer", "slider.horizontal.3", expanded: false) {
            Toggle("Use recorded audio", isOn: Binding(get: { editor.game.usesRecordedAudio }, set: { editor.setRecordedAudio($0) }))
                .controlSize(.small)
                .help("Turn off all recorded cues and samples while keeping the scene’s sound assets and mix settings.")
            if !editor.game.usesRecordedAudio {
                Text("Only sounds from the simulation will play.").font(.caption).foregroundStyle(Ink.mint)
            }
            choice("Footwear", value: editor.game.footwear, options: editor.physicalMaterialKeys,
                   fallback: "Default · rubber", update: editor.setFootwear)
                .help("Footwear material used with the ground to calculate the sound of each step.")
            gain("Master", \.master)
            Divider()
            gain("Ambience", \.ambience)
            gain("Effects", \.effects)
            gain("Dialogue", \.dialogue)
            gain("Music", \.music)
            gain("Interface", \.interface)
            Button("Reset levels") { editor.environment { $0.soundMix = nil } }.controlSize(.small)
        }
    }

    func clothPanel(_ item: Entity, segments: Int) -> some View {
        GroupPanel("Cloth dynamics", "flag", expanded: item.cloth != nil) {
            if item.solid == true || item.body != nil || segments > 32 {
                Text("Use a plane with up to 32 segments and remove its collision body to enable cloth.")
                    .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle("Simulate cloth", isOn: Binding(get: { item.cloth != nil }, set: { on in
                    editor.modify { $0.cloth = on ? ClothSettings() : nil }
                })).controlSize(.small)
                if let sheet = item.cloth {
                    choice("Pin", value: sheet.pins.rawValue, options: ClothSettings.Pins.allCases.map(\.rawValue),
                           optional: false) { value in
                        if let value, let seam = ClothSettings.Pins(rawValue: value) { editor.modify { $0.cloth?.pins = seam } }
                    }
                    choice("Fabric", value: sheet.fabric?.preset.rawValue, options: FabricSettings.Preset.allCases.map(\.rawValue)) { name in
                        let preset = name.flatMap(FabricSettings.Preset.init(rawValue:))
                        if preset != sheet.fabric?.preset { editor.setFabric(preset) }
                    }.help("None uses simple bending. A preset replaces the physical material overrides.")
                    if let fabric = sheet.fabric {
                        fabricFields(fabric, id: item.id)
                    } else {
                        slider("Bending", sheet.bend) { v in editor.modify { $0.cloth?.bend = v } }
                    }
                    Toggle("Closed hem", isOn: Binding(get: { sheet.closedHem == true }, set: { editor.setClosedHem($0) }))
                        .controlSize(.small)
                        .help("Join the two faces with a rounded edge at the fabric thickness. Simple cloth uses 0.6 mm.")
                    slider("Damping", sheet.damping) { v in editor.modify { $0.cloth?.damping = v } }
                    slider("Gravity", sheet.gravity, maximum: 4) { v in editor.modify { $0.cloth?.gravity = v } }
                    slider("Wind", sheet.windResponse, maximum: 4) { v in editor.modify { $0.cloth?.windResponse = v } }
                    Toggle("World collisions", isOn: Binding(get: { sheet.collisions }, set: { on in
                        editor.modify { $0.cloth?.collisions = on }
                    })).controlSize(.small)
                }
            }
        }
    }

    func groomSettings(_ settings: HairSettings) -> some View {
        func update(_ change: (inout HairSettings) -> Void) {
            editor.modify { item in
                var current = item.hair ?? HairSettings()
                change(&current)
                item.hair = current == HairSettings() ? nil : current
            }
        }
        return VStack(alignment: .leading, spacing: 9) {
            Divider()
            Text("Guide physics").panelHeading()
            slider("Stiffness", settings.stiffness) { v in update { $0.stiffness = v } }
            slider("Damping", settings.damping) { v in update { $0.damping = v } }
            slider("Gravity", settings.gravity, maximum: 4) { v in update { $0.gravity = v } }
            slider("Wind", settings.windResponse, maximum: 4) { v in update { $0.windResponse = v } }
            Toggle("World collisions", isOn: Binding(get: { settings.collisions }, set: { on in
                update { $0.collisions = on }
            }))
            Toggle("Garments and sheets", isOn: Binding(get: { settings.clothCollisions }, set: { on in
                update { $0.clothCollisions = on }
            }))
            wearableResponse(settings.contactResponse, solids: settings.collisions) { response in
                update { $0.contactResponse = response }
            }
            ForEach(settings.capsules.indices, id: \.self) { i in
                let cap = settings.capsules[i]
                HStack {
                    Text("Capsule \(i + 1)").fontWeight(.medium)
                    Spacer()
                    GlyphButton("minus.circle", "Remove capsule") { update { $0.capsules.remove(at: i) } }
                }
                vector("Start · m", D3(cap.start)) { axis, v in update { $0.capsules[i].start[axis] = Float(v) } }
                vector("End · m", D3(cap.end)) { axis, v in update { $0.capsules[i].end[axis] = Float(v) } }
                number("Radius · m", Double(cap.radius)) { v in update { $0.capsules[i].radius = Float(v) } }
            }
            Button("Add collision capsule") {
                let height = editor.entity.flatMap { editor.game.shapes[$0.mesh]?.height } ?? 1
                let center = V3(0, -0.8 * height, 0)
                update { $0.capsules.append(HairCapsule(start: center, end: center, radius: 0.24 * height)) }
            }.controlSize(.small).disabled(settings.capsules.count >= 16)
        }
    }
}

struct PartMaterials: View {
    @ObservedObject var editor: Editor
    let item: Entity
    let model: Model
    @State private var index = 0

    var body: some View {
        DisclosureGroup("Per-part shaders") {
            let count = model.parts.count
            let part = min(index, count - 1)
            Stepper("Part \(part + 1) of \(count)", value: Binding(get: { part }, set: { index = $0 }), in: 0...(count - 1))
            let shape = model.parts[part].mesh
            let material = model.parts[part].material
            if let name = model.parts[part].materialName {
                Text(name).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.muted).help(name)
            }
            HStack {
                Text("\((shape.indices.count / 3).formatted()) triangles")
                if !shape.detailLevels.isEmpty { Text("· \(shape.detailLevels.count + 1) detail levels") }
            }.font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
            if let map = material.albedo { LabeledContent("Embedded albedo") { TextureDimensions(texture: map) } }
            if let map = material.normalMap { LabeledContent("Embedded normal") { TextureDimensions(texture: map) } }
            if let map = material.orm { LabeledContent("Embedded ORM") { TextureDimensions(texture: map) } }
            choice("Override", value: item.partShading?[part]?.rawValue, options: ShadingModel.allCases.map(\.rawValue)) { name in
                editor.modify { current in
                    var overrides = current.partShading ?? [:]
                    overrides[part] = name.flatMap(ShadingModel.init(rawValue:))
                    current.partShading = overrides.isEmpty ? nil : overrides
                }
            }
        }.controlSize(.small)
    }
}

struct FootstepBankPanel: View {
    @ObservedObject var editor: Editor
    @State private var surface = FootstepSurface.wood

    var body: some View {
        GroupPanel("Footstep library", "shoeprints.fill", expanded: false) {
            let bank = editor.game.footstepSounds
            let keys = bank[surface.rawValue] ?? []
            choice("Surface", value: surface.rawValue, options: FootstepSurface.allCases.map(\.rawValue), optional: false) { key in
                if let key, let value = FootstepSurface(rawValue: key) { surface = value }
            }
            if !editor.game.usesRecordedAudio {
                Text("The audio mixer has recorded playback turned off.").font(.caption).foregroundStyle(Ink.muted)
            } else if keys.isEmpty {
                Text("Using synthesized \(surface.rawValue) contacts.").font(.system(size: 11)).foregroundStyle(Ink.muted)
            }
            ForEach(Array(keys.enumerated()), id: \.offset) { i, name in
                HStack {
                    Text(name).lineLimit(1)
                    Spacer()
                    GlyphButton("minus.circle", "Remove this variation") {
                        var list = keys
                        list.remove(at: i)
                        replace(list)
                    }
                }
            }
            HStack {
                Menu("Add variation") {
                    ForEach(editor.soundKeys.filter { !keys.contains($0) }, id: \.self) { key in
                        Button(key) { replace(keys + [key]) }
                    }
                }.disabled(keys.count >= 32 || editor.soundKeys.allSatisfy(keys.contains))
                Button("Import WAV…") { editor.importPanel(kind: "audio", assign: false) }
            }.controlSize(.small)
        }
    }

    private func replace(_ keys: [String]) {
        var bank = editor.game.footstepSounds
        bank[surface.rawValue] = keys.isEmpty ? nil : keys
        editor.edit { try $0.setFootstepSounds(bank) }
    }
}
#endif
