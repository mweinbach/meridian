#if os(macOS)
import Meridian
import SwiftUI

/// All strips share the same ruler, so overlaps and the two fade lengths stay visible.
struct PoseStrips: View {
    @ObservedObject var editor: Editor
    let layers: [PoseLayer]
    private struct Drag {
        let index: Int
        let original: PoseLayer
        let handle: PoseStripHandle
        let window: ClosedRange<Int>
    }
    @State private var drag: Drag?

    private var window: ClosedRange<Int> {
        if let drag { return drag.window }
        if editor.poseStackTarget == .sequence { return 0...editor.stackEnd }
        let first = min(0, layers.compactMap(\.inTick).min() ?? 0)
        let last = max(Int(editor.stackTick), layers.compactMap(\.outTick).max() ?? 0)
        return first...max(120, last + 60)
    }

    var body: some View {
        let range = window
        VStack(spacing: 3) {
            HStack {
                Text("\(range.lowerBound)")
                Spacer()
                Text("Tick \(Int(editor.stackTick))").foregroundStyle(Ink.gold)
                Spacer()
                Text("\(range.upperBound)")
            }.font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
            if editor.poseStackTarget == .sequence {
                GeometryReader { proxy in
                    let end = range.upperBound
                    Rectangle().fill(Ink.muted.opacity(0.3))
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Ink.gold).frame(width: 3)
                                .offset(x: proxy.size.width * CGFloat(editor.stackTick / Double(end)) - 1.5)
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            let position = value.location.x / max(1, proxy.size.width)
                            editor.setPlayhead(Int((position * CGFloat(end)).rounded()))
                        })
                        .help("Click or drag to preview a sequence tick")
                }.frame(height: 10)
            }
            ForEach(layers.indices, id: \.self) { i in
                lane(i, layers[i], range: range)
            }
            Text("Drag to move. Drag an edge to trim.")
                .font(.system(size: 10)).foregroundStyle(Ink.muted)
        }.padding(6).well()
    }

    private func lane(_ i: Int, _ layer: PoseLayer, range: ClosedRange<Int>) -> some View {
        let first = layer.inTick ?? range.lowerBound, last = layer.outTick ?? range.upperBound
        let tint = layer.muted == true ? Ink.muted : layer.blend == .additive ? Ink.gold : Ink.mint
        return GeometryReader { proxy in
            let scale = proxy.size.width / CGFloat(range.upperBound - range.lowerBound)
            let left = CGFloat(first - range.lowerBound) * scale, right = CGFloat(last - range.lowerBound) * scale
            ZStack(alignment: .leading) {
                Rectangle().fill(Ink.muted.opacity(0.08))
                Canvas { context, size in
                    let top = CGFloat(2), bottom = size.height - 2
                    var shape = Path()
                    shape.move(to: CGPoint(x: left, y: bottom))
                    shape.addLine(to: CGPoint(x: left + CGFloat(layer.blendIn ?? 0) * scale, y: top))
                    shape.addLine(to: CGPoint(x: right - CGFloat(layer.blendOut ?? 0) * scale, y: top))
                    shape.addLine(to: CGPoint(x: right, y: bottom))
                    shape.closeSubpath()
                    context.fill(shape, with: .color(tint.opacity(layer.muted == true ? 0.12 : 0.4)))
                    if layer.inTick != nil {
                        for x in [left, right - 3] {
                            context.fill(Path(CGRect(x: x, y: top, width: 3, height: bottom - top)), with: .color(tint))
                        }
                    }
                }
                Text("\(i + 1)  \(layer.clip)").font(.system(size: 10, weight: .medium)).lineLimit(1)
                    .frame(width: max(0, right - left - 10), alignment: .leading).clipped().offset(x: left + 5)
                Rectangle().fill(Ink.gold).frame(width: 1).offset(x: CGFloat(editor.stackTick - Double(range.lowerBound)) * scale)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2).onChanged { value in
                if drag == nil {
                    let x = value.startLocation.x
                    guard layer.inTick != nil, x >= left, x <= right else { return }
                    let grip = min(7, (right - left) / 3)
                    let handle: PoseStripHandle = x < left + grip ? .left : x > right - grip ? .right : .body
                    drag = Drag(index: i, original: layer, handle: handle, window: range)
                    editor.beginGesture()
                }
                guard let drag, drag.index == i, scale > 0 else { return }
                let delta = Int((value.translation.width / scale).rounded())
                editor.adjustPoseStrip(i, from: drag.original, handle: drag.handle, by: delta)
            }.onEnded { _ in
                guard drag != nil else { return }
                drag = nil
                editor.finishGesture(label: "Edit pose strip")
            })
            .accessibilityLabel("Layer \(i + 1), \(layer.clip), \(first) to \(last)")
            .help(layer.inTick == nil ? "Unbounded layer. Turn on Range to trim." : "\(layer.clip) · \(first)…\(last) ticks")
        }.frame(height: 23)
    }
}
#endif
