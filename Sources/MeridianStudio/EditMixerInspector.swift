#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Meridian

/// A single selected channel fits the existing Audio inspector. Reading the
/// live preview's meters never renders a second block or starts a new player.
struct EditMixerInspector: View {
    @ObservedObject var editor: Editor
    let edit: Edit
    let duration: Int
    @State private var selection = EditAudioMix.masterName
    @State private var bounce: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Mixer").fontWeight(.semibold)
                Spacer()
                if edit.audioMix == nil {
                    Button("Add buses") { editor.changeMixer("Enable mixer") { _ in } }
                } else {
                    Menu {
                        Button("Remove mixer and routing", role: .destructive) { editor.removeMixer() }
                    } label: { Image(systemName: "ellipsis.circle") }.fixedSize()
                }
                if let bounce {
                    Button("Cancel WAV") { bounce.cancel() }
                } else {
                    Menu("Export WAV") {
                        Button("Full mix…") { export(stem: nil) }
                        if let mix = edit.audioMix {
                            Divider()
                            ForEach(mix.buses, id: \.name) { bus in
                                Button("\(bus.name) stem…") { export(stem: bus.name) }
                            }
                        }
                    }.fixedSize()
                }
            }
            if let mix = edit.audioMix {
                let bus = mix.buses.first { $0.name == selection } ?? mix.master
                HStack {
                    Picker("Scene", selection: Binding(get: { mix.defaultBus }, set: { editor.setDefaultBus($0) })) {
                        ForEach(mix.buses, id: \.name) { Text($0.name).tag($0.name) }
                    }.help("Destination of scene sound, linked audio and tracks set to Default")
                    Button("+ Bus") { addBus(to: mix) }.disabled(mix.buses.count >= EditAudioMix.maximumBuses)
                }
                HStack {
                    Picker("Strip", selection: Binding(get: { bus.name }, set: { selection = $0 })) {
                        ForEach([mix.master] + mix.buses, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    if bus.name != EditAudioMix.masterName {
                        Entry(value: bus.name, numeric: false, fieldLabel: "Rename bus") { text in
                            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            editor.replaceBus(bus.name, with: name)
                            if editor.openEdit?.audioMix?.buses.contains(where: { $0.name == name }) == true { selection = name }
                        }.frame(width: 80, height: 22).padding(.horizontal, 5).well()
                        GlyphButton("trash", "Remove bus and return its inputs to the default route") {
                            editor.replaceBus(bus.name, with: nil)
                            selection = EditAudioMix.masterName
                        }.disabled(mix.buses.count == 1)
                    }
                }
                let preview = editor.shotCache.preview
                let player = preview?.edit == editor.shots.edit && preview?.token == editor.token ? preview?.player : nil
                let meter = bus.name == EditAudioMix.masterName ? player?.masterMeter : player?.busMeter(bus.name)
                MixerStrip(editor: editor, bus: bus, meter: meter, duration: Double(duration)).id(bus.name)
            }
        }.controlSize(.small)
    }

    private func addBus(to mix: EditAudioMix) {
        var i = 1
        while mix.buses.contains(where: { $0.name == "Aux \(i)" }) { i += 1 }
        let name = "Aux \(i)"
        editor.changeMixer("Add audio bus") { $0.buses.append(EditAudioBus(name)) }
        selection = name
    }

    private func export(stem: String?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        let title = (editor.shots.edit ?? "Edit") + " - " + (stem ?? "Mix")
        panel.nameFieldStringValue = title.replacingOccurrences(of: "/", with: "-") + ".wav"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        bounce = Task {
            defer { bounce = nil }
            do {
                try await bounceAudio(try editor.game.fork(), edit: edit, stem: stem, url: url)
                editor.message = "Exported \(url.lastPathComponent)"
            } catch is CancellationError { editor.message = "WAV export cancelled." }
            catch { editor.report(error) }
        }
    }
}

@concurrent private func bounceAudio(_ scene: sending Game, edit: Edit, stem: String?, url: URL) async throws {
    try EditAudioExport.write(edit, game: scene, to: url, stem: stem, cancelled: { Task.isCancelled })
}

