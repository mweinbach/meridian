#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import UniformTypeIdentifiers

extension Editor {
    /// Accept the exact preview. One document edit owns both library insertion
    /// and reattachment to the model, just like the other pose clip tools.
    func acceptBVHTake(_ take: BVHTake) -> Bool {
        let name = take.report.name
        guard !playing, posedModel == take.clip.model, freeClipName(name) == name else {
            message = "Choose an unused clip name on the same model."
            return false
        }
        edit("Import BVH \(name)") { try $0.setPoseClip(take.clip, named: name) }
        guard game.poseClips[name] == take.clip else { return false }
        setPoseTarget(.clip(name))
        return true
    }
}

struct BVHImportButton: View {
    @ObservedObject var editor: Editor
    @State private var file: URL?

    var body: some View {
        Button("Import BVH…", systemImage: "figure.walk.motion") {
            let panel = NSOpenPanel()
            panel.title = "Import motion capture"
            panel.allowedContentTypes = [UTType(filenameExtension: "bvh") ?? .plainText]
            if panel.runModal() == .OK { file = panel.url }
        }.controlSize(.small).disabled(editor.posedModel == nil || editor.playing)
            .sheet(isPresented: Binding(get: { file != nil }, set: { if !$0 { file = nil } })) {
                if let file, let key = editor.posedModel, let target = editor.game.model(key) {
                    BVHSheet(editor: editor, file: file, model: key, target: target)
                }
            }
    }
}

