import CSDL3
import Foundation
import Meridian

/// A held number field is a single undoable adjustment. A plain click opens
/// precise text entry. All changes go through the same document operations.
final class StudioControls {
    enum Drag {
        case look, pan, scrub
        case translate(Int, V2, V2, [Double])
        case value(String, Int, Float, [Double])
    }

    let editor: Workspace
    var canvas: StudioCanvas
    var pointer = V2.zero
    var drag: Drag?
    var mouse = V2.zero
    var jump = false
    var keyboard = true
    var refreshPads = false

    init(_ editor: Workspace, pixels: V2) {
        self.editor = editor
        canvas = StudioCanvas(pixels: pixels)
        canvas.layout(editor)
    }

    func release() {
        drag = nil
        editor.doc.finishDrag()
    }

    func scrub(_ x: Float) throws {
        let ratio = min(1, max(0, (x - canvas.ruler.x) / canvas.ruler.width))
        try editor.doc.seek(Int((ratio * Float(editor.doc.lastTick)).rounded()))
    }

    func click(_ button: UInt8, at p: V2, count: UInt8, additive: Bool = false) throws {
        release()
        let doc = editor.doc
        if editor.prompt != nil {
            if canvas.command(at: p) == .confirm { try editor.submit() }
            else if canvas.command(at: p) == .cancel { editor.cancel() }
            return
        }
        if button == SDL_BUTTON_LEFT, let command = canvas.command(at: p) {
            if additive, case .select(let id) = command {
                try editor.request(.toggle(id))
            } else if command == .timeline {
                drag = .scrub
                try scrub(p.x)
            } else if case let .value(path, channel) = command, let entity = doc.shown,
                      let values = AnimationRegistry.value(path, of: entity) {
                editor.property = path
                editor.tools.channel = channel
                drag = .value(path, channel, p.x, values)
            } else {
                try editor.request(command)
                if count == 2, case .select = command { try editor.focusSelection() }
            }
        } else if canvas.view.contains(p) {
            if doc.previewing { doc.stop() }
            if editor.reviewing { return }
            switch Int32(button) {
            case Int32(SDL_BUTTON_LEFT):
                let uv = (p - canvas.view.origin) / canvas.view.size
                if !additive && editor.tools.panel == .mesh {
                    editor.tools.refresh(doc)
                    if let surface = editor.tools.surface, let face = doc.face(at: uv, aspect: canvas.view.aspect, on: surface) {
                        editor.tools.face = face
                        return
                    }
                }
                if !additive, let handle = canvas.handles.first(where: {
                    let offset = $0.end - p
                    return offset.x * offset.x + offset.y * offset.y <= 81
                }),
                   let entity = doc.shown, let start = AnimationRegistry.value("position", of: entity) {
                    editor.property = "position"
                    drag = .translate(handle.axis, p, handle.unitsPerPixel, start)
                    return
                }
                doc.pick(uv, aspect: canvas.view.aspect, additive: additive)
                editor.reveal()
                if count == 2 && doc.selection != nil { try editor.focusSelection() }
            case Int32(SDL_BUTTON_RIGHT): drag = .look
            case Int32(SDL_BUTTON_MIDDLE): drag = .pan
            default: break
            }
        }
    }

    func move(to point: V2, by delta: V2, fine: Bool) throws {
        pointer = point
        guard let drag else { return }
        switch drag {
        case .look: editor.navigate(look: delta)
        case .pan: editor.navigate(pan: delta)
        case .scrub: try scrub(point.x)
        case let .translate(axis, start, units, values):
            var adjusted = values
            let move = (point - start) * units
            adjusted[axis] += Double(move.x + move.y) * (fine ? 0.1 : 1)
            try editor.doc.set("position", values: adjusted, dragging: true)
        case let .value(path, channel, start, values):
            let shift = point.x - start
            guard abs(shift) > 3 || editor.doc.dragging else { return }
            let step = path == "position" ? 0.025 : 0.005
            var adjusted = values
            adjusted[channel] += Double(shift) * step * (fine ? 0.1 : 1)
            try editor.doc.set(path, values: adjusted, dragging: true)
        }
    }

    func endClick() throws {
        defer { release() }
        if case let .value(path, channel, _, _) = drag, !editor.doc.dragging {
            try editor.request(.value(path, channel))
        }
    }

    func scroll(_ amount: Float, at point: V2) {
        if point.x < canvas.view.x {
            let last = max(0, editor.tree.count - editor.rows)
            let next = editor.scroll - Int((amount * 3).rounded())
            editor.scroll = min(last, max(0, next))
        } else if canvas.view.contains(point) {
            editor.navigate(zoom: amount)
        }
    }

