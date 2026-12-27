#if os(macOS)
import Foundation
import Meridian
import SwiftUI

/// Preview a private value copy. Scrubbing, matching and editing a draft
/// must not advance the world, write film keys or dirty the undo history.
struct LocomotionPanel: View {
    @ObservedObject var editor: Editor
    let avatar: PlayerAvatar
    let model: Model
    @State private var draft = ""
    @State private var player: LocomotionPlayer?
    @State private var bones: [(V3, V3)] = []
    @State private var speed = Float.zero
    @State private var lateral = Float.zero
    @State private var turn = Float.zero
    @State private var grounded = true
    @State private var error: String?
    @State private var turnClip = ""
    @State private var stopClip = ""

    var body: some View {
        DisclosureGroup("Gameplay animation") {
            VStack(alignment: .leading, spacing: 7) {
                optionalClip("Turn", $turnClip)
                optionalClip("Stop", $stopClip)
                Button("Draft from player clips") { preset() }
                TextEditor(text: $draft)
                    .font(.system(size: 10, design: .monospaced)).frame(height: 145)
                    .onChange(of: draft) { _, _ in player = nil; bones = [] }
                HStack {
                    Button("Preview") { prepare() }.disabled(draft.isEmpty)
                    Button("Apply") {
                        let text = draft
                        editor.edit("Set gameplay animation") { game in
                            try game.setLocomotion(JSONDecoder().decode(LocomotionGraph.self, from: Data(text.utf8)))
                        }
                    }.disabled(draft.isEmpty || editor.playing)
                    if avatar.locomotion != nil {
                        Button("Clear") { editor.edit("Clear gameplay animation") { try $0.setLocomotion(nil) } }
                            .disabled(editor.playing)
                    }
                }
                if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                if let player {
                    skeleton
                    slider("Forward", $speed, -6...6)
                    slider("Right", $lateral, -6...6)
                    slider("Turn", $turn, -6...6)
                    Toggle("Grounded", isOn: $grounded)
                    HStack {
                        Button("+1 tick") { advance(1) }
                        Button("+6") { advance(6) }
                        Button("+60") { advance(60) }
                        Button("Reset") { prepare() }
                    }
                    decision(player.report)
                }
            }
            .font(.caption)
            .onAppear { load() }
            .onChange(of: avatar) { _, _ in load() }
        }
    }

    private func optionalClip(_ title: String, _ selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("None").tag("")
            ForEach(model.animations, id: \.self) { Text($0).tag($0) }
        }
    }

    private func slider(_ title: String, _ value: Binding<Float>, _ range: ClosedRange<Float>) -> some View {
        HStack {
            Text(title).frame(width: 45, alignment: .leading)
            Slider(value: value, in: range, step: 0.1)
            Text(String(format: "%.1f", value.wrappedValue)).monospacedDigit().frame(width: 32)
        }
    }

    private var skeleton: some View {
        let lines = bones
        return Canvas { context, size in
            let points = lines.flatMap { [$0.0, $0.1] }
            guard let a = points.first else { return }
            var low = a, high = a
            for p in points {
                for axis in 0..<3 {
                    low[axis] = min(low[axis], p[axis])
                    high[axis] = max(high[axis], p[axis])
                }
            }
            let center = (low + high) * 0.5, span = high - low
            let scale = min(Float(size.width - 12) / max(0.1, span.x + 0.6 * span.z),
                            Float(size.height - 12) / max(0.1, span.y))
            func project(_ v: V3) -> CGPoint {
                let p = (v - center) * scale
                return CGPoint(x: size.width / 2 + CGFloat(p.x + 0.6 * p.z), y: size.height / 2 - CGFloat(p.y))
            }
            var path = Path()
            for line in lines {
                path.move(to: project(line.0))
                path.addLine(to: project(line.1))
            }
            context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
        }.frame(height: 148).accessibilityLabel("Sampled rig pose")
    }

    @ViewBuilder private func decision(_ report: LocomotionReport) -> some View {
        Text("\(report.state) · tick \(report.ticks) · phase \(report.phase, specifier: "%.3f")").bold()
        if let from = report.fadingFrom { Text("\(from) → \(report.state) · \(report.fadeWeight, specifier: "%.2f")") }
        ForEach(report.samples.indices, id: \.self) { i in
            let take = report.samples[i]
            Text("\(take.clip) · \(take.seconds, specifier: "%.3f") s · \(take.weight, specifier: "%.2f")")
        }
        if let i = report.rule { Text("Transition \(i + 1)") }
        if let input = report.trigger {
            Text("At entry · \(input.speed, specifier: "%.2f") m/s · turn \(input.turn, specifier: "%.2f") rad/s")
        }
        ForEach(report.conditions.indices, id: \.self) { i in
            let c = report.conditions[i]
            Text("\(c.parameter.rawValue) in \(c.minimum.map { String($0) } ?? "−∞")…\(c.maximum.map { String($0) } ?? "∞")")
        }
        if let hit = report.match {
            Text("Matched \(hit.clip) at \(hit.seconds, specifier: "%.3f") s · \(hit.evaluated) candidates")
            Text("Pose \(hit.poseCost, specifier: "%.4f") · path \(hit.trajectoryCost, specifier: "%.4f")")
        }
    }

    private func load() {
        player = nil
        bones = []
        error = nil
        guard let graph = avatar.locomotion else { draft = ""; return }
        encode(graph)
    }

    private func encode(_ graph: LocomotionGraph) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            draft = String(decoding: try encoder.encode(graph), as: UTF8.self)
            error = nil
        } catch { self.error = String(describing: error) }
    }

    private func preset() {
        do {
            encode(try avatar.locomotionPreset(on: model, turn: turnClip.isEmpty ? nil : turnClip,
                                               stop: stopClip.isEmpty ? nil : stopClip))
        } catch { self.error = String(describing: error) }
    }

    private func prepare() {
        do {
            let graph = try JSONDecoder().decode(LocomotionGraph.self, from: Data(draft.utf8))
            let preview = try LocomotionPlayer(graph, on: model, leftFoot: avatar.leftFoot, rightFoot: avatar.rightFoot)
            bones = try preview.previewBones(on: model)
            player = preview
            error = nil
        } catch { player = nil; self.error = String(describing: error) }
    }

    private func advance(_ ticks: Int) {
        guard var preview = player else { return }
        do {
            try preview.play(LocomotionInput(forward: speed, lateral: lateral, turn: turn, grounded: grounded), ticks: ticks)
            bones = try preview.previewBones(on: model)
            player = preview
            error = nil
        } catch { self.error = String(describing: error) }
    }
}
#endif