private struct BVHSheet: View {
    @ObservedObject var editor: Editor
    let file: URL
    let model: String
    let target: Meridian.Model
    @State private var motion: BVHMotion?
    @State private var options = BVHOptions()
    @State private var name = ""
    @State private var tick = 0.0
    @State private var side = false
    @State private var take: BVHTake?
    @State private var busy = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Import \(file.lastPathComponent) onto \(model)", systemImage: "figure.walk.motion").font(.headline)
            if let motion {
                let preview = try? motion.preview(on: target, options: options)
                Text(String(format: "%d frames at %.3f fps  ·  %.3f s  →  %d ticks at 60 Hz", motion.frameCount,
                            1 / motion.frameTime, motion.seconds, motion.ticks)).monospacedDigit()
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Joint map").fontWeight(.semibold)
                            Spacer()
                            Button("Reset") { options.bones = [:]; options.ignore = [] }
                        }
                        Text("\(preview?.bones.count ?? 0) of \(motion.joints.count) matched")
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 5) {
                                ForEach(motion.joints, id: \.name) { joint in
                                    match(joint.name, auto: preview?.bones[joint.name])
                                }
                            }
                        }
                        if let preview {
                            Text(preview.warnings.joined(separator: " ")).foregroundStyle(.secondary)
                            if let problem = preview.problem { Text(problem).foregroundStyle(.orange) }
                        } else { Text("Choose a valid scale and a unique target for each override.").foregroundStyle(.orange) }
                    }.frame(width: 340)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 9) {
                            settings
                            locks(motion.ticks)
                            Button("Preview take") { renderTake(motion) }
                                .disabled(busy || preview == nil || preview?.problem != nil || name.isEmpty)
                            if let take { diagnostics(take) }
                        }
                    }.frame(width: 355)
                }.disabled(busy)
            }
            if busy { ProgressView().controlSize(.small) }
            if let error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Import clip") { accept() }.keyboardShortcut(.defaultAction)
                    .disabled(take == nil || busy || editor.playing)
            }
        }
        .padding(20).frame(width: 770, height: 620).font(.system(size: 12))
        .task {
            name = editor.freeClipName(file.deletingPathExtension().lastPathComponent)
            let source = file
            do {
                motion = try await Task.detached(priority: .userInitiated) {
                    try BVHMotion(data: Data(contentsOf: source, options: .mappedIfSafe))
                }.value
            } catch { self.error = String(describing: error) }
        }
        .onChange(of: options) { _, _ in take = nil; error = nil }
        .onChange(of: name) { _, _ in take = nil }
    }

    private func match(_ source: String, auto: String?) -> some View {
        HStack {
            Text(source).lineLimit(1).truncationMode(.middle).help(source)
            Spacer()
            Image(systemName: "arrow.right")
            Menu {
                Button("Automatic") { options.bones[source] = nil; options.ignore.remove(source) }
                Button("Skip") { options.bones[source] = nil; options.ignore.insert(source) }
                Divider()
                ForEach(target.jointNames, id: \.self) { joint in
                    Button(joint) { options.ignore.remove(source); options.bones[source] = joint }
                }
            } label: {
                let skipped = options.ignore.contains(source)
                Text(options.bones[source] ?? (skipped ? "Skipped" : auto ?? "Unmatched"))
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(skipped ? Ink.muted : auto == nil ? Ink.gold : Ink.mint)
            }.frame(width: 170)
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 7) {
            TextField("Clip name", text: $name)
            HStack {
                TextField("Meters per unit", value: $options.metersPerUnit, format: .number.precision(.fractionLength(0...8)))
                Button("cm") { options.metersPerUnit = 0.01 }
                Button("m") { options.metersPerUnit = 1 }
            }
            HStack {
                Picker("Up", selection: $options.up) { Text("Y").tag(BVHOptions.Up.y); Text("Z").tag(BVHOptions.Up.z) }
                Picker("Axes", selection: $options.handedness) {
                    Text("Right-handed").tag(BVHOptions.Handedness.right)
                    Text("Left-handed").tag(BVHOptions.Handedness.left)
                }
            }
            Picker("Reference", selection: $options.rest) {
                Text("Hierarchy offsets").tag(BVHOptions.Rest.offsets)
                Text("First frame at target rest").tag(BVHOptions.Rest.firstFrame)
            }
            Picker("Root", selection: $options.root) {
                ForEach(BVHOptions.Root.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            HStack {
                Text("Smooth jitter")
                Slider(value: $options.smoothing, in: 0...1)
                Text(options.smoothing, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
        }.controlSize(.small)
    }

    private func locks(_ end: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Detect planted feet", isOn: $options.detectContacts)
            Text("Manual plants replace detection on that foot. Select an ankle and inclusive ticks.").foregroundStyle(.secondary)
            ForEach(options.locks.indices, id: \.self) { i in
                HStack {
                    Picker("Foot", selection: $options.locks[i].foot) {
                        ForEach(target.jointNames, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().frame(maxWidth: .infinity)
                    TextField("From", value: $options.locks[i].from, format: .number).frame(width: 52)
                    Text("to")
                    TextField("Through", value: $options.locks[i].through, format: .number).frame(width: 52)
                    Button { options.locks.remove(at: i) } label: { Image(systemName: "minus.circle") }
                }
            }
            Button("Add foot lock") {
                let foot = target.jointNames.first { $0.lowercased().contains("foot") } ?? target.jointNames.first ?? ""
                options.locks.append(BVHFootLock(foot: foot, from: min(Int(tick), end - 1), through: end))
            }
        }.controlSize(.small)
    }

    private func diagnostics(_ take: BVHTake) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            BVHViewer(take: take, target: target, side: side, tick: tick)
            HStack {
                Toggle("Side", isOn: $side)
                Slider(value: $tick, in: 0...take.clip.duration, step: 1)
                Text("\(Int(tick))t").monospacedDigit()
            }
            Text("\(take.report.joints) animated joints, \(take.report.keys) key times")
            ForEach(take.report.contacts, id: \.interval) { row in
                let p = row.interval
                Text("\(p.foot)  \(p.from)…\(p.through)   " + String(format: "%.2f → %.2f mm", row.before * 1000, row.after * 1000))
            }
            ForEach(take.report.warnings, id: \.self) { Text($0).foregroundStyle(.orange) }
        }
    }

    private func renderTake(_ motion: BVHMotion) {
        let target = target, key = model, name = name, options = options
        busy = true
        error = nil
        take = nil
        Task {
            defer { busy = false }
            do {
                take = try await Task.detached(priority: .userInitiated) {
                    try motion.bake(on: target, model: key, name: name, options: options)
                }.value
                tick = 0
            } catch { self.error = String(describing: error) }
        }
    }

    private func accept() {
        guard let take, editor.acceptBVHTake(take) else { error = editor.message; return }
        dismiss()
    }
}

private struct BVHViewer: View {
    let take: BVHTake
    let target: Meridian.Model
    let side: Bool
    let tick: Double

    var body: some View {
        if let lines = try? take.skeleton(on: target, at: tick) {
            Canvas { context, size in
                let points = lines.flatMap { [$0.0, $0.1] }
                let x = points.map { CGFloat(side ? $0.z : $0.x) }, y = points.map { CGFloat($0.y) }
                let cx = ((x.min() ?? 0) + (x.max() ?? 0)) * 0.5, cy = ((y.min() ?? 0) + (y.max() ?? 0)) * 0.5
                let scale = min(size.width / max(0.01, (x.max() ?? 0) - (x.min() ?? 0)),
                                size.height / max(0.01, (y.max() ?? 0) - (y.min() ?? 0))) * 0.9
                func screen(_ p: V3) -> CGPoint {
                    CGPoint(x: size.width * 0.5 + (CGFloat(side ? p.z : p.x) - cx) * scale,
                            y: size.height * 0.5 - (CGFloat(p.y) - cy) * scale)
                }
                var path = Path()
                for (a, b) in lines { path.move(to: screen(a)); path.addLine(to: screen(b)) }
                context.stroke(path, with: .color(Ink.mint), lineWidth: 2)
            }.frame(height: 180).background(Ink.muted.opacity(0.10))
        }
    }
}
#endif
