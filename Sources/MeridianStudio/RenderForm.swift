#if os(macOS)
import AppKit
import Meridian
import SwiftUI

extension RenderJobRenderer {
    var title: String {
        switch self { case .metal: "Metal raster"; case .software: "CPU raster"; case .metalPath: "Metal path tracer"; case .cpuPath: "CPU path tracer" }
    }
}

extension MovieCodec {
    var title: String { switch self { case .h264: "H.264"; case .hevc10: "HEVC 10-bit"; case .prores422HQ: "ProRes 422 HQ"; case .prores4444: "ProRes 4444" } }
}

extension DisplayTransform {
    var title: String {
        switch self { case .filmic: "Filmic sRGB"; case .filmicRec709: "Filmic Rec.709"; case .agx: "AgX"; case .agxPunchy: "AgX Punchy"; case .pq: "HDR PQ"; case .hlg: "HDR HLG"; case .linear: "Linear" }
    }
}

extension RenderPass {
    var title: String {
        switch self {
        case .uv: "UV"
        case .ao: "AO"
        default: rawValue.capitalized
        }
    }
}

/// Shot, image, renderer and output settings for one render job.
struct RenderForm: View {
    @ObservedObject var editor: Editor
    @Binding var draft: RenderDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupPanel("Shot", "film") {
                row("Source") {
                    Menu(draft.sequence ?? "World clock") {
                        ForEach(editor.game.cutscenes.keys.sorted(), id: \.self) { name in
                            Button(name) { draft.sequence = name; draft.frames = nil; draft.name = name; draft.cut = RenderCut() }
                        }
                        Divider()
                        Button("World clock") { draft.sequence = nil; draft.frames = draft.frames ?? 120; draft.cut = RenderCut() }
                    }.menuStyle(.borderlessButton).fixedSize()
                }
                RenderCutFields(editor: editor, draft: $draft)
                if draft.cut.source == .range {
                    row("Start frame") { NumberField(value: Double(draft.startFrame), fieldLabel: "Start frame") { draft.startFrame = max(0, Int($0)) }.frame(width: 110) }
                    if draft.sequence != nil {
                        Toggle("Render to the end of the sequence", isOn: Binding(get: { draft.frames == nil },
                            set: { draft.frames = $0 ? nil : draft.frameCount(in: editor.game) ?? 120 }))
                    }
                    if let frames = draft.frames {
                        row("Frames") { NumberField(value: Double(frames), fieldLabel: "Frames") { draft.frames = max(1, Int($0)) }.frame(width: 110) }
                    }
                }
            }
            GroupPanel("Image", "photo") {
                row("Size") {
                    Menu("\(draft.width) × \(draft.height)") {
                        ForEach(RenderDraft.sizes, id: \.0) { size in
                            Button("\(size.0) × \(size.1)") { draft.width = size.0; draft.height = size.1 }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                }
                row("Width") { NumberField(value: Double(draft.width), fieldLabel: "Width") { draft.width = Int($0) }.frame(width: 110) }
                row("Height") { NumberField(value: Double(draft.height), fieldLabel: "Height") { draft.height = Int($0) }.frame(width: 110) }
                row("Frame rate") {
                    Picker("", selection: $draft.pictureRate) { ForEach(FrameRate.choices, id: \.self) { Text("\($0.description) fps").tag($0) } }
                        .labelsHidden().frame(width: 144)
                }
                row("Shutter") {
                    Picker("", selection: $draft.shutter) {
                        ForEach(RenderDraft.shutters, id: \.self) { Text($0 == 0 ? "Off" : "\(Int($0))°").tag($0) }
                    }.labelsHidden().frame(width: 100).help("Motion blur: the share of each frame the shutter is open")
                }
            }
            RenderTimingFields(editor: editor, draft: $draft)
            GroupPanel("Renderer", "cpu") {
                row("Renderer") {
                    Picker("", selection: $draft.renderer) {
                        ForEach(RenderJobRenderer.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().frame(width: 150)
                }
                if draft.renderer.traces {
                    row("Samples") { NumberField(value: Double(draft.samples), fieldLabel: "Samples") { draft.samples = Int($0) }.frame(width: 110) }
                    row("Bounces") { NumberField(value: Double(draft.bounces), fieldLabel: "Bounces") { draft.bounces = Int($0) }.frame(width: 110) }
                    row("Noise limit") {
                        TextField("Off", text: Binding(
                            get: { ViewportRenderSettings.formatNoiseThreshold(draft.noiseThreshold) },
                            set: {
                                let parsed = ViewportRenderSettings.parseNoiseThreshold($0)
                                draft.noiseThreshold = parsed
                                if parsed == nil { draft.minSamples = nil }
                            }
                        )).textFieldStyle(.roundedBorder).frame(width: 110).multilineTextAlignment(.trailing)
                    }
                    if draft.noiseThreshold != nil {
                        row("Min samples") {
                            TextField("\(min(draft.samples, AdaptiveSampling.defaultMinSamples))", text: Binding(
                                get: { ViewportRenderSettings.formatMinSamples(draft.minSamples) },
                                set: { draft.minSamples = ViewportRenderSettings.parseMinSamples($0, samples: draft.samples) }
                            )).textFieldStyle(.roundedBorder).frame(width: 110).multilineTextAlignment(.trailing)
                        }
                    }
                    if draft.renderer == .metalPath { Toggle("Denoise", isOn: $draft.denoise) }
                    row("Temporal denoise") {
                        Picker("", selection: $draft.temporalDenoise) {
                            Text("Off").tag(Float(0))
                            Text("Half").tag(Float(0.5))
                            Text("Full").tag(Float(1))
                        }.labelsHidden().frame(width: 110)
                            .help("Reuse the previous pose on matching surfaces. PNG sequences and movies only.")
                    }
                    if draft.temporalDenoise > 0 {
                        Text("Seeks trace one earlier frame. Cuts start fresh. Pass files stay unfiltered.")
                            .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            GroupPanel("Output", "square.and.arrow.down") {
                row("Format") {
                    Picker("", selection: $draft.output) { ForEach(RenderDraft.Output.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .labelsHidden().frame(width: 150)
                }
                if draft.output != .exr {
                    row("Colour") {
                        Picker("", selection: $draft.transform) {
                            Text("Follow grade").tag(DisplayTransform?.none)
                            ForEach(DisplayTransform.allCases.filter { $0 != .linear }, id: \.self) {
                                Text($0.title).tag(DisplayTransform?.some($0))
                            }
                        }.labelsHidden().frame(width: 150)
                    }
                    if draft.transform == nil {
                        Text("Inherits the saved view. PNG and SDR-only movies use Filmic for HDR or linear views.")
                            .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if draft.movie {
                    row("Codec") {
                        Picker("", selection: $draft.codec) { ForEach(MovieCodec.allCases, id: \.self) { Text($0.title).tag($0) } }
                            .labelsHidden().frame(width: 150)
                    }
                    Toggle("Include audio", isOn: $draft.audio)
                    Toggle("Show the game HUD", isOn: $draft.hud)
                } else {
                    if draft.output == .exr {
                        row("EXR layout") {
                            Picker("", selection: $draft.exrLayout) {
                                Text("Scanlines").tag(EXRLayout.scanline)
                                Text("Tiles").tag(EXRLayout.tiled)
                                Text("Multipart").tag(EXRLayout.multipart)
                                Text("Tiled multipart").tag(EXRLayout.tiledMultipart)
                            }.labelsHidden().frame(width: 150)
                        }
                        row("Compression") {
                            Picker("", selection: $draft.compression) {
                                ForEach(EXRCompression.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                            }.labelsHidden().frame(width: 100)
                        }
                    }
                    if draft.supportsPasses {
                        Text("Passes").foregroundStyle(Ink.muted)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), alignment: .leading)], alignment: .leading, spacing: 4) {
                            ForEach(RenderPass.allCases, id: \.self) { pass in
                                Toggle(pass.title, isOn: Binding(get: { draft.passes.contains(pass) },
                                    set: { if $0 { draft.passes.insert(pass) } else { draft.passes.remove(pass) } }))
                            }
                        }
                    }
                }
                row("Name") { TextField("Name", text: $draft.name).textFieldStyle(.roundedBorder).frame(width: 150) }
                HStack {
                    Text(draft.folder.path).lineLimit(1).truncationMode(.head).foregroundStyle(Ink.muted).help(draft.path)
                    Spacer()
                    Button("Choose…", action: chooseFolder).controlSize(.small)
                }
                Toggle("Replace existing files", isOn: $draft.overwrite)
            }
        }.toggleStyle(.checkbox)
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            Text(label).foregroundStyle(Ink.muted)
            Spacer()
            content().frame(minWidth: 100, alignment: .trailing)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = draft.folder
        panel.prompt = "Render Here"
        if panel.runModal() == .OK, let url = panel.url { draft.folder = url }
    }
}
#endif