    func key(_ code: SDL_Scancode, control: Bool, shift: Bool) throws {
        let doc = editor.doc
        if editor.prompt != nil {
            switch code {
            case SDL_SCANCODE_ESCAPE: editor.cancel()
            case SDL_SCANCODE_RETURN, SDL_SCANCODE_KP_ENTER: try editor.submit()
            case SDL_SCANCODE_BACKSPACE:
                if editor.prompt?.replace == true { editor.prompt?.type("") }
                else if editor.prompt?.value.isEmpty == false { editor.prompt?.value.removeLast() }
            case SDL_SCANCODE_A where control: editor.prompt?.replace = true
            case SDL_SCANCODE_V where control:
                if let buffer = SDL_GetClipboardText() {
                    editor.prompt?.type(String(cString: buffer))
                    SDL_free(buffer)
                }
            default: break
            }
            return
        }
        if let game = doc.session {
            switch code {
            case SDL_SCANCODE_ESCAPE, SDL_SCANCODE_F5: doc.stop()
            case SDL_SCANCODE_SPACE: jump = game.viewMode != .fly
            case SDL_SCANCODE_F: if game.playback != nil { game.skipCutscene() } else { _ = game.interact() }
            case SDL_SCANCODE_BACKSPACE: _ = game.respawn()
            case SDL_SCANCODE_RETURN: _ = game.playAgain()
            case SDL_SCANCODE_1: game.setView(.fly)
            case SDL_SCANCODE_2: game.setView(.firstPerson)
            case SDL_SCANCODE_3: game.setView(.thirdPerson)
            default: break
            }
            return
        }
        if control {
            switch code {
            case SDL_SCANCODE_O: try editor.request(.open)
            case SDL_SCANCODE_N: try editor.request(.new)
            case SDL_SCANCODE_S: try editor.request(shift ? .saveAs : .save)
            case SDL_SCANCODE_Z: try editor.request(shift ? .redo : .undo)
            case SDL_SCANCODE_Y: try editor.request(.redo)
            case SDL_SCANCODE_D: try editor.request(.duplicate)
            case SDL_SCANCODE_A:
                editor.refreshTree()
                doc.selectAll(editor.tree.map(\.id))
                editor.reveal()
            case SDL_SCANCODE_Q: try editor.request(.quit)
            default: break
            }
            return
        }
        switch code {
        case SDL_SCANCODE_ESCAPE:
            if doc.previewing { doc.stop() } else { doc.selection = nil }
        case SDL_SCANCODE_SPACE: try editor.request(.preview)
        case SDL_SCANCODE_F5: try editor.request(.play)
        case SDL_SCANCODE_F: try editor.request(.frame)
        case SDL_SCANCODE_DELETE: try editor.request(.delete)
        case SDL_SCANCODE_I: try editor.request(.key(editor.property))
        case SDL_SCANCODE_HOME: try doc.seek(0)
        case SDL_SCANCODE_END: try doc.seek(doc.lastTick)
        case SDL_SCANCODE_LEFT: try doc.seek(doc.tick - (shift ? 30 : 1))
        case SDL_SCANCODE_RIGHT: try doc.seek(doc.tick + (shift ? 30 : 1))
        case SDL_SCANCODE_UP, SDL_SCANCODE_DOWN:
            editor.refreshTree()
            let direction = code == SDL_SCANCODE_UP ? -1 : 1
            let i = editor.tree.firstIndex { $0.id == doc.selection } ?? -1
            let next = max(0, min(editor.tree.count - 1, i + direction))
            if editor.tree.indices.contains(next) {
                let id = editor.tree[next].id
                try editor.request(shift ? .toggle(id) : .select(id))
            }
        default: break
        }
    }

    func loseFocus() {
        release()
        mouse = .zero
        jump = false
    }

    func handle(_ event: SDL_Event, window: OpaquePointer, ratio: V2) throws {
        let keys = SDL_GetKeyboardState(nil)!
        func down(_ key: SDL_Scancode) -> Bool { keys[Int(key.rawValue)] }
        let control = down(SDL_SCANCODE_LCTRL) || down(SDL_SCANCODE_RCTRL) || down(SDL_SCANCODE_LGUI) || down(SDL_SCANCODE_RGUI)
        let shift = down(SDL_SCANCODE_LSHIFT) || down(SDL_SCANCODE_RSHIFT)
        // SDL_Event.type is UInt32 even where the C enum imports as Int32.
        switch SDL_EventType.RawValue(truncatingIfNeeded: event.type) {
        case SDL_EVENT_QUIT.rawValue, SDL_EVENT_WINDOW_CLOSE_REQUESTED.rawValue:
            editor.doc.stop()
            editor.cancel()
            try editor.request(.quit)
        case SDL_EVENT_GAMEPAD_ADDED.rawValue, SDL_EVENT_GAMEPAD_REMOVED.rawValue:
            refreshPads = true
        case SDL_EVENT_WINDOW_FOCUS_LOST.rawValue:
            loseFocus()
        case SDL_EVENT_DROP_FILE.rawValue:
            guard let path = event.drop.data else { break }
            if editor.prompt != nil { editor.prompt?.value = String(cString: path); editor.prompt?.replace = true }
            else { try editor.request(.open, file: URL(fileURLWithPath: String(cString: path))) }
        case SDL_EVENT_TEXT_INPUT.rawValue:
            if let text = event.text.text { editor.prompt?.type(String(cString: text)) }
        case SDL_EVENT_KEY_DOWN.rawValue:
            keyboard = true
            if !event.key.repeat || event.key.scancode == SDL_SCANCODE_BACKSPACE {
                release()
                try key(event.key.scancode, control: control, shift: shift)
            }
        case SDL_EVENT_MOUSE_BUTTON_DOWN.rawValue:
            keyboard = true
            pointer = V2(event.button.x, event.button.y) * ratio
            if editor.doc.playing { SDL_SetWindowRelativeMouseMode(window, true) }
            else { try click(event.button.button, at: pointer, count: event.button.clicks, additive: shift || control) }
        case SDL_EVENT_MOUSE_BUTTON_UP.rawValue: try endClick()
        case SDL_EVENT_MOUSE_MOTION.rawValue:
            let delta = V2(event.motion.xrel, event.motion.yrel)
            if editor.doc.playing { mouse += V2(delta.x, -delta.y) }
            else { try move(to: V2(event.motion.x, event.motion.y) * ratio, by: delta * ratio, fine: shift) }
        case SDL_EVENT_MOUSE_WHEEL.rawValue:
            if editor.prompt == nil {
                let dy = event.wheel.direction == SDL_MOUSEWHEEL_FLIPPED ? -event.wheel.y : event.wheel.y
                scroll(dy, at: pointer)
            }
        default: break
        }
    }
}
