#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// Frame scrubbing and the analysis source are local UI state. Only authored
/// controls and the finished observations enter the document and undo history.
struct CompositeFootageEditor: View {
    static let corners = [V2(0.25, 0.25), V2(0.75, 0.25), V2(0.75, 0.75), V2(0.25, 0.75)]
    @ObservedObject var editor: Editor
    let graph: CompositeGraph
    let node: CompositeNode
    @Binding var previewFrame: Int?
    let commit: (CompositeNode) -> Void
    @State private var sourceID: String?
    @State private var selectedVertex = 0
    @State private var plateImage: CGImage?
    @State private var analysis: Task<Void, Never>?
    @State private var problem: String?

    private var sources: [CompositeNode] { graph.nodes.filter { $0.plate != nil } }
    private var source: CompositeNode? {
        if node.plate != nil { return node }
        let preferred = sourceID ?? (node.kind == .key ? node.foreground : node.input)
        return sources.first { $0.id == preferred } ?? sources.first
    }
    private var frame: Int {
        previewFrame ?? editor.gradeScope.editPreview(in: editor)?.tick ?? editor.game.tick
    }
    private var platePath: String? {
        guard let plate = source?.plate else { return nil }
        let i = min(plate.paths.count - 1, max(0, frame - plate.firstFrame))
        return plate.paths[i]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if sources.count > 1 && node.plate == nil {
                Picker("Reference EXR", selection: Binding(get: { source?.id ?? "" }, set: { sourceID = $0 })) {
                    ForEach(sources) { Text($0.id).tag($0.id) }
                }
            }
            HStack {
                number("Graph frame", Double(frame)) { previewFrame = Int(min(Double(Int32.max), max(0, $0))) }
                Stepper("Frame", value: Binding(get: { frame }, set: { previewFrame = $0 }),
                        in: 0...Int(Int32.max)).labelsHidden()
            }
            if let plate = source?.plate {
                let end = plate.firstFrame + plate.paths.count - 1
                HStack {
                    Button("First") { previewFrame = plate.firstFrame }
                    if end > plate.firstFrame {
                        Slider(value: Binding(get: { Double(min(end, max(plate.firstFrame, frame))) },
                                              set: { previewFrame = Int($0) }),
                               in: Double(plate.firstFrame)...Double(end), step: 1)
                    }
                    Button("Last") { previewFrame = end }
                }
                Text("\(plate.paths.count) EXR · \(platePath ?? "")").lineLimit(1).truncationMode(.middle)
            }
            if node.track != nil || node.roto != nil || node.plate != nil {
                authoringCanvas
            }
            if let plate = node.plate {
                number("First frame", Double(plate.firstFrame)) { value in
                    var next = node
                    let limit = Int(Int32.max) - plate.paths.count + 1
                    let start = Int(min(Double(limit), max(0, value)))
                    next.plate?.firstFrame = start
                    previewFrame = start
                    commit(next)
                }
            }
            if let track = node.track, let sample = track.sample(at: frame) { tracking(track, sample) }
            if let roto = node.roto, let shape = roto.shape(at: frame) { rotoscoping(roto, shape) }
            if let key = node.key { keying(key) }
            if let problem { Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            Text("Refresh Preview above to see the graph output at this frame.").foregroundStyle(Ink.muted)
        }
        .controlSize(.small)
        .onDisappear { analysis?.cancel() }
    }

