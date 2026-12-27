import Foundation
@_spi(Studio) import Meridian

/// One layout for drawing and hit testing. Pointer positions and panel geometry
/// use logical units, while GL always gets the framebuffer's pixel dimensions.
struct StudioCanvas {
    static let properties = ["position", "rotation", "scale", "color", "emission", "metallic", "roughness"]
    static let panel = V4(0.065, 0.085, 0.11, 1), control = V4(0.14, 0.18, 0.23, 1)
    static let active = V4(0.10, 0.34, 0.38, 1), accent = V4(0.43, 0.94, 0.84, 1)
    static let ink = V4(0.90, 0.94, 0.98, 1), muted = V4(0.64, 0.73, 0.80, 1)
    static let gold = V4(1, 0.73, 0.27, 1), danger = V4(1, 0.49, 0.43, 1)
    let width, height, scale: Float
    let view, ruler: Viewport
    var hud: PortableHUD
    var hits = [(Viewport, Command)]()
    var handles = [(axis: Int, end: V2, unitsPerPixel: V2)]()

    init(pixels: V2) {
        let fit = min(pixels.x / 1080, pixels.y / 720)
        let scale = min(fit, max(1, fit * 0.8))
        self.scale = scale
        let w = pixels.x / scale, h = pixels.y / scale
        width = w
        height = h
        view = Viewport(x: 222, y: 53, width: w - 546, height: h - 185)
        ruler = Viewport(x: 237, y: h - 75, width: w - 266, height: 38)
        hud = PortableHUD(scale: scale)
    }

    func command(at p: V2) -> Command? { hits.last { $0.0.contains(p) }?.1 }

    mutating func box(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: V4, radius: Float = 0) {
        hud.box(x, y, w, h, radius, color)
    }

    mutating func label(_ title: String, _ x: Float, _ y: Float, _ w: Float, _ color: V4 = StudioCanvas.ink, size: Float = 10) {
        let count = max(0, Int(w / size))
        hud.label(String(title.uppercased().prefix(count)), x, y, size, color)
    }

    mutating func button(_ title: String, _ x: Float, _ y: Float, _ w: Float, _ command: Command,
                         on: Bool = false, enabled: Bool = true, height: Float = 27, size: Float = 10) {
        box(x, y, w, height, on ? Self.active : Self.control, radius: 4)
        if enabled { hits.append((Viewport(x: x, y: y, width: w, height: height), command)) }
        let pad = max(6, (w - Float(title.count) * size) / 2)
        label(title, x + pad, y + (height - size) / 2, w - pad, !enabled ? Self.muted : on ? Self.accent : Self.ink, size: size)
    }

    mutating func layout(_ editor: Workspace) {
        let doc = editor.doc, edge = height - 132
        hud = PortableHUD(scale: scale)
        hits.removeAll(keepingCapacity: true)
        handles.removeAll(keepingCapacity: true)
        editor.viewport = view
        editor.rows = max(1, Int((edge - 175) / 25))
        editor.refreshTree()
        box(0, 0, width, 53, Self.panel)
        box(0, 53, 222, view.height, Self.panel)
        box(width - 324, 53, 324, view.height, Self.panel)
        box(0, edge, width, 132, Self.panel)
        label("Meridian", 15, 20, 115, Self.accent, size: 13)
        button("New", 136, 13, 48, .new)
        button("Project +", 189, 13, 102, .project)
        button("Open", 296, 13, 58, .open)
        button("Save", 359, 13, 58, .save)
        button("Save as", 422, 13, 87, .saveAs)
        button("Undo", 523, 13, 62, .undo, enabled: doc.canUndo)
        button("Redo", 590, 13, 62, .redo, enabled: doc.canRedo)
        label((doc.dirty ? "+ " : "") + (doc.file?.lastPathComponent ?? "Untitled"), 673, 21, width - 812, Self.muted)
        button("Play  F5", width - 118, 11, 103, .play, on: true, height: 31)
        hierarchy(editor)
        inspector(editor)
        timeline(editor)
        if doc.members.count == 1 && editor.tools.panel == .object { marker(doc) }
        else if doc.members.count > 1 && !doc.previewing && !editor.reviewing {
            for id in doc.members {
                guard let pose = doc.displayed.presentedEntity(id), pose.hidden != true,
                      let p = doc.eye.project(pose.position, aspect: view.aspect) else { continue }
                let center = view.origin + p.uv * view.size
                if view.contains(center) {
                    box(center.x - 4, center.y - 4, 8, 8, id == doc.selection ? Self.gold : Self.accent, radius: 4)
                }
            }
        }
        if let prompt = editor.prompt {
            let w = min(width - 80, 880), x = (width - w) / 2, y = height / 2 - 76
            box(0, 0, width, height, V4(0, 0, 0, 0.6))
            box(x, y, w, 151, Self.panel, radius: 9)
            label(prompt.title, x + 18, y + 19, w - 36, Self.accent)
            box(x + 14, y + 47, w - 28, 35, prompt.replace ? Self.active : Self.control, radius: 3)
            let value = String(prompt.value.suffix(Int((w - 66) / 11)))
            label(value + "_", x + 23, y + 59, w - 46, Self.ink, size: 11)
            button("Esc  cancel", x + w - 276, y + 102, 120, .cancel)
            button("Enter  apply", x + w - 148, y + 102, 134, .confirm, on: true)
            label("Ctrl A select all   Ctrl V paste", x + 18, y + 111, w - 315, Self.muted)
        }
        box(0, height - 27, width, 27, Self.control)
        let progress = editor.export?.progress.read().message
        label(editor.failure ? editor.status : progress ?? editor.status, 12, height - 19, width - 22,
              editor.failure ? Self.danger : Self.ink, size: 9)
    }

