#if os(macOS)
@_spi(Studio) import Meridian
import SwiftUI

/// Keep the drag local until mouse-up. A whole move is one scene edit, and
/// clicking a menu row here can only select its layer.
struct HUDCanvas: View {
    @ObservedObject var editor: Editor
    @Binding var selection: String?
    let viewport: HUDViewport
    let showAll: Bool
    @State private var start: HUDWidget?
    @State private var draft: HUDWidget?

    var body: some View {
        GeometryReader { proxy in
            let zoom = min(proxy.size.width / CGFloat(viewport.size.x), proxy.size.height / CGFloat(viewport.size.y))
            let display = editor.game.hudPresentation(preview: showAll, layout: previewLayout)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.42)
                if let display, let safe = viewport.safeArea(for: display.layout) {
                    Canvas { context, _ in
                        context.withCGContext { cg in
                            cg.scaleBy(x: zoom, y: zoom)
                            display.paint(in: cg, viewport: viewport)
                        }
                    }
                    outline(safe.rect, zoom: zoom, selected: false)
                    if let active = display.frames(in: viewport).first(where: { $0.item.widget.id == selection }) {
                        outline(active.rect, zoom: zoom, selected: true)
                    }
                } else {
                    Text("Using the built-in HUD. Add a layer to begin.")
                        .foregroundStyle(Ink.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: CGFloat(viewport.size.x) * zoom, height: CGFloat(viewport.size.y) * zoom)
            .clipped().contentShape(Rectangle())
            .gesture(move(zoom: zoom))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var previewLayout: HUDLayout? {
        guard var layout = editor.game.hud else { return nil }
        if let draft, let i = layout.widgets.firstIndex(where: { $0.id == draft.id }) { layout.widgets[i] = draft }
        return layout
    }

    private func outline(_ rect: HUDRect, zoom: CGFloat, selected: Bool) -> some View {
        Rectangle().strokeBorder(selected ? Ink.mint : Color.white.opacity(0.45),
                                 style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: selected ? [] : [4, 4]))
            .frame(width: CGFloat(rect.size.x) * zoom, height: CGFloat(rect.size.y) * zoom)
            .offset(x: CGFloat(rect.origin.x) * zoom, y: CGFloat(rect.origin.y) * zoom)
    }

    private func move(zoom: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard zoom > 0, let display = editor.game.hudPresentation(preview: showAll),
                      let (_, scale) = viewport.safeArea(for: display.layout) else { return }
                if start == nil {
                    let p = V2(Float(value.startLocation.x / zoom), Float(value.startLocation.y / zoom))
                    let hit = display.frames(in: viewport).reversed().first { $0.rect.contains(p) }
                    start = hit?.item.widget
                    selection = start?.id
                }
                guard var widget = start else { return }
                widget.offset += V2(Float(value.translation.width / zoom), Float(value.translation.height / zoom)) / scale
                draft = widget
            }
            .onEnded { _ in
                if let draft { editor.editHUDWidget(draft.id) { $0.offset = draft.offset } }
                start = nil
                draft = nil
            }
    }
}
#endif