    private var authoringCanvas: some View {
        let points = node.track?.sample(at: frame)?.points ?? node.roto?.shape(at: frame)?.points ?? []
        let outline = node.roto?.outline(at: frame, size: V2(512, 288))
            .map { $0 / V2(512, 288) } ?? points
        let aspect = plateImage.map { CGFloat($0.width) / CGFloat($0.height) } ?? (16.0 / 9.0)
        return ZStack {
            Color.black
            if let plateImage {
                Image(decorative: plateImage, scale: 1).resizable()
            }
            if !points.isEmpty {
                FootageHandles(points: points, outline: outline, selected: $selectedVertex, onChange: correct)
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipped()
        .task(id: platePath) {
            plateImage = nil
            guard let path = platePath else { return }
            let root = editor.root, exposure = editor.exposure
            do {
                // A fast scrub should only decode the frame the user settles on.
                try await Task.sleep(for: .milliseconds(70))
                let preview = try await Task.detached(priority: .userInitiated) {
                    let image = try Compositor.loadImage(path, root: root)
                    let scale = min(1, 640 / Double(max(image.width, image.height)))
                    let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
                    let settings = try RenderSettings(width: w, height: h, exposure: exposure)
                    let rgb = DisplayTransform.filmic.rgb8(image.resampled(to: settings), settings: settings)
                    return CompositorOperations.cgImage(rgb: rgb, width: w, height: h)
                }.value
                try Task.checkCancellation()
                plateImage = preview
                problem = nil
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func change<T>(_ key: WritableKeyPath<CompositeNode, T?>, _ value: T) {
        var next = node
        next[keyPath: key] = value
        commit(next)
    }

    private func correct(_ points: [V2]) {
        do {
            if var track = node.track {
                try track.setSeed(frame: frame, points: points)
                change(\.track, track)
            } else if var roto = node.roto, let shape = roto.shape(at: frame) {
                try roto.setKey(.init(frame: frame, points: points, feather: shape.feather))
                change(\.roto, roto)
            }
        } catch { editor.report(error) }
    }

    @ViewBuilder private func tracking(_ track: CompositeTrack, _ sample: CompositeTrack.Sample) -> some View {
        HStack {
            Text("\(sample.state.rawValue.capitalized) · \(Int(sample.confidence * 100))%")
                .foregroundStyle(sample.state == .lost ? Color.orange : Color.primary)
            Spacer()
            if let lost = track.samples.first(where: { $0.state == .lost && $0.frame > frame }) {
                Button("Next loss · \(lost.frame)") { previewFrame = lost.frame }
            }
        }
        Picker("Warp", selection: Binding(get: { track.mode }, set: { mode in
            var next = track
            next.mode = mode
            change(\.track, next)
        })) {
            Text("Stabilize").tag(CompositeTrack.Mode.stabilize)
            Text("Match move").tag(CompositeTrack.Mode.matchMove)
            if sample.points.count == 4 { Text("Corner pin").tag(CompositeTrack.Mode.cornerPin) }
        }
        Text("Drag a handle to seed or correct this frame. Four corners run clockwise from top left.")
            .foregroundStyle(Ink.muted)
        HStack {
            Button("Set seed") { correct(sample.points) }
            Menu("Reset track") {
                Button("One point here") { reset(track, points: [V2(0.5, 0.5)]) }
                Button("Four corners here") { reset(track, points: Self.corners) }
            }
        }
        number("Search · px", Double(track.searchRadius)) { value in
            var next = track
            next.searchRadius = Int(min(64, max(1, value)))
            change(\.track, next)
        }
        number("Patch · px", Double(track.patchRadius)) { value in
            var next = track
            next.patchRadius = Int(min(12, max(2, value)))
            change(\.track, next)
        }
        number("Minimum confidence", Double(track.minimumConfidence)) { value in
            var next = track
            next.minimumConfidence = Float(min(1, max(0.1, value)))
            change(\.track, next)
        }
        if analysis != nil {
            Button("Cancel analysis") { analysis?.cancel() }
        } else if let plate = source?.plate {
            Button("Analyze seeds through last EXR") { analyze(track, plate) }
        } else {
            Text("Add a Plate to analyze a sequence. Manual seeds interpolate without one.").foregroundStyle(Ink.muted)
        }
    }

    private func reset(_ track: CompositeTrack, points: [V2]) {
        var next = track
        next.samples = [.init(frame: frame, points: points)]
        if points.count == 1 && next.mode == .cornerPin { next.mode = .matchMove }
        change(\.track, next)
    }

    private func analyze(_ track: CompositeTrack, _ plate: CompositePlate) {
        let root = editor.root, scope = editor.gradeScope, target = scope.title(in: editor)
        let end = plate.firstFrame + plate.paths.count - 1
        problem = nil
        let job = Task.detached(priority: .userInitiated) {
            try plate.analyze(track, root: root)
        }
        analysis = Task {
            defer { analysis = nil }
            do {
                let result = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: { job.cancel() }
                try Task.checkCancellation()
                guard editor.root == root, editor.gradeScope == scope, scope.title(in: editor) == target,
                      CompositorOperations.stack(for: scope, in: editor)?.graph == graph else {
                    throw StudioError.message("The grade changed during analysis. Analyze again to update this track.")
                }
                change(\.track, result)
                previewFrame = result.samples.first(where: { $0.state == .lost })?.frame ?? end
            } catch is CancellationError {
                return
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    @ViewBuilder private func rotoscoping(_ roto: CompositeRoto, _ shape: CompositeRoto.Key) -> some View {
        let vertex = min(selectedVertex, shape.points.count - 1)
        Text("Drag a vertex to key the shape. Adding or deleting a vertex updates every key.")
            .foregroundStyle(Ink.muted)
        HStack {
            Button("+ Point") {
                var next = roto
                for i in next.keys.indices {
                    let p = next.keys[i].points
                    let mid = (p[vertex] + p[(vertex + 1) % p.count]) * 0.5
                    next.keys[i].points.insert(mid, at: vertex + 1)
                }
                selectedVertex = vertex + 1
                change(\.roto, next)
            }.disabled(shape.points.count >= 128)
            Button("− Point") {
                var next = roto
                for i in next.keys.indices { next.keys[i].points.remove(at: vertex) }
                selectedVertex = max(0, vertex - 1)
                change(\.roto, next)
            }.disabled(shape.points.count <= 3)
            Text("\(vertex + 1) / \(shape.points.count)")
        }
        number("Feather · % height", Double(shape.feather) * 100) { value in
            var next = roto
            let key = CompositeRoto.Key(frame: frame, points: shape.points, feather: Float(min(25, max(0, value)) / 100))
            do { try next.setKey(key); change(\.roto, next) }
            catch { editor.report(error) }
        }
        number("Smoothness", Double(roto.smoothness)) { value in
            var next = roto
            next.smoothness = Float(min(1, max(0, value)))
            change(\.roto, next)
        }
        Toggle("Invert", isOn: Binding(get: { roto.invert }, set: { inverted in
            var next = roto
            next.invert = inverted
            change(\.roto, next)
        }))
        HStack {
            Button("Set key") { correct(shape.points) }
            Button("Delete key") {
                var next = roto
                next.keys.removeAll { $0.frame == frame }
                change(\.roto, next)
            }.disabled(roto.keys.count == 1 || shape.frame != frame)
            Menu("\(roto.keys.count) keys") {
                ForEach(roto.keys, id: \.frame) { key in Button("Frame \(key.frame)") { previewFrame = key.frame } }
            }
        }
    }

    @ViewBuilder private func keying(_ key: CompositeKey) -> some View {
        Picker("Screen", selection: Binding(get: { key.screen }, set: { value in
            var next = key
            next.screen = value
            change(\.key, next)
        })) {
            ForEach(CompositeKey.Screen.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }
        Picker("Output", selection: Binding(get: { key.view }, set: { value in
            var next = key
            next.view = value
            change(\.key, next)
        })) {
            ForEach(CompositeKey.View.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }
        number("Threshold", Double(key.threshold)) { value in
            var next = key
            next.threshold = Float(min(0.99, max(0, value)))
            change(\.key, next)
        }
        number("Softness", Double(key.softness)) { value in
            var next = key
            next.softness = Float(min(1, max(0.001, value)))
            change(\.key, next)
        }
        number("Spill suppression", Double(key.spill)) { value in
            var next = key
            next.spill = Float(min(1, max(0, value)))
            change(\.key, next)
        }
    }
}

private struct FootageHandles: View {
    let points: [V2]
    let outline: [V2]
    @Binding var selected: Int
    let onChange: ([V2]) -> Void
    @State private var dragged: V2?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Canvas { context, _ in
                func pixel(_ p: V2) -> CGPoint {
                    CGPoint(x: CGFloat(p.x) * size.width, y: CGFloat(p.y) * size.height)
                }
                if outline.count >= 3 {
                    var path = Path()
                    path.addLines(outline.map(pixel))
                    path.closeSubpath()
                    context.stroke(path, with: .color(.white), lineWidth: 1)
                }
                for (i, point) in points.enumerated() {
                    let center = pixel(i == selected ? dragged ?? point : point)
                    let rect = CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)
                    context.fill(Path(ellipseIn: rect), with: .color(i == selected ? .orange : .cyan))
                    context.stroke(Path(ellipseIn: rect), with: .color(.black), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                guard size.width > 0, size.height > 0 else { return }
                if dragged == nil {
                    func distance(_ p: V2) -> CGFloat {
                        let x = CGFloat(p.x) * size.width - event.startLocation.x
                        let y = CGFloat(p.y) * size.height - event.startLocation.y
                        return x * x + y * y
                    }
                    selected = points.indices.min { distance(points[$0]) < distance(points[$1]) } ?? 0
                }
                let x = Float(event.location.x / size.width), y = Float(event.location.y / size.height)
                dragged = V2(min(1, max(0, x)), min(1, max(0, y)))
            }.onEnded { _ in
                defer { dragged = nil }
                guard let dragged, points.indices.contains(selected), dragged != points[selected] else { return }
                var next = points
                next[selected] = dragged
                onChange(next)
            })
        }
    }
}
#endif