    private mutating func hierarchy(_ editor: Workspace) {
        let doc = editor.doc, bottom = height - 132
        label("Shift click to group", 14, 65, 201, Self.accent, size: 9)
        let end = min(editor.tree.count, editor.scroll + editor.rows)
        for i in editor.scroll..<end {
            let row = editor.tree[i], y = 87 + 25 * Float(i - editor.scroll)
            let inset = min(83, Float(row.depth * 12)) + 13
            let color = doc.game.isLockedByCollection(row.id) ? Self.gold : Self.ink
            let hidden = doc.game.entities[row.id]?.hidden == true
            if doc.members.contains(row.id) { box(7, y, 207, 24, Self.active, radius: 3) }
            if inset > 14 { hud.line(V2(inset - 8, y + 4), V2(inset - 8, y + 19), 1, Self.muted) }
            label(row.id, inset, y + 7, 211 - inset, hidden ? Self.muted : color)
            hits.append((Viewport(x: 6, y: y, width: 209, height: 25), .select(row.id)))
        }
        if editor.tree.isEmpty { label("Add an object below", 13, 96, 200, Self.muted) }
        if editor.tree.count > editor.rows {
            let unit = 25 * Float(editor.rows) / Float(editor.tree.count)
            box(216, 87 + unit * Float(editor.scroll), 3, unit * Float(editor.rows), Self.accent)
        }
        button("+ Cube", 12, bottom - 85, 96, .add("cube"))
        button("+ Sphere", 113, bottom - 85, 96, .add("sphere"))
        button("Import model", 12, bottom - 48, 197, .importModel)
    }

    private mutating func inspector(_ editor: Workspace) {
        let doc = editor.doc, x = width - 311
        editor.tools.refresh(doc)
        for (i, panel) in Panel.allCases.enumerated() {
            button(panel.rawValue, x + Float(i * 60), 57, 57, .panel(panel), on: panel == editor.tools.panel, size: 8)
        }
        if editor.tools.panel == .film { filmPanel(editor, x); return }
        if doc.members.count > 1 && editor.tools.panel != .curve { groupPanel(editor, x); return }
        guard let e = doc.shown else {
            label("Select in scene or list", x, 108, 290, Self.muted)
            return
        }
        switch editor.tools.panel {
        case .mesh: meshPanel(editor, x); return
        case .pose: posePanel(editor, x); return
        case .curve: curvePanel(editor, x); return
        case .object, .film: break
        }
        label(e.id, x, 101, 290, Self.ink, size: 12)
        label(e.mesh + (e.parent.map { "  /  " + $0 } ?? ""), x, 127, 290, Self.muted)
        button("Frame", x, 150, 84, .frame)
        button("Parent", x + 90, 150, 99, .parent)
        button(e.hidden == true ? "Show" : "Hide", x + 195, 150, 102, .visibility)
        label("Local transform   /   radians", x, 199, 298, Self.accent, size: 9)
        for (row, path) in Self.properties.enumerated() {
            let y = 221 + Float(row * 32) + (row >= 3 ? 30 : 0)
            if row == 3 { label("Inline material   /   linear RGB", x, y - 22, 298, Self.accent, size: 9) }
            guard let values = AnimationRegistry.value(path, of: e) else { continue }
            let keyed = doc.keyTimes(path).contains(Double(doc.tick))
            label(path, x, y + 8, 91, path == editor.property ? Self.gold : Self.muted, size: 9)
            for (channel, value) in values.enumerated() {
                let width: Float = 173 / Float(values.count)
                let title = String(format: "%.5g", value)
                let size: Float = title.count > 6 ? 7 : 9
                button(title, x + 90 + Float(channel) * width, y, width - 3, .value(path, channel),
                       on: path == editor.property, height: 25, size: size)
            }
            button(keyed ? "#" : "+", x + 269, y, 28, .key(path), on: keyed, enabled: doc.shot != nil, height: 25)
        }
        button("Look / " + (e.visualMaterial ?? "Local"), x, 480, 297, .material)
        button("Duplicate", x, 516, 145, .duplicate)
        button("Delete", x + 152, 516, 145, .delete)
        let hint = doc.shot == nil ? "Click or drag a value" : "Values write keys at playhead"
        label(hint, x, 562, 297, Self.muted, size: 9)
        if height >= 790 {
            label("X Y Z     Yaw Pitch Roll", x, 587, 297, Self.muted, size: 9)
            label("Color multiplies library look", x, 608, 297, Self.muted, size: 9)
        }
    }

