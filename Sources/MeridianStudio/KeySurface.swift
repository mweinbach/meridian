#if os(macOS)
import AppKit
import SwiftUI

/// Pointer, wheel, pinch and key events over a SwiftUI canvas. SwiftUI has no
/// scroll-wheel gesture on macOS, and the timeline needs modifier-aware clicks.
struct KeySurface: NSViewRepresentable {
    struct Handlers {
        var down: (CGPoint, NSEvent.ModifierFlags, Int) -> Void = { _, _, _ in }
        var drag: (CGPoint, NSEvent.ModifierFlags) -> Void = { _, _ in }
        var up: (CGPoint, NSEvent.ModifierFlags) -> Void = { _, _ in }
        var move: (CGPoint) -> Void = { _ in }
        /// Wheel delta in points; precise is a trackpad.
        var scroll: (CGPoint, CGFloat, CGFloat, NSEvent.ModifierFlags, Bool) -> Void = { _, _, _, _, _ in }
        var magnify: (CGPoint, CGFloat) -> Void = { _, _ in }
        /// Return true when handled.
        var key: (NSEvent) -> Bool = { _ in false }
        var focus: (Bool) -> Void = { _ in }
    }

    let handlers: Handlers

    func makeNSView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        view.handlers = handlers
        return view
    }

    func updateNSView(_ view: SurfaceView, context: Context) { view.handlers = handlers }

    final class SurfaceView: NSView {
        var handlers = Handlers()
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved],
                                           owner: self, userInfo: nil))
        }

        private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            handlers.down(point(event), event.modifierFlags, event.clickCount)
        }
        override func mouseDragged(with event: NSEvent) { handlers.drag(point(event), event.modifierFlags) }
        override func mouseUp(with event: NSEvent) { handlers.up(point(event), event.modifierFlags) }
        override func rightMouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            handlers.down(point(event), event.modifierFlags.union(.control), 1)
        }
        override func rightMouseDragged(with event: NSEvent) { handlers.drag(point(event), event.modifierFlags.union(.control)) }
        override func rightMouseUp(with event: NSEvent) { handlers.up(point(event), event.modifierFlags.union(.control)) }
        override func otherMouseDown(with event: NSEvent) { handlers.down(point(event), event.modifierFlags.union(.option), 1) }
        override func otherMouseDragged(with event: NSEvent) { handlers.drag(point(event), event.modifierFlags.union(.option)) }
        override func otherMouseUp(with event: NSEvent) { handlers.up(point(event), event.modifierFlags.union(.option)) }
        override func mouseMoved(with event: NSEvent) { handlers.move(point(event)) }
        override func scrollWheel(with event: NSEvent) {
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            handlers.scroll(point(event), event.scrollingDeltaX * scale, event.scrollingDeltaY * scale, event.modifierFlags,
                            event.hasPreciseScrollingDeltas)
        }
        override func magnify(with event: NSEvent) { handlers.magnify(point(event), event.magnification) }
        override func keyDown(with event: NSEvent) { if !handlers.key(event) { super.keyDown(with: event) } }
        override func becomeFirstResponder() -> Bool { handlers.focus(true); return true }
        override func resignFirstResponder() -> Bool { handlers.focus(false); return true }

        // Command keys reach the focused timeline before the menu bar, so ⌘D duplicates keys, not objects.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.modifierFlags.contains(.command) else { return false }
            return handlers.key(event)
        }
    }
}
#endif
