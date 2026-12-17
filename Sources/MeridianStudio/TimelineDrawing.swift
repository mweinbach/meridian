#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// Ruler, out-of-range shading, markers and playhead shared by the dope sheet and graph.
enum TimelineDrawing {
    static func ruler(_ context: GraphicsContext, size: CGSize, axis: TimeAxis, rate: FrameRate, duration: Int,
                      markers: [TimelineMarker], time: Int, gridBelow: Bool = true) {
        let height = DopeLayout.ruler
        let outside = Color.black.opacity(0.22)
        let start = axis.x(0), end = axis.x(Double(duration))
        if start > 0 { context.fill(Path(CGRect(x: 0, y: 0, width: start, height: size.height)), with: .color(outside)) }
        if end < size.width {
            context.fill(Path(CGRect(x: end, y: 0, width: size.width - end, height: size.height)), with: .color(outside))
        }
        context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: height)), with: .color(Ink.inset))
        for mark in axis.marks(width: size.width, rate: rate) {
            let x = axis.x(mark.tick).rounded() + 0.5
            if gridBelow {
                context.fill(Path(CGRect(x: x, y: height, width: 1, height: size.height - height)),
                             with: .color(Color.white.opacity(mark.major ? 0.06 : 0.025)))
            }
            context.fill(Path(CGRect(x: x, y: mark.major ? height - 9 : height - 4, width: 1, height: mark.major ? 9 : 4)),
                         with: .color(Ink.muted.opacity(mark.major ? 0.8 : 0.4)))
            if mark.major && abs(x - axis.x(Double(time))) > 30 {
                context.draw(Text("\(mark.frame)").font(.system(size: 9.5, design: .monospaced)).foregroundStyle(Ink.muted),
                             at: CGPoint(x: x + 3, y: 8), anchor: .leading)
            }
        }
        for marker in markers {
            let x = axis.x(Double(marker.tick))
            var flag = Path()
            flag.move(to: CGPoint(x: x, y: height - 1))
            flag.addLine(to: CGPoint(x: x - 4, y: height - 7))
            flag.addLine(to: CGPoint(x: x + 4, y: height - 7))
            flag.closeSubpath()
            context.fill(flag, with: .color(Ink.gold))
            context.fill(Path(CGRect(x: x - 0.5, y: height, width: 1, height: size.height - height)), with: .color(Ink.gold.opacity(0.3)))
        }
        context.fill(Path(CGRect(x: 0, y: height - 1, width: size.width, height: 1)), with: .color(Ink.border))
        let x = axis.x(Double(time))
        context.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(Ink.mint))
        let label = Text("\(Int(rate.frame(Double(time)).rounded(.down)))").font(.system(size: 9.5, weight: .bold, design: .monospaced))
        let tag = CGRect(x: x - 16, y: 2, width: 32, height: 14)
        context.fill(Path(roundedRect: tag, cornerRadius: 3), with: .color(Ink.mint))
        context.draw(label.foregroundStyle(Ink.inset), at: CGPoint(x: tag.midX, y: tag.midY))
    }

    static func diamond(_ context: GraphicsContext, at p: CGPoint, radius r: Double, fill: Color, stroke: Color? = nil) {
        var path = Path()
        path.move(to: CGPoint(x: p.x, y: p.y - r))
        path.addLine(to: CGPoint(x: p.x + r, y: p.y))
        path.addLine(to: CGPoint(x: p.x, y: p.y + r))
        path.addLine(to: CGPoint(x: p.x - r, y: p.y))
        path.closeSubpath()
        context.fill(path, with: .color(fill))
        if let stroke { context.stroke(path, with: .color(stroke), lineWidth: 1) }
    }

    static func box(_ context: GraphicsContext, _ a: CGPoint, _ b: CGPoint) {
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        context.fill(Path(rect), with: .color(Ink.mint.opacity(0.1)))
        context.stroke(Path(rect), with: .color(Ink.mint.opacity(0.7)), lineWidth: 1)
    }
}

/// Keys shared by the dope sheet and graph. Returns true when handled.
@MainActor enum TimelineKeys {
    static func handle(_ event: NSEvent, editor: Editor, frame: () -> Void) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let rate = editor.timeline.rate
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (event.keyCode, flags) {
        case (51, []), (117, []): editor.deleteKeys()
        case (123, []): editor.setPlayhead(Int(rate.step(Double(editor.playhead), by: -1)))
        case (124, []): editor.setPlayhead(Int(rate.step(Double(editor.playhead), by: 1)))
        case (123, [.option]): editor.moveKeys(by: -rate.ticksPerFrame)
        case (124, [.option]): editor.moveKeys(by: rate.ticksPerFrame)
        case (123, [.shift]): editor.jumpToMarker(forward: false)
        case (124, [.shift]): editor.jumpToMarker(forward: true)
        case (115, []): editor.setPlayhead(0)
        case (119, []): editor.setPlayhead(editor.timelineDocument?.duration ?? 0)
        case (49, []): if editor.timeline.loop == nil { editor.playOrPauseSequence() } else { editor.toggleLoopPlayback() }
        case (53, []): editor.timeline.selection = []
        default:
            switch (key, flags) {
            case ("c", [.command]): editor.copyKeys()
            case ("v", [.command]): editor.pasteKeys()
            case ("x", [.command]): editor.copyKeys(); editor.deleteKeys()
            case ("d", [.command]): editor.duplicateKeys()
            case ("a", [.command]): editor.selectAllKeys()
            case ("i", []): editor.insertKeys()
            case ("k", []): editor.insertKeysOnCurves()
            case ("m", []): editor.toggleMarker()
            case ("f", []): frame()
            case ("n", []): editor.timeline.normalized.toggle()
            default: return false
            }
        }
        return true
    }
}
#endif