    private mutating func timeline(_ editor: Workspace) {
        let doc = editor.doc, top = height - 132
        button(doc.sequence ?? "Base", 12, top + 9, 171, .choose, on: doc.shot != nil)
        button("+", 189, top + 9, 31, .sequence)
        button(doc.previewing ? "Pause" : "Preview", 237, top + 9, 93, .preview, on: doc.previewing)
        button("T " + String(doc.tick), 337, top + 9, 98, .seek, enabled: doc.shot != nil)
        button("/ " + String(doc.shot?.duration ?? 0), 442, top + 9, 99, .duration, enabled: doc.shot != nil)
        button("Key  I", 553, top + 9, 90, .key(editor.property), enabled: doc.shot != nil)
        button("Remove key", 650, top + 9, 122, .unkey, enabled: doc.shot != nil && doc.members.count == 1)
        button("Store view", 792, top + 9, 115, .camera)
        button("Film", 915, top + 9, 83, .panel(.film), on: editor.tools.panel == .film)
        label(editor.property, 15, top + 64, 200, Self.gold)
        guard let shot = doc.shot else {
            label("Base values   /   select a take to edit animation", ruler.x, ruler.y + 12, ruler.width, Self.muted)
            return
        }
        let length = Double(max(doc.lastTick, 1))
        box(ruler.x, ruler.y, ruler.width, ruler.height, Self.control, radius: 3)
        for i in 0...10 {
            let x = ruler.x + Float(i) / 10 * ruler.width
            hud.line(V2(x, ruler.y), V2(x, ruler.y + 9), 1, Self.muted)
        }
        for t in doc.keyTimes(editor.property) where t < Double(shot.duration) {
            let x = ruler.x + Float(min(1, t / length)) * ruler.width
            box(x - 3, ruler.y + 14, 6, 13, Self.gold, radius: 2)
        }
        let x = ruler.x + Float(Double(doc.tick) / length) * ruler.width
        hud.line(V2(x, ruler.y - 3), V2(x, ruler.y + ruler.height + 3), 2, Self.accent)
        hits.append((ruler, .timeline))
    }

    private mutating func marker(_ doc: StudioDocument) {
        guard !doc.previewing, let id = doc.selection, let posed = doc.displayed.presentedEntity(id),
              posed.hidden != true else { return }
        let eye = doc.eye, delta = V3(posed.position - eye.position), z = dot(delta, eye.forward)
        guard z >= eye.near, z <= eye.far else { return }
        let units = view.height / (2 * z * tanf(eye.fovY * 0.5))
        let p = view.origin + view.size * 0.5 + V2(dot(delta, eye.right), -dot(delta, eye.up)) * units
        guard view.contains(p) else { return }
        // Position is authored in parent space. Project its derivative through
        // the perspective divide, including the parent's scale and rotation.
        let parent = (doc.selected?.parent).flatMap { doc.displayed.presentedEntity($0) }
        let colors = [V4(1, 0.39, 0.31, 1), V4(0.49, 0.93, 0.42, 1), V4(0.29, 0.68, 1, 1)]
        for i in 0..<3 {
            var axis = D3.zero
            axis[i] = Double(parent?.scale[i] ?? 1)
            if let parent { axis = parent.rotation.rotate(axis) }
            let unit = V3(axis)
            let tangent = unit - delta * (dot(unit, eye.forward) / z)
            let derivative = V2(dot(tangent, eye.right), -dot(tangent, eye.up)) * units
            let magnitude = (derivative.x * derivative.x + derivative.y * derivative.y).squareRoot()
            guard magnitude > 0.15 * units * length(unit), magnitude.isFinite else { continue }
            let tip = p + derivative * (43 / magnitude)
            guard view.contains(tip) else { continue }
            hud.line(p, tip, 3, colors[i])
            if doc.selected?.joint == nil {
                box(tip.x - 5, tip.y - 5, 10, 10, colors[i], radius: 5)
                handles.append((i, tip, derivative / (magnitude * magnitude)))
            }
        }
        box(p.x - 4, p.y - 4, 8, 8, Self.gold, radius: 4)
    }
}
