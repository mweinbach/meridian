#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// Curves of the picked channels with draggable keys and Bézier handles.
struct GraphEditor: View {
    @ObservedObject var editor: Editor
    let doc: TimelineDocument
    @Binding var framing: TimelineFraming
    let time: Int
    @State private var size = CGSize(width: 600, height: 200)
    @State private var drag: TimelineDrag?
    @State private var focused = false

    private var axis: TimeAxis { framing.axis ?? .fitting(0, Double(doc.duration), width: size.width) }
    private var plotHeight: Double { max(1, size.height - DopeLayout.ruler) }
    private var lanes: [KeyLane] { editor.graphLanes(in: doc).filter { !editor.timeline.hidden.contains($0) } }

    private func layout() -> GraphLayout {
        let normalized = editor.timeline.normalized
        let unmapped = GraphLayout(doc, lanes: lanes, mapping: GraphMapping(time: axis, low: -1, valuesPerPoint: 0.01, height: plotHeight),
                                   normalized: normalized)
        var values = framing.graph ?? GraphMapping.framing(unmapped.framePoints(), width: size.width, height: plotHeight)
        values.time = axis
        values.height = plotHeight
        return GraphLayout(doc, lanes: lanes, mapping: values, normalized: normalized)
    }

    var body: some View {
        let state = editor.timeline, layout = layout(), selection = state.selection
        let targets = layout.targets(selected: selection)
        HStack(spacing: 0) {
            Canvas { context, size in
                TimelineDrawing.ruler(context, size: size, axis: axis, rate: state.rate, duration: doc.duration,
                                      markers: editor.markers, time: time)
                var plot = context
                plot.clip(to: Path(CGRect(x: 0, y: DopeLayout.ruler, width: size.width, height: size.height)))
                plot.translateBy(x: 0, y: DopeLayout.ruler)
                grid(plot, layout.mapping, width: size.width)
                for channel in layout.channels {
                    let color = ChannelInk.color(channel.lane, in: doc)
                    let points = layout.polyline(channel, width: size.width)
                    var path = Path()
                    path.addLines(points)
                    let first = channel.curve.keys.first!.tick, last = channel.curve.keys.last!.tick
                    var inside = plot
                    inside.clip(to: Path(CGRect(x: axis.x(first), y: -1e5, width: max(0, axis.x(last) - axis.x(first)), height: 2e5)))
                    plot.stroke(path, with: .color(color.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    inside.stroke(path, with: .color(color), lineWidth: 1.6)
                    for (i, key) in channel.curve.keys.enumerated() {
                        let ref = KeyRef(lane: channel.lane, tick: key.tick), picked = selection.contains(ref)
                        let at = layout.point(channel, key.tick, key.value)
                        if picked {
                            for (_, end) in layout.handleEnds(channel, i) {
                                var stem = Path()
                                stem.move(to: at)
                                stem.addLine(to: end)
                                plot.stroke(stem, with: .color(Ink.text.opacity(0.55)), lineWidth: 1)
                                plot.fill(Path(ellipseIn: CGRect(x: end.x - 3.5, y: end.y - 3.5, width: 7, height: 7)), with: .color(Ink.text))
                            }
                        }
                        TimelineDrawing.diamond(plot, at: at, radius: picked ? 5.5 : 4.5, fill: picked ? Ink.gold : color, stroke: Ink.inset)
                    }
                }
                if layout.channels.isEmpty {
                    context.draw(Text("Pick a track with curves, or key a property.").foregroundStyle(Ink.muted),
                                 at: CGPoint(x: size.width / 2, y: size.height / 2))
                }
                if case .box(let a, let b) = drag { TimelineDrawing.box(context, a, b) }
                if focused { context.stroke(Path(CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)), with: .color(Ink.mint.opacity(0.25))) }
            }
            .background(GeometryReader { proxy in Color.clear.onAppear { size = proxy.size }.onChange(of: proxy.size) { size = $1 } })
            .overlay(KeySurface(handlers: handlers(layout, targets)))
            .background(Ink.surface)
            .accessibilityElement().accessibilityLabel("Graph editor").accessibilityValue("\(layout.channels.count) curves")
            Divider()
            GraphControls(editor: editor, doc: doc, frameAll: { frame(nil) }, frameSelected: { frame(editor.timeline.selection) })
                .frame(width: 196)
        }
    }

    /// Value grid lines on a 1-2-5 ladder about 40 points apart.
    private func grid(_ context: GraphicsContext, _ m: GraphMapping, width: Double) {
        let raw = m.valuesPerPoint * 40, power = pow(10, (log10(raw)).rounded(.down))
        let step = [1.0, 2, 5, 10].map { $0 * power }.first { $0 >= raw } ?? raw
        let top = m.low + m.height * m.valuesPerPoint
        guard step > 0, (top - m.low) / step < 400 else { return }
        var v = (m.low / step).rounded(.down) * step
        while v <= top {
            let y = m.point(0, v).y
            context.fill(Path(CGRect(x: 0, y: y, width: width, height: 1)), with: .color(Color.white.opacity(abs(v) < step / 2 ? 0.12 : 0.035)))
            context.draw(Text(String(format: "%g", (v * 1e6).rounded() / 1e6)).font(.system(size: 9, design: .monospaced))
                .foregroundStyle(Ink.muted.opacity(0.7)), at: CGPoint(x: 4, y: y - 6), anchor: .leading)
            v += step
        }
    }

    private func frame(_ refs: Set<KeyRef>?) {
        let current = layout()
        var points = current.framePoints(only: refs?.isEmpty == false ? refs : nil)
        if points.isEmpty { points = current.framePoints() }
        let next = GraphMapping.framing(points, width: size.width, height: plotHeight, margin: 28)
        framing.axis = refs?.isEmpty == false || points.count > 1 ? next.time : .fitting(0, Double(doc.duration), width: size.width)
        framing.graph = next
    }

    private func setMapping(_ m: GraphMapping) {
        framing.axis = m.time
        framing.graph = m
    }

    private func handlers(_ layout: GraphLayout, _ targets: [(GraphHit, CGPoint)]) -> KeySurface.Handlers {
        var h = KeySurface.Handlers()
        let editor = editor, rate = editor.timeline.rate, ruler = DopeLayout.ruler
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: p.y - ruler) }
        let keyTargets = targets.compactMap { hit, p -> (KeyRef, CGPoint)? in if case .key(let ref) = hit { (ref, p) } else { nil } }
        h.focus = { focused = $0 }
        h.down = { p, flags, clicks in
            if flags.contains(.option) || flags.contains(.control) { drag = .pan(p); return }
            if p.y < ruler { drag = .scrub; scrub(p, dragging: true); return }
            let q = local(p)
            switch Picking.nearest(targets, to: q, within: 7) {
            case .handle(let ref, let side):
                drag = .handle(ref, side)
                editor.beginTimelineDrag()
            case .key(let ref):
                let refs = editor.timelineDocument?.normalized([ref]) ?? [ref]
                if flags.contains(.shift) {
                    if refs.isSubset(of: editor.timeline.selection) { editor.timeline.selection.subtract(refs) }
                    else { editor.timeline.selection.formUnion(refs) }
                    return
                }
                if !refs.isSubset(of: editor.timeline.selection) { editor.timeline.selection = refs }
                drag = .keys(anchor: ref.tick, from: p, started: false, scale: false)
            case nil:
                if clicks == 2 {
                    if let channel = layout.curve(near: q) {
                        editor.timeline.selection = []
                        let lane = channel.lane, t = rate.snap(axis.tick(q.x))
                        editor.editTimeline("Insert key", select: nil) { $0.insertingKey(on: [lane], at: t).0 }
                        editor.timeline.selection = editor.timelineDocument?.normalized([KeyRef(lane: lane, tick: t)]) ?? []
                    } else { scrub(p, dragging: false) }
                    return
                }
                if !flags.contains(.shift) { editor.timeline.selection = [] }
                drag = .box(p, p)
            }
        }
        h.drag = { p, flags in
            switch drag {
            case .scrub: scrub(p, dragging: true)
            case .box(let a, _): drag = .box(a, p)
            case .pan(let from):
                var m = layout.mapping
                m.pan(dx: p.x - from.x, dy: p.y - from.y)
                setMapping(m)
                drag = .pan(p)
            case .handle(let ref, let side):
                guard let channel = layout.channels.first(where: { $0.lane == ref.lane }),
                      let key = channel.curve.keys.first(where: { $0.tick == ref.tick }) else { return }
                let at = layout.mapping.location(local(p))
                let value = layout.normalized ? channel.range.denormalize(at.value) : at.value
                let offset = CurveHandle(ticks: at.tick - key.tick, value: value - key.value)
                editor.dragTimeline { doc, selection in (doc.settingHandle(ref, side, to: offset), selection) }
            case .keys(let anchor, let from, var started, _):
                if !started {
                    guard hypot(p.x - from.x, p.y - from.y) > 3 else { return }
                    editor.beginTimelineDrag()
                    started = true
                    drag = .keys(anchor: anchor, from: from, started: true, scale: false)
                }
                var dx = p.x - from.x, dy = p.y - from.y
                if flags.contains(.shift) { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
                let dt = rate.snap(anchor + dx * axis.ticksPerPoint) - anchor
                let dv = -dy * layout.mapping.valuesPerPoint
                editor.dragTimeline { doc, selection in
                    let keys = selection.filter { !$0.lane.readOnly && !editor.timeline.locked.contains($0.lane.trackID) }
                    let values = Dictionary(uniqueKeysWithValues: layout.channels.map { ($0.lane, layout.valueDelta($0, dv)) })
                    return try doc.dragging(keys, by: dt, values: values)
                }
            default: break
            }
        }
        h.up = { p, _ in
            switch drag {
            case .scrub: scrub(p, dragging: false)
            case .box(let a, let b):
                let picked = Picking.inside(keyTargets, from: local(a), to: local(b))
                editor.timeline.selection.formUnion(editor.timelineDocument?.normalized(Set(picked)) ?? Set(picked))
            case .handle: editor.endTimelineDrag("Edit handle")
            case .keys(_, _, true, _): editor.endTimelineDrag("Move keys")
            default: break
            }
            drag = nil
        }
        h.scroll = { p, dx, dy, flags, _ in
            var m = layout.mapping
            if flags.contains(.command) { m.time.zoom(by: exp(dy / 120), about: p.x) }
            else if flags.contains(.option) { m.zoomValues(by: exp(dy / 120), about: local(p).y) }
            else { m.pan(dx: dx, dy: dy) }
            setMapping(m)
        }
        h.magnify = { p, z in
            var m = layout.mapping
            m.time.zoom(by: 1 + z, about: p.x)
            setMapping(m)
        }
        h.key = { event in
            TimelineKeys.handle(event, editor: editor) {
                frame(editor.timeline.selection.isEmpty ? nil : editor.timeline.selection)
            }
        }
        return h
    }

    private func scrub(_ p: CGPoint, dragging: Bool) {
        editor.setPlayhead(Int(editor.timeline.rate.snap(max(0, axis.tick(p.x)))), dragging: dragging)
    }
}
#endif
