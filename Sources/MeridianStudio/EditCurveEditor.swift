#if os(macOS)
import SwiftUI
import Meridian

/// Compact interactive curve editor shared by audio `gainCurve` and clip `speedCurve`.
/// Click empty space to add a key, drag a key handle to adjust its tick and value
/// (grouped into one undo gesture by the caller), or remove the selected key.
struct EditCurveEditor: View {
    let curve: Curve
    let duration: Double
    let valueRange: ClosedRange<Double>
    let logScale: Bool
    let referenceValues: [Double]
    let strokeColor: Color
    let unit: String
    let waveform: [WaveformPeak]?
    let onAddKey: (Double, Double) -> Void
    let onMoveKey: (Int, Double, Double, Curve) -> Void
    let onEndDrag: () -> Void
    let onRemoveKey: (Int) -> Void
    let onSetInterpolation: (Int, CurveInterpolation) -> Void

    @State private var selectedKey: Int? = nil
    @State private var dragStart: (key: Int, curve: Curve)? = nil

    private static let paddingX: Double = 8
    private static let paddingY: Double = 8

    var body: some View {
        let clampedSelected = selectedKey.flatMap { $0 < curve.keys.count ? $0 : nil }
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                let size = geometry.size
                Canvas { context, sz in
                    draw(context, size: sz, selected: clampedSelected)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { handleDrag($0, size: size) }
                        .onEnded { _ in handleEnd() }
                )
            }
            .frame(height: 68)
            .background(RoundedRectangle(cornerRadius: 4).fill(Ink.inset))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Ink.border, lineWidth: 1))

            HStack(spacing: 4) {
                if let idx = clampedSelected {
                    let key = curve.keys[idx]
                    Text("K\(idx + 1) \(Int(key.tick.rounded()))t · \(formatValue(key.value))\(unit)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Ink.text)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { key.shape },
                        set: { onSetInterpolation(idx, $0) }
                    )) {
                        Text("Lin").tag(CurveInterpolation.linear)
                        Text("Bez").tag(CurveInterpolation.bezier)
                        Text("Step").tag(CurveInterpolation.constant)
                    }
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: 58)
                    Button {
                        onRemoveKey(idx)
                        selectedKey = max(0, min(idx - 1, curve.keys.count - 2))
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(curve.keys.count > 1 ? Ink.muted : Ink.muted.opacity(0.35))
                    .disabled(curve.keys.count <= 1)
                    .help("Remove selected key")
                } else {
                    Text("Click to add key · drag to move")
                        .font(.system(size: 9))
                        .foregroundStyle(Ink.muted)
                    Spacer()
                }
            }
        }
    }

    private func normalizedY(_ value: Double) -> Double {
        let clamped = min(valueRange.upperBound, max(valueRange.lowerBound, value))
        if logScale {
            let lo = log2(max(1e-6, valueRange.lowerBound))
            let hi = log2(max(lo + 1e-6, valueRange.upperBound))
            return (log2(max(1e-6, clamped)) - lo) / (hi - lo)
        }
        let span = max(1e-6, valueRange.upperBound - valueRange.lowerBound)
        return (clamped - valueRange.lowerBound) / span
    }

    private func valueForNormalizedY(_ u: Double) -> Double {
        let clamped = min(1, max(0, u))
        if logScale {
            let lo = log2(max(1e-6, valueRange.lowerBound))
            let hi = log2(max(lo + 1e-6, valueRange.upperBound))
            return min(valueRange.upperBound, max(valueRange.lowerBound, pow(2, lo + (hi - lo) * clamped)))
        }
        return valueRange.lowerBound + (valueRange.upperBound - valueRange.lowerBound) * clamped
    }

    private func point(tick: Double, value: Double, size: CGSize) -> CGPoint {
        let w = max(1, Double(size.width) - 2 * Self.paddingX)
        let h = max(1, Double(size.height) - 2 * Self.paddingY)
        let span = max(1, duration)
        let x = Self.paddingX + min(1, max(0, tick / span)) * w
        let y = Self.paddingY + (1 - normalizedY(value)) * h
        return CGPoint(x: x, y: y)
    }

    private func coords(for location: CGPoint, size: CGSize) -> (tick: Double, value: Double) {
        let w = max(1, Double(size.width) - 2 * Self.paddingX)
        let h = max(1, Double(size.height) - 2 * Self.paddingY)
        let span = max(1, duration)
        let tx = min(1, max(0, (Double(location.x) - Self.paddingX) / w))
        let ty = min(1, max(0, 1 - (Double(location.y) - Self.paddingY) / h))
        return (tx * span, valueForNormalizedY(ty))
    }

    private func handleDrag(_ drag: DragGesture.Value, size: CGSize) {
        if dragStart == nil {
            let start = drag.startLocation
            var best: (idx: Int, dist: Double)?
            for (i, key) in curve.keys.enumerated() {
                let p = point(tick: key.tick, value: key.value, size: size)
                let d = hypot(Double(p.x - start.x), Double(p.y - start.y))
                if d <= 9, d < (best?.dist ?? .infinity) { best = (i, d) }
            }
            if let hit = best {
                selectedKey = hit.idx
                dragStart = (hit.idx, curve)
            } else {
                let (tick, value) = coords(for: start, size: size)
                onAddKey(tick, value)
                if let inserted = curve.keys.firstIndex(where: { abs($0.tick - tick) < 0.5 }) {
                    selectedKey = inserted
                }
                // Prevent subsequent drag motion from mutating an unrelated key on the same click.
                dragStart = (-1, curve)
                return
            }
        }
        guard let active = dragStart, active.key >= 0 else { return }
        let (tick, value) = coords(for: drag.location, size: size)
        onMoveKey(active.key, tick, value, active.curve)
    }

    private func handleEnd() {
        defer { dragStart = nil }
        if let active = dragStart, active.key >= 0 {
            onEndDrag()
        }
    }

    private func draw(_ context: GraphicsContext, size: CGSize, selected: Int?) {
        let span = max(1, duration)
        let w = max(1, Double(size.width) - 2 * Self.paddingX)
        let h = max(1, Double(size.height) - 2 * Self.paddingY)

        if let waveform, !waveform.isEmpty {
            let midY = Self.paddingY + h * 0.5
            let halfH = h * 0.42
            var wavePath = Path()
            let count = waveform.count
            for i in 0..<count {
                let x = Self.paddingX + (Double(i) + 0.5) * w / Double(count)
                let lo = midY - Double(waveform[i].max) * halfH
                let hi = midY - Double(waveform[i].min) * halfH
                wavePath.move(to: CGPoint(x: x, y: lo))
                wavePath.addLine(to: CGPoint(x: x, y: max(lo + 0.5, hi)))
            }
            context.stroke(wavePath, with: .color(Ink.mint.opacity(0.22)), lineWidth: 1)
        }

        for ref in referenceValues {
            let y = Self.paddingY + (1 - normalizedY(ref)) * h
            let isUnity = abs(ref - 1.0) < 1e-6
            var line = Path()
            line.move(to: CGPoint(x: Self.paddingX, y: y))
            line.addLine(to: CGPoint(x: Self.paddingX + w, y: y))
            context.stroke(line, with: .color(isUnity ? Ink.muted.opacity(0.45) : Ink.border.opacity(0.6)),
                           style: StrokeStyle(lineWidth: 0.75, dash: isUnity ? [3, 3] : []))
            context.draw(Text(formatValue(ref)).font(.system(size: 7.5, design: .monospaced)).foregroundStyle(Ink.muted.opacity(0.75)),
                         at: CGPoint(x: Self.paddingX + 2, y: max(6, y - 5)), anchor: .leading)
        }

        let steps = max(16, min(160, Int(w)))
        var curvePath = Path()
        for i in 0...steps {
            let t = span * Double(i) / Double(steps)
            let v = curve.value(at: t)
            let p = point(tick: t, value: v, size: size)
            if i == 0 { curvePath.move(to: p) } else { curvePath.addLine(to: p) }
        }
        context.stroke(curvePath, with: .color(strokeColor), lineWidth: 1.6)

        for (i, key) in curve.keys.enumerated() {
            let p = point(tick: key.tick, value: key.value, size: size)
            let isPicked = selected == i
            let r: Double = isPicked ? 4.5 : 3.5
            let dot = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            context.fill(Path(ellipseIn: dot), with: .color(isPicked ? Ink.text : strokeColor))
            context.stroke(Path(ellipseIn: dot), with: .color(Ink.inset), lineWidth: 1)
        }
    }

    private func formatValue(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.01 && value >= 1 { return String(format: "%.0f", value) }
        return String(format: "%.2g", value)
    }
}
#endif
