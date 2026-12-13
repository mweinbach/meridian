#if os(macOS)
import SwiftUI
import Meridian

/// The open sequence's shots as a lane over the dope sheet. Dragging an edge
/// retimes shots, snapping to keys within a few points and otherwise to frames;
/// a cut between touching shots moves both. Clicking a shot moves the playhead to it.
struct ShotLane: View {
    @ObservedObject var editor: Editor
    let sequence: Cutscene
    let axis: TimeAxis?
    @State private var drag: (edge: ShotOperations.Edge, targets: [Double])?

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "film").foregroundStyle(Ink.gold)
                Text("Shots").font(.system(size: 11, weight: .semibold))
                Spacer()
                GlyphButton("plus", "Add a shot at the playhead", action: editor.addShot)
                GlyphButton("scissors", "Split the shot at the playhead", action: editor.splitShot).disabled(editor.activeShot == nil)
            }.padding(.horizontal, 10).frame(width: 250)
            Divider()
            GeometryReader { geometry in
                let layout = ShotLaneLayout(shots: sequence.shots ?? [],
                                            axis: axis ?? .fitting(0, Double(sequence.duration), width: geometry.size.width))
                Canvas { context, _ in draw(context, layout: layout) }
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { changed($0, layout: layout) }
                        .onEnded { _ in if drag != nil { editor.endShotDrag() }; drag = nil })
            }
        }.frame(height: ShotLaneLayout.height).background(Ink.inset)
    }

    private func changed(_ value: DragGesture.Value, layout: ShotLaneLayout) {
        if drag == nil {
            switch layout.hit(value.startLocation) {
            case .edge(let edge)?: drag = (edge, ShotOperations.snapTicks(sequence))
            case .shot(let i)?: editor.activateShot(layout.shots[i].name); return
            case nil: return
            }
        }
        guard let drag else { return }
        let tick = ShotOperations.snap(layout.axis.tick(Double(value.location.x)), to: drag.targets,
                                       radius: 5 * layout.axis.ticksPerPoint, rate: editor.timeline.rate)
        editor.dragShotEdge(drag.edge, to: tick)
    }

    private func draw(_ context: GraphicsContext, layout: ShotLaneLayout) {
        let active = editor.activeShot?.name
        for (i, shot) in layout.shots.enumerated() {
            let rect = layout.rect(i), isActive = shot.name == active, pinned = editor.shots.pinned == shot.name
            context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color((isActive ? Ink.gold : Ink.muted).opacity(isActive ? 0.3 : 0.14)))
            context.stroke(Path(roundedRect: rect, cornerRadius: 3), with: .color(isActive ? Ink.gold : Ink.border), lineWidth: 1)
            guard rect.width > 24 else { continue }
            var inner = context
            inner.clip(to: Path(rect.insetBy(dx: 4, dy: 0)))
            let label = (pinned ? "📌 " : "") + shot.name + (shot.camera.map { "  ·  \($0)" } ?? "")
            inner.draw(Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.text),
                       at: CGPoint(x: rect.minX + 6, y: rect.midY), anchor: .leading)
        }
        let x = layout.axis.x(Double(editor.playhead))
        context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: ShotLaneLayout.height)), with: .color(Ink.mint))
    }
}
#endif
