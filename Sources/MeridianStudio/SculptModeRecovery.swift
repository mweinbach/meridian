#if os(macOS)
import Foundation
import Meridian
import SwiftUI

extension Editor {
    /// Inspect the real subdivision result in the live mesh. The plain sculpt
    /// remains in Game until Apply so cancelling cannot create a history step.
    func previewSculptRecovery(checkpoint: String, shape: String? = nil,
                               options: MultiresRecoveryOptions = .init()) throws {
        guard !playing, let mode = sculptMode, let bench = sculptBench, bench.session == nil else {
            throw StudioError.message("Finish the stroke and stop playback before recovering detail.")
        }
        finishGesture()
        endSculptPreview(apply: false)
        let result = try game.previewMultiresRecovery(mode.name, checkpoint: checkpoint, shape: shape, options: options)
        let marked = try result.preview()
        bench.preview = game.sculpt(mode.name)
        objectWillChange.send()
        bench.detailRecovery = result
        do {
            try bench.show(marked)
            try bench.hide([])
            try bench.setTints(mask: true, groups: false)
        } catch {
            endSculptPreview(apply: false)
            throw error
        }
        invalidate()
    }

    func applySculptRecovery() throws {
        guard !playing, let mode = sculptMode, let bench = sculptBench, bench.session == nil,
              bench.preview != nil, let result = bench.detailRecovery else {
            throw StudioError.message("Preview the recovery before applying it.")
        }
        let name = mode.name
        let state = editorState, before = try game.sculptState(name)
        try game.applyMultiresRecovery(result, named: name)
        let after = try game.sculptState(name)
        let step = SculptStep(name: name, edit: .restore(before: before, after: after), action: .notes)
        record("Recover multires detail", .sculpt(step), before: state)
        endSculptPreview(apply: false)
    }
}

struct SculptRecoveryPanel: View {
    @ObservedObject var editor: Editor
    let mode: SculptMode
    @State private var checkpoint = ""
    @State private var shape = ""
    @State private var options = MultiresRecoveryOptions()
    @State private var distance: Float = 0
    @State private var featureAngle: Float = 180

    var body: some View {
        let saved = editor.game.multiresRecoveryCheckpoints(mode.name)
        if let first = saved.first {
            Divider()
            Text("Recover detail").font(.headline)
            if let report = editor.sculptBench?.detailRecovery?.report {
                summary(report)
            } else {
                let label = saved.contains(checkpoint) ? checkpoint : first
                controls(saved, label: label)
                Button("Preview recovery") {
                    var request = options
                    request.maxDistance = distance == 0 ? nil : distance
                    if options.preserveFeatures && featureAngle < 180 { request.featureAngle = featureAngle * .pi / 180 }
                    do {
                        try editor.previewSculptRecovery(checkpoint: label, shape: shape.isEmpty ? nil : shape, options: request)
                    } catch { editor.report(error) }
                }
                .controlSize(.small)
                .disabled(editor.playing || editor.sculptBench?.session != nil)
            }
        }
    }

    private func controls(_ saved: [String], label: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("Detail", selection: Binding(get: { label }, set: { checkpoint = $0 })) {
                ForEach(saved, id: \.self) { Text($0).tag($0) }
            }
            Picker("Cage", selection: $shape) {
                Text("Edited surface").tag("")
                ForEach(editor.game.shapes.keys.sorted(), id: \.self) { key in
                    Text(key).tag(key)
                }
            }
            Stepper("Levels \(options.levels)", value: $options.levels, in: 1...MultiresSculpt.maximumLevel)
            Stepper("Budget \(options.memoryBytes >> 20) MiB", value: $options.memoryBytes,
                    in: (64 << 20)...(2048 << 20), step: 64 << 20)
            HStack {
                Text("Reach (m)")
                TextField("Auto", value: $distance, format: .number).textFieldStyle(.roundedBorder)
            }.help("Zero uses 8% of the saved surface diagonal")
            Stepper("Normal gate \(Int((options.normalAngle * 180 / .pi).rounded()))°",
                    value: $options.normalAngle, in: (5 * .pi / 180)...Float.pi, step: .pi / 36)
            Toggle("Protect open borders", isOn: $options.preserveBoundary)
            Toggle("Protect sharp edges and creases", isOn: $options.preserveFeatures)
            if options.preserveFeatures {
                Stepper(featureAngle == 180 ? "Marked edges only" : "Also crease at \(Int(featureAngle))°",
                        value: $featureAngle, in: 5...180, step: 5)
            }
            Toggle("Painted mask", isOn: $options.transferMasks)
            Toggle("Face groups", isOn: $options.transferGroups)
            Toggle("Missing UVs and material parts", isOn: $options.transferPaint)
            Stepper("Allow \(Int((options.maxMissFraction * 100).rounded()))% missed",
                    value: $options.maxMissFraction, in: 0...1, step: 0.05)
        }
        .controlSize(.small).font(.system(size: 11))
    }

    @ViewBuilder private func summary(_ report: MultiresRecoveryReport) -> some View {
        Text("L\(report.sourceLevel) → L\(report.levels) · \(report.projected) matched · \(report.missed) missed · \(report.clamped) clamped")
        Text("Mean / maximum error (m)")
        Text("\(report.sourceMissed) / \(report.sourceSamples) saved samples outside reach · \(report.estimatedBytes >> 20) MiB estimated")
        Text(String(format: "New to saved   %.4g / %.4g\nSaved to new   %.4g / %.4g",
                    report.meanError, report.maxError, report.sourceMeanError, report.sourceMaxError))
            .font(.system(size: 10.5, design: .monospaced))
        Text("Unmatched mask samples \(report.unmatchedMasks) · group samples \(report.unmatchedGroups)")
        if report.rejectedPaint {
            Text("Incomplete UV or material coverage. The cage keeps its own layout.")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if report.missed > 0 {
            Text("The preview mask marks missed vertices. The recovered paint is kept separately.")
                .font(.caption).fixedSize(horizontal: false, vertical: true)
        }
        if !report.canApply {
            Text("Too few matches. Cancel and check the cage, reach and normals.")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Cancel") { editor.endSculptPreview(apply: false) }
            Button("Apply recovery") {
                do { try editor.applySculptRecovery() } catch { editor.report(error) }
            }.disabled(!report.canApply || editor.playing)
        }.controlSize(.small)
    }
}
#endif
