#if os(macOS)
import Meridian
import SwiftUI

@MainActor @Observable final class MovieShutterSelection {
    let angles: ClosedRange<Double>
    var enabled = false
    var angle: Double
    var degrees: Double { enabled ? angle : 0 }

    init(fps: Int, fpsDenominator: Int = 1) {
        angles = MovieShutter.angles(fps: fps, fpsDenominator: fpsDenominator)
        angle = max(180, angles.lowerBound)
    }
}

struct MovieShutterControl: View {
    @Bindable var selection: MovieShutterSelection

    var body: some View {
        HStack(spacing: 10) {
            Toggle("Motion blur", isOn: $selection.enabled).toggleStyle(.checkbox)
            if selection.angles.lowerBound < selection.angles.upperBound {
                Slider(value: $selection.angle, in: selection.angles, step: 1) {
                    Text("Shutter angle")
                }.labelsHidden().frame(width: 152)
                    .accessibilityValue("\(Int(selection.angle)) degrees")
                    .disabled(!selection.enabled)
            }
            Text("\(Int(selection.angle))° shutter").monospacedDigit()
                .foregroundStyle(selection.enabled ? .primary : .secondary)
        }
        .padding(10)
        .help("A wider shutter blends more motion into each frame. Leave motion blur off for a sharp frame.")
    }
}
#endif
