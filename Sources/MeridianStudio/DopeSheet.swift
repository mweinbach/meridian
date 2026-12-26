#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// What a pointer drag in the dope sheet or graph is doing.
enum TimelineDrag {
    case scrub
    case box(CGPoint, CGPoint)
    /// Moving (or with ⌘ scaling about the playhead) keys picked at `anchor`; starts after a few points.
    case keys(anchor: Double, from: CGPoint, started: Bool, scale: Bool)
    case handle(KeyRef, HandleSide)
    case pan(CGPoint)
}

/// Keys of every row against time. Summary rows stand for all their lanes.
struct DopeSheet: View {
    @ObservedObject var editor: Editor
    let doc: TimelineDocument
    let rows: [TimelineRow]
    @Binding var framing: TimelineFraming
    let time: Int
    @State private var size = CGSize(width: 600, height: 200)
    @State private var drag: TimelineDrag?
    @State private var focused = false

    private var axis: TimeAxis { framing.axis ?? .fitting(0, Double(doc.duration), width: size.width) }
    private var layout: DopeLayout { DopeLayout(rows: rows, axis: axis, scroll: framing.scroll) }

    var body: some View {
        let state = editor.timeline, layout = layout, diamonds = layout.diamonds(doc)
        Canvas { context, size in
            for i in rows.indices where i % 2 == 1 {
                let y = layout.y(row: i) - DopeLayout.rowHeight / 2
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: DopeLayout.rowHeight)), with: .color(Color.white.opacity(0.018)))
            }
            TimelineDrawing.ruler(context, size: size, axis: layout.axis, rate: state.rate, duration: doc.duration,
                                  markers: editor.markers, time: time)
            var rowContext = context
            rowContext.clip(to: Path(CGRect(x: 0, y: DopeLayout.ruler, width: size.width, height: size.height)))
            for i in rows.indices {
                let row = rows[i], y = layout.y(row: i)
                let locked = row.lanes.allSatisfy { state.locked.contains($0.trackID) }
                let muted = !row.lanes.contains { state.plays($0.trackID) }
                // Hold bars between equal neighbouring keys read as "nothing moves here".
                let ticks = row.ticks
                if ticks.count > 1 {
                    let x0 = layout.axis.x(ticks.first!), x1 = layout.axis.x(ticks.last!)
                    rowContext.fill(Path(CGRect(x: x0, y: y - 0.5, width: x1 - x0, height: 1)), with: .color(Ink.border))
                }
                for tick in ticks {
                    let refs = Set(row.lanes.filter { doc.ticks(in: $0).contains(tick) }.map { KeyRef(lane: $0, tick: tick) })
                    let all = refs.isSubset(of: state.selection), some = !refs.isDisjoint(with: state.selection)
                    let base: Color = row.kind == .group ? Ink.muted : row.lanes.first.map { lane in
                        row.channel != nil && row.kind != .track ? ChannelInk.color(lane, in: doc) : laneTint(lane)
                    } ?? Ink.muted
                    let fill = all ? Ink.gold : some ? Ink.gold.opacity(0.55) : base.opacity(muted ? 0.3 : locked ? 0.5 : 0.9)
                    TimelineDrawing.diamond(rowContext, at: CGPoint(x: layout.axis.x(tick), y: y),
                                            radius: row.kind == .group ? 4 : 5, fill: fill, stroke: Ink.inset)
                }
            }
            if case .box(let a, let b) = drag { TimelineDrawing.box(context, a, b) }
            if focused { context.stroke(Path(CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)), with: .color(Ink.mint.opacity(0.25))) }
        }
        .background(GeometryReader { proxy in Color.clear.onAppear { size = proxy.size }.onChange(of: proxy.size) { size = $1 } })
        .overlay(KeySurface(handlers: handlers(diamonds)))
        .background(Ink.surface)
        .accessibilityElement().accessibilityLabel("Dope sheet").accessibilityValue("\(state.selection.count) keys selected")
    }

    private func laneTint(_ lane: KeyLane) -> Color {
        switch lane {
        case .camera: Ink.mint
        case .cues, .reach: Ink.axes[2]
        case .sky: Ink.gold
        default: Ink.text
        }
    }

    private func handlers(_ diamonds: [(refs: Set<KeyRef>, point: CGPoint)]) -> KeySurface.Handlers {
        var h = KeySurface.Handlers()
        let editor = editor, rate = editor.timeline.rate
        h.focus = { focused = $0 }
        h.down = { p, flags, clicks in
            if flags.contains(.option) || flags.contains(.control) { drag = .pan(p); return }
            if p.y < DopeLayout.ruler { drag = .scrub; scrub(p, dragging: true); return }
            if let hit = Picking.nearest(diamonds.map { ($0.refs, $0.point) }, to: p, within: 7) {
                if flags.contains(.shift) {
                    if hit.isSubset(of: editor.timeline.selection) { editor.timeline.selection.subtract(hit) }
                    else { editor.timeline.selection.formUnion(hit) }
                    return
                }
                if !hit.isSubset(of: editor.timeline.selection) { editor.timeline.selection = hit }
                drag = .keys(anchor: hit.first!.tick, from: p, started: false, scale: flags.contains(.command))
                return
            }
            if clicks == 2 { editor.setPlayhead(Int(rate.snap(axis.tick(p.x)))); return }
            if !flags.contains(.shift) { editor.timeline.selection = [] }
            drag = .box(p, p)
        }
        h.drag = { p, flags in
            switch drag {
            case .scrub: scrub(p, dragging: true)
            case .box(let a, _): drag = .box(a, p)
            case .pan(let from):
                var next = axis
                next.pan(by: p.x - from.x)
                framing.axis = next
                framing.scroll = clampScroll(framing.scroll - (p.y - from.y))
                drag = .pan(p)
            case .keys(let anchor, let from, var started, let scale):
                if !started {
                    guard hypot(p.x - from.x, p.y - from.y) > 3 else { return }
                    editor.beginTimelineDrag()
                    started = true
                    drag = .keys(anchor: anchor, from: from, started: true, scale: scale)
                }
                let target = flags.contains(.shift) ? anchor + (p.x - from.x) * axis.ticksPerPoint
                    : rate.snap(anchor + (p.x - from.x) * axis.ticksPerPoint)
                let pivot = Double(editor.playhead)
                editor.dragTimeline { doc, selection in
                    let keys = selection.filter { !$0.lane.readOnly && !editor.timeline.locked.contains($0.lane.trackID) }
                    guard scale else {
                        if flags.contains(.shift) { return try doc.moving(keys, by: target - anchor) }
                        let frames = Int((rate.frame(target) - rate.frame(anchor)).rounded())
                        return try doc.retimed(keys) { rate.step($0, by: frames) }
                    }
                    guard abs(anchor - pivot) > 0.5 else { return (doc, selection) }
                    let factor = (target - pivot) / (anchor - pivot)
                    guard factor > 0.01 else { throw KeyEditError("Scale keys by a positive factor.") }
                    return try doc.retimed(keys, stretch: factor) { rate.snap(pivot + ($0 - pivot) * factor) }
                }
            default: break
            }
        }
        h.up = { p, _ in
            switch drag {
            case .scrub: scrub(p, dragging: false)
            case .box(let a, let b):
                let picked = Picking.inside(diamonds.map { ($0.refs, $0.point) }, from: a, to: b)
                editor.timeline.selection.formUnion(picked.joined())
            case .keys(_, _, true, let scale): editor.endTimelineDrag(scale ? "Scale keys" : "Move keys")
            default: break
            }
            drag = nil
        }
        h.scroll = { p, dx, dy, flags, _ in
            var next = axis
            if flags.contains(.command) || flags.contains(.option) {
                next.zoom(by: exp(dy / 120), about: p.x)
            } else if flags.contains(.shift) {
                next.pan(by: dy + dx)
            } else {
                next.pan(by: dx)
                framing.scroll = clampScroll(framing.scroll - dy)
            }
            framing.axis = next
        }
        h.magnify = { p, m in
            var next = axis
            next.zoom(by: 1 + m, about: p.x)
            framing.axis = next
        }
        h.key = { event in TimelineKeys.handle(event, editor: editor) { frameKeys() } }
        return h
    }

    private func clampScroll(_ s: Double) -> Double {
        max(0, min(s, max(0, layout.contentHeight - (size.height - DopeLayout.ruler) + DopeLayout.rowHeight)))
    }

    private func scrub(_ p: CGPoint, dragging: Bool) {
        editor.setPlayhead(Int(editor.timeline.rate.snap(max(0, axis.tick(p.x)))), dragging: dragging)
    }

    /// Fit the selected keys, or the whole document.
    private func frameKeys() {
        let ticks = editor.timeline.selection.map(\.tick)
        framing.axis = ticks.count > 1 ? .fitting(ticks.min()!, ticks.max()!, width: size.width, margin: 40)
            : .fitting(0, Double(doc.duration), width: size.width)
    }
}
#endif
