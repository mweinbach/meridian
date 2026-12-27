#if os(macOS)
import Meridian
import SwiftUI

struct WorldStreamingPanel: View {
    @ObservedObject var editor: Editor

    private func commit(_ settings: WorldStreaming?) {
        editor.edit("World streaming") { try $0.setWorldStreaming(settings) }
    }

    var body: some View {
        GroupPanel("World streaming", "square.grid.3x3") {
            Toggle("Stream marked scenery", isOn: Binding(
                get: { editor.game.worldStreaming != nil },
                set: { commit($0 ? WorldStreaming() : nil) }
            )).controlSize(.small).disabled(editor.playing)
            if let policy = editor.game.worldStreaming {
                Group {
                    number("Cell · m", policy.cellSize) { update(\.cellSize, $0) }
                    number("Detail · m", policy.detailDistance) { update(\.detailDistance, $0) }
                    number("Range · m", policy.range) { update(\.range, $0) }
                    number("Margin · m", policy.hysteresis) { update(\.hysteresis, $0) }
                    budget("CPU · MiB", \.cpuBytes, policy)
                    budget("GPU · MiB", \.gpuBytes, policy)
                }.disabled(editor.playing)
                Text("Select props and enable Stream static scenery. Bound and simulated objects stay live.")
                    .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                if let frame = editor.worldFrame {
                    WorldMap(frame: frame, policy: policy)
                }
            }
        }
    }

    private func update(_ key: WritableKeyPath<WorldStreaming, Double>, _ value: Double) {
        guard var next = editor.game.worldStreaming else { return }
        next[keyPath: key] = value
        commit(next)
    }

    private func budget(_ title: String, _ key: WritableKeyPath<WorldStreaming, Int>,
                        _ policy: WorldStreaming) -> some View {
        number(title, Double(policy[keyPath: key]) / 1_048_576) { value in
            guard var next = editor.game.worldStreaming,
                  let bytes = Int(exactly: (value * 1_048_576).rounded()) else { return }
            next[keyPath: key] = bytes
            commit(next)
        }
    }
}

private struct WorldMap: View {
    let frame: WorldFrame
    let policy: WorldStreaming

    var body: some View {
        Canvas { context, size in
            let mid = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let radius = min(mid.x, mid.y) - 4
            let factor = radius / CGFloat(policy.range + policy.hysteresis)
            for distance in [policy.range, policy.detailDistance] {
                let r = CGFloat(distance) * factor
                let ring = CGRect(x: mid.x - r, y: mid.y - r, width: 2 * r, height: 2 * r)
                context.stroke(Path(ellipseIn: ring), with: .color(Ink.muted.opacity(0.45)), lineWidth: 1)
            }
            let width = max(3, min(18, CGFloat(policy.cellSize) * factor - 1))
            for cell in frame.cells {
                let delta = cell.center - frame.eye
                let color: Color = switch cell.state {
                case .detail: Ink.mint
                case .proxy: Ink.axes[2]
                case .loading: Ink.gold
                case .limited: Ink.axes[0]
                case .retained: Ink.muted
                }
                let box = CGRect(x: mid.x + CGFloat(delta.x) * factor - width / 2,
                                 y: mid.y + CGFloat(delta.z) * factor - width / 2, width: width, height: width)
                context.fill(Path(roundedRect: box, cornerRadius: 1), with: .color(color))
            }
            var eye = Path()
            eye.move(to: mid)
            eye.addLine(to: CGPoint(x: mid.x + CGFloat(frame.forward.x) * 16,
                                    y: mid.y + CGFloat(frame.forward.z) * 16))
            context.stroke(eye, with: .color(.white), lineWidth: 2)
            context.fill(Path(ellipseIn: CGRect(x: mid.x - 2, y: mid.y - 2, width: 4, height: 4)), with: .color(.white))
        }
        .frame(height: 146).background(Ink.inset, in: RoundedRectangle(cornerRadius: 5))
        .accessibilityLabel("Top view of resident world cells, camera at center")
        HStack {
            Text("Full").foregroundStyle(Ink.mint)
            Text("Proxy").foregroundStyle(Ink.axes[2])
            Text("Waiting").foregroundStyle(Ink.gold)
            Text("Limited").foregroundStyle(Ink.axes[0])
            Text("Warm").foregroundStyle(Ink.muted)
        }.font(.system(size: 10))
        Text("\(frame.cells.count)/\(frame.manifestCount) cells   ·   \(frame.objects) props   ·   \(frame.draws) draws")
        Text("\(frame.loads) loads   ·   \(frame.stalls) stalls   ·   \(frame.evictions) evictions")
        usage("CPU", frame.cpuBytes, policy.cpuBytes)
        usage("GPU", frame.gpuBytes, policy.gpuBytes)
    }

    private func usage(_ label: String, _ used: Int, _ limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(label)  \(used.formatted()) / \(limit.formatted()) B").monospacedDigit()
            ProgressView(value: Double(used), total: Double(limit)).tint(Ink.mint)
        }.help("Streamed geometry and outstanding reservations. Source assets and textures are separate.")
    }
}
#endif
