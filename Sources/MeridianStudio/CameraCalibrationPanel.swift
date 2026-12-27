#if os(macOS)
import SwiftUI
import Foundation
import Meridian

/// Paste measurements from a plate or a survey. No footage source or tracker
/// is required. The editable result belongs to the camera active at this tick.
struct CameraCalibrationPanel: View {
    @ObservedObject var editor: Editor
    @State private var width = 1920.0
    @State private var height = 1080.0
    @State private var input = ""
    @State private var tolerance = 2.0
    @State private var result: CameraCalibration?

    var body: some View {
        GroupPanel("Match a plate", "camera.metering.center.weighted", expanded: false) {
            Text("Tick \(editor.sequenceTick) · 6 or more points at different depths. Paste one row per match, in metres and top-left pixels.")
            number("Width · px", width) { width = $0 }
            number("Height · px", height) { height = $0 }
            Text("World X Y Z, pixel X Y").font(.caption.monospaced())
            TextEditor(text: $input).font(.system(size: 11, design: .monospaced)).frame(height: 112)
            number("Max error · px", tolerance) { tolerance = $0 }
            HStack {
                Button("Solve") { solve(apply: false) }
                Spacer()
                Button("Key active camera") { solve(apply: true) }
                    .help("Replace the pose and lens angle on the camera bound at this tick. One undo step.")
                    .disabled(result == nil || (result?.maxPixels ?? .infinity) > tolerance)
            }.disabled(editor.playing)
            if let result {
                Text(String(format: "RMS %.3f px · max %.3f px", result.rmsPixels, result.maxPixels))
                if let mm = result.optics.focalLengthMM {
                    Text(String(format: "%.2f mm · roll %+.2f°", mm, result.optics.roll * 180 / .pi))
                }
                ScrollView {
                    Text(result.residuals.enumerated().map { i, delta in
                        String(format: "%3d  Δx %+.2f   Δy %+.2f", i + 1, delta.x, delta.y)
                    }.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                }.frame(maxHeight: 108)
            }
        }
        .onChange(of: input) { result = nil }
        .onChange(of: width) { result = nil }
        .onChange(of: height) { result = nil }
        .onChange(of: editor.sequenceTick) { result = nil }
        .onChange(of: editor.sequenceName) { result = nil }
    }

    private func solve(apply: Bool) {
        result = nil
        do {
            guard let w = Int(exactly: width), let h = Int(exactly: height) else {
                throw TrackError("Plate dimensions must be whole pixels")
            }
            var points = [D3](), pixels = [SIMD2<Double>]()
            for (index, line) in input.split(whereSeparator: \.isNewline).enumerated() {
                let row = line.split { $0.isWhitespace || $0 == "," }
                guard row.count == 5, let x = Double(row[0]), let y = Double(row[1]), let z = Double(row[2]),
                      let u = Double(row[3]), let v = Double(row[4]) else {
                    throw TrackError("Row \(index + 1) needs five numbers. Use X Y Z pixelX pixelY.")
                }
                points.append(D3(x, y, z))
                pixels.append(SIMD2<Double>(u, v))
            }
            let plate = CameraPlate(width: w, height: h, world: points, pixels: pixels)
            let name = editor.sequenceName, tick = editor.sequenceTick
            if apply {
                editor.edit("Match camera at tick \(tick)") { game in
                    result = try game.solveCamera(plate, in: name, at: tick, apply: true, maximumError: tolerance)
                }
            } else {
                result = try editor.game.solveCamera(plate, in: name, at: tick)
            }
        } catch { editor.report(error) }
    }
}
#endif
