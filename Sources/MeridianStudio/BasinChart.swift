#if os(macOS)
import Meridian
import SwiftUI

/// Local X increases to the right and Z down the chart. The grid and the
/// readout both use cell centers, so dry banks remain distinct from water.
struct BasinChart: View {
    let settings: BasinSettings
    let state: BasinState
    @Binding var cursor: V2

    var body: some View {
        let point = settings.point(at: cursor)
        let center = point / settings.size + 0.5
        VStack(alignment: .leading, spacing: 5) {
            if let image = chartImage() {
                GeometryReader { view in
                    let w = view.size.width, h = view.size.height
                    Image(decorative: image, scale: 1)
                        .interpolation(.none).resizable()
                        .overlay(alignment: .topLeading) {
                            Circle().stroke(.black.opacity(0.7), lineWidth: 4)
                                .overlay(Circle().stroke(.white, lineWidth: 2))
                                .frame(width: 10, height: 10)
                                .position(x: w * CGFloat(center.x), y: h * CGFloat(center.y))
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { p in
                            cursor = V2(Float(p.x / max(1, w)), Float(p.y / max(1, h)))
                        }
                }.frame(height: 115).clipShape(RoundedRectangle(cornerRadius: 5))
                    .help("Click the chart to probe a cell. During Test flow you can also click the water in the viewport. X increases right and Z down. Ochre is dry, darker blue is deeper.")
            }
            if let sample = state.sample(at: point, settings: settings) {
                let speed = (sample.velocity * sample.velocity).sum().squareRoot()
                Text("X \(point.x, specifier: "%.3g")   Z \(point.y, specifier: "%.3g")   ·   Bed \(sample.bed, specifier: "%.3g") m")
                Text("Depth \(sample.depth, specifier: "%.3g") m   ·   Speed \(speed, specifier: "%.3g") m/s")
            }
        }.font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
    }

    // One pixel per solver cell. A large domain still needs only 256 KiB,
    // avoiding thousands of individual SwiftUI views or draw calls.
    private func chartImage() -> CGImage? {
        guard state.cells.count == settings.columns * settings.rows else { return nil }
        var data = Data(count: state.cells.count * 4)
        data.withUnsafeMutableBytes { bytes in
            let pixels = bytes.bindMemory(to: SIMD4<UInt8>.self)
            for i in state.cells.indices {
                let h = state.cells[i].x
                if h > BasinState.dryDepth {
                    let t = h / (h + 0.4)
                    pixels[i] = SIMD4(UInt8(140 - t * 123), UInt8(224 - t * 155), UInt8(202 - t * 94), 255)
                } else {
                    let tone = UInt8(33 * min(1, max(0, 0.5 + state.bed[i] - settings.level)))
                    pixels[i] = SIMD4(96 + tone, 80 + tone, 63 + tone, 255)
                }
            }
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: settings.columns, height: settings.rows, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: settings.columns * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

struct BasinPreview: View {
    private enum Action { case pour, drain, push }

    @ObservedObject var editor: Editor
    let settings: BasinSettings
    let state: BasinState
    @State private var radius: Float?
    @State private var litres: Double = 100
    @State private var push = V2(1.5, 0)
    @State private var feedback = ""

    var body: some View {
        let report = state.report(settings: settings, physics: editor.game.physics)
        VStack(alignment: .leading, spacing: 6) {
            BasinChart(settings: settings, state: state, cursor: $editor.basinProbe)
            if let id = editor.entity?.id, let point = editor.basinProbePosition,
               let probe = editor.game.basinSample(id, at: SIMD2(point.x, point.z)) {
                Text("Bed pressure · \(probe.bedPressure / 1000, specifier: "%.4g") kPa")
            }
            Text("\(report.volume, specifier: "%.5g") m³  ·  Wet cells \(report.wetCells)")
            if report.droplets > 0 {
                Text("\(report.droplets) drops  ·  \(report.airborneVolume * 1e6, specifier: "%.3g") mL aloft")
            }
            if let heat = report.viscousHeat {
                Text("Shear heat · \(heat, specifier: "%.4g") J this tick")
            }
            Text("Peak \(report.peakSpeed, specifier: "%.3g") m/s  ·  Substeps \(report.substeps)")
            DisclosureGroup("Disturb water at probe") {
                VStack(alignment: .leading, spacing: 7) {
                    number("Radius · m", Double(radius ?? 3 * settings.cellSize)) { radius = Float($0) }
                    number("Volume · L", litres) { litres = $0 }
                    basinPair("Push · m/s", push) { push[$0] = Float($1) }
                    HStack {
                        Button("Pour") { disturb(.pour) }
                        Button("Drain") { disturb(.drain) }
                        Button("Push") { disturb(.push) }
                    }
                    if !feedback.isEmpty {
                        Text(feedback).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.top, 6)
            }.controlSize(.small)
        }.foregroundStyle(Ink.text)
    }

    private func disturb(_ action: Action) {
        editor.focusViewport()
        guard action == .push || litres > 0 else { feedback = "Use a positive volume."; return }
        let r = radius ?? 3 * settings.cellSize
        let volume = action == .push ? 0 : (action == .drain ? -litres : litres) / 1000
        do {
            let actual = try editor.disturbBasin(point: settings.point(at: editor.basinProbe), radius: r,
                                                 volume: volume, velocity: action == .push ? push : .zero)
            feedback = action == .push ? "Push applies only to wet cells." : String(format: "Water change · %+.4g L", actual * 1000)
        } catch { feedback = "Check the radius, volume and flow speed." }
    }
}
#endif
