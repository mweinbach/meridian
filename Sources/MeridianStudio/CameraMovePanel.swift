#if os(macOS)
import SwiftUI
import Meridian

/// The camera move tool: a kind, its parameters and range, a path preview,
/// and Apply, which bakes keys into the open sequence as one undo step.
struct CameraMovePanel: View {
    @ObservedObject var editor: Editor
    let camera: String

    var body: some View {
        let draft = editor.shots.move
        GroupPanel("Camera move", "point.topleft.down.to.point.bottomright.curvepath", expanded: false) {
            if editor.sequence == nil {
                Text("Open a sequence in the timeline to key camera moves.").font(.system(size: 11)).foregroundStyle(Ink.muted)
            } else {
                choice("Move", value: title(draft.kind), options: CameraMove.Kind.allCases.map(title), optional: false) { name in
                    if let kind = CameraMove.Kind.allCases.first(where: { title($0) == name }) { editor.shots.move.kind = kind }
                }
                switch draft.kind {
                case .dolly: number("Distance · m", draft.distance) { editor.shots.move.distance = $0 }
                case .crane: number("Rise · m", draft.height) { editor.shots.move.height = $0 }
                case .orbit: number("Angle · °", draft.degrees) { editor.shots.move.degrees = $0 }
                case .lookAt, .follow: number("Damping · s", draft.damping) { editor.shots.move.damping = max(0, $0) }
                case .shake:
                    number("Amplitude · °", draft.amplitude) { editor.shots.move.amplitude = $0 }
                    number("Frequency · Hz", draft.frequency) { editor.shots.move.frequency = $0 }
                    number("Seed", Double(draft.seed)) { editor.shots.move.seed = UInt64(max(0, $0)) }
                case .focusPull: EmptyView()
                }
                if draft.needsTarget || draft.kind == .crane {
                    choice("Target", value: draft.target, options: editor.game.entities.keys.filter { $0 != camera }.sorted()) {
                        editor.shots.move.target = $0
                    }
                }
                if let range = editor.moveRange {
                    let fps = editor.timeline.rate
                    Text("Ticks \(range.lowerBound)–\(range.upperBound - 1)  ·  \(fps.timecode(range.lowerBound)) – \(fps.timecode(range.upperBound))")
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                }
                Toggle("Linear easing", isOn: $editor.shots.move.linear)
                HStack {
                    Toggle("Preview path", isOn: $editor.shots.previewMove)
                    Spacer()
                    Button("Apply") { editor.applyMove() }.disabled(draft.needsTarget && draft.target == nil)
                        .help("Key the move on \(editor.moveCamera ?? "the sequence camera") over the active shot. One undo step.")
                }
            }
        }
    }

    private func title(_ kind: CameraMove.Kind) -> String {
        switch kind {
        case .lookAt: "Look at"
        case .focusPull: "Focus pull"
        default: kind.rawValue.capitalized
        }
    }
}

/// What the camera sees at the playhead, largest first, and whether a subject is sharp.
struct ShotReportPanel: View {
    @ObservedObject var editor: Editor
    let camera: String
    @State private var subject: String?
    @State private var report: Editor.ShotReport?

    var body: some View {
        GroupPanel("Shot report", "chart.bar.doc.horizontal", expanded: false) {
            HStack {
                choice("Subject", value: subject, options: editor.game.entities.keys.filter { $0 != camera }.sorted()) { subject = $0 }
                GlyphButton("arrow.clockwise", "Measure the shot at the playhead") { report = editor.shotReport(camera, subject: subject) }
            }
            if let report {
                ForEach(report.visible, id: \.id) { item in
                    HStack {
                        Text(item.id).lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1f%%  ·  %.1f m", item.coverage * 100, item.distance)).foregroundStyle(Ink.muted)
                    }.font(.system(size: 11, design: .monospaced))
                }
                if report.visible.isEmpty { Text("Nothing in frame.").font(.system(size: 11)).foregroundStyle(Ink.muted) }
                if let focus = report.focus {
                    Divider()
                    Text(focus.inFocus ? "\(focus.subject) is in focus" : "\(focus.subject) is soft")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(focus.inFocus ? Ink.mint : Ink.gold)
                    Text(String(format: "at %.2f m · focus %@ · %.0f mm · blur %.3f mm of %.3f", focus.distance,
                                focus.focusDistance.map { String(format: "%.2f m", $0) } ?? "∞", focus.focalLengthMM,
                                focus.circleOfConfusionMM, focus.acceptableMM))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                    if let near = focus.near {
                        Text(String(format: "depth of field %.2f – %@ m", near, focus.far.map { String(format: "%.2f", $0) } ?? "∞"))
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                    }
                }
            }
        }
    }
}
#endif
