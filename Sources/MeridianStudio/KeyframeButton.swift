#if os(macOS)
import Meridian
import SwiftUI

/// The diamond beside an animatable field: hollow when the property has no
/// track, half when animated, filled when keyed at the playhead.
struct KeyframeButton: View {
    @ObservedObject var editor: Editor
    let target: AnimationTarget
    let path: String

    var body: some View {
        let state = editor.keyState(target, path)
        let hint = switch state {
        case .none: "Key \(path) at the playhead"
        case .animated: "Animated · key \(path) at the playhead"
        case .keyed: "Remove the \(path) key at the playhead"
        }
        Button { editor.toggleKey(target, path) } label: {
            Canvas { context, size in
                let r = min(size.width, size.height) / 2 - 1.5, c = CGPoint(x: size.width / 2, y: size.height / 2)
                var shape = Path()
                shape.move(to: CGPoint(x: c.x, y: c.y - r))
                shape.addLine(to: CGPoint(x: c.x + r, y: c.y))
                shape.addLine(to: CGPoint(x: c.x, y: c.y + r))
                shape.addLine(to: CGPoint(x: c.x - r, y: c.y))
                shape.closeSubpath()
                let tint = state == .none ? Ink.muted : Ink.gold
                if state == .keyed { context.fill(shape, with: .color(tint)) }
                if state == .animated {
                    var lower = context
                    lower.clip(to: Path(CGRect(x: 0, y: c.y, width: size.width, height: size.height)))
                    lower.fill(shape, with: .color(tint))
                }
                context.stroke(shape, with: .color(tint), lineWidth: 1.2)
            }.frame(width: 13, height: 13).padding(3).contentShape(Rectangle())
        }.buttonStyle(.plain).help(hint).accessibilityLabel(hint)
            .accessibilityValue(state == .keyed ? "Keyed" : state == .animated ? "Animated" : "Not animated")
    }
}

extension View {
    /// Put a keyframe diamond before a field while the timeline is open.
    @MainActor @ViewBuilder func keyable(_ editor: Editor, _ target: AnimationTarget?, _ path: String) -> some View {
        if editor.keyingActive, let target {
            HStack(alignment: .top, spacing: 3) {
                KeyframeButton(editor: editor, target: target, path: path).padding(.top, 1)
                self
            }
        } else { self }
    }
}

extension Editor {
    /// The selected scene light as staged at the playhead.
    var shownLight: PointLight? {
        guard case .light(let index) = selection, shownEnvironment.lights.indices.contains(index) else { return light }
        return shownEnvironment.lights[index]
    }

    /// Where a light field keys: the object's attached light, or the selected scene light.
    func lightKey(local: Bool, _ path: String) -> (target: AnimationTarget, path: String)? {
        if local, let id = entity?.id { return (.entity(id), "light." + path) }
        if case .light(let index) = selection { return (.light(index), path) }
        return nil
    }
}
#endif