private struct MixerStrip: View {
    let editor: Editor
    let bus: EditAudioBus
    let meter: EditAudioMeter?
    let duration: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Mute", isOn: flag(\.mute))
                if bus.name != EditAudioMix.masterName { Toggle("Solo", isOn: flag(\.solo)) }
                Spacer()
                let db = meter?.dBFS ?? -120
                Text(db > -120 ? String(format: "%.1f dBFS", db) : "−∞ dBFS")
                    .monospacedDigit().foregroundStyle(db > 0 ? Color.red : Ink.text)
            }
            ProgressView(value: Double(min(1, meter?.level ?? 0)))
                .tint((meter?.beforeLimit ?? 0) > (bus.ceiling ?? 1) ? Color.orange : Ink.mint)
                .help("Stereo sample peak. Orange indicates an over or active limiter.")
            HStack {
                number("Gain", bus.gain ?? 1, 0...4) { $0.gain = $1 }
                number("Pan", bus.pan ?? 0, -1...1) { $0.pan = $1 }
            }
            HStack {
                number("Low dB", bus.lowDB ?? 0, -18...18) { $0.lowDB = $1 }
                number("High dB", bus.highDB ?? 0, -18...18) { $0.highDB = $1 }
            }
            HStack {
                Toggle("Compress", isOn: Binding(
                    get: { bus.compressor != nil },
                    set: { on in editor.changeStrip(bus.name) { $0.compressor = on ? .init() : nil } }
                ))
                if let compressor = bus.compressor {
                    number("dB", compressor.thresholdDB, -60...0) { $0.compressor?.thresholdDB = $1 }
                    number("Ratio", compressor.ratio, 1...20) { $0.compressor?.ratio = $1 }
                }
            }
            HStack {
                Toggle("Limiter", isOn: Binding(
                    get: { bus.ceiling != nil },
                    set: { on in editor.changeStrip(bus.name) { $0.ceiling = on ? 0.98 : nil } }
                ))
                if let ceiling = bus.ceiling { number("Ceiling", ceiling, 0.01...1) { $0.ceiling = $1 } }
            }
            if bus.name != EditAudioMix.masterName {
                HStack {
                    Toggle("Wet delay", isOn: Binding(
                        get: { bus.delayTicks != nil },
                        set: { on in editor.changeStrip(bus.name) { $0.delayTicks = on ? 6 : nil } }
                    )).help("Delays the entire bus. Send to this bus for an echo alongside a dry clip.")
                    if let ticks = bus.delayTicks {
                        number("Ticks", Float(ticks), 1...30) { $0.delayTicks = Int($1.rounded()) }
                        Text("\(ticks * 1000 / 60) ms")
                    }
                }
            }
            MixAutomation(editor: editor, lane: .gain(bus.name), curve: bus.gainCurve, duration: duration)
            MixAutomation(editor: editor, lane: .pan(bus.name), curve: bus.panCurve, duration: duration)
        }.toggleStyle(.checkbox)
    }

    private func flag(_ key: WritableKeyPath<EditAudioBus, Bool?>) -> Binding<Bool> {
        Binding(get: { bus[keyPath: key] == true },
                set: { on in editor.changeStrip(bus.name) { $0[keyPath: key] = on ? true : nil } })
    }

    private func number(_ label: String, _ value: Float, _ range: ClosedRange<Float>,
                        set: @escaping (inout EditAudioBus, Float) -> Void) -> some View {
        HStack(spacing: 3) {
            Text(label)
            NumberField(value: Double(value), fieldLabel: "\(bus.name) \(label)") { v in
                editor.changeStrip(bus.name) { set(&$0, max(range.lowerBound, min(range.upperBound, Float(v)))) }
            }.frame(width: 49)
        }
    }
}

struct EditClipRouting: View {
    let editor: Editor
    let mix: EditAudioMix
    let index: Int
    let track: EditAudioClip

    var body: some View {
        let route = track.bus ?? mix.defaultBus
        HStack(spacing: 4) {
            Picker("Bus", selection: Binding(get: { track.bus ?? "" }, set: { name in
                editor.updateAudioTrack(index, label: "Route audio") { clip in
                    clip.bus = name.isEmpty ? nil : name
                    if clip.send?.bus == (clip.bus ?? mix.defaultBus) { clip.send = nil }
                }
            })) {
                Text("Default").tag("")
                ForEach(mix.buses, id: \.name) { Text($0.name).tag($0.name) }
            }
            Text("Pan")
            NumberField(value: Double(track.pan ?? 0), fieldLabel: "Clip pan") { value in
                editor.updateAudioTrack(index, label: "Clip pan") { $0.pan = Float(max(-1, min(1, value))) }
            }.frame(width: 46)
        }.controlSize(.small)
        HStack(spacing: 4) {
            Picker("Send", selection: Binding(get: { track.send?.bus ?? "" }, set: { name in
                editor.updateAudioTrack(index, label: "Audio send") {
                    $0.send = name.isEmpty ? nil : EditAudioSend(bus: name, gain: track.send?.gain ?? 0.25)
                }
            })) {
                Text("Off").tag("")
                ForEach(mix.buses.filter { $0.name != route }, id: \.name) { Text($0.name).tag($0.name) }
            }
            if let send = track.send {
                Text("Level")
                NumberField(value: Double(send.gain), fieldLabel: "Send gain") { value in
                    editor.updateAudioTrack(index, label: "Send gain") { $0.send?.gain = Float(max(0, min(1, value))) }
                }.frame(width: 46)
            }
        }.controlSize(.small)
    }
}
#endif
