#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI

extension Editor {
    /// Landmarks of the active sculpt, sorted by name, with their current object-space positions.
    var sculptLandmarks: [(name: String, landmark: SculptLandmark, position: V3)] {
        guard let mode = sculptMode, let sculpt = game.sculpt(mode.name) else { return [] }
        let notes = game.sculptNotes(mode.name)
        return notes.landmarks.keys.sorted().compactMap { key in
            guard let mark = notes.landmarks[key], let pos = sculpt.position(of: mark) else { return nil }
            return (key, mark, pos)
        }
    }

    /// Generate a fresh landmark name when the user clicks without typing one.
    func nextSculptLandmarkName() -> String {
        guard let mode = sculptMode else { return "landmark 1" }
        let existing = game.sculptNotes(mode.name).landmarks
        var index = 1
        while existing["landmark \(index)"] != nil { index += 1 }
        return "landmark \(index)"
    }

    /// Commit a `SculptNotes` change as one undo step. Returns false when unchanged.
    @discardableResult
    func applySculptNotes(_ label: String, update: (inout SculptNotes, Sculpt) throws -> Void) -> Bool {
        guard let mode = sculptMode, !playing, let sculpt = game.sculpt(mode.name) else { return false }
        finishGesture()
        let before = game.sculptNotes(mode.name), state = editorState
        var next = before
        do {
            try update(&next, sculpt)
            guard next != before else { return false }
            try game.setSculptNotes(next, for: mode.name)
            record(label, .sculpt(SculptStep(name: mode.name, edit: .notes(before: before, after: next), action: .notes)), before: state)
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Add or move a landmark at a surface hit or nearest point, as one undo step.
    func setSculptLandmark(_ label: String, at point: V3) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmed.isEmpty ? nextSculptLandmarkName() : trimmed
        applySculptNotes("Set landmark \(key)") { notes, sculpt in
            try Sculpt.validateLandmarkName(key)
            guard let mark = sculpt.landmark(at: point) else {
                throw StudioError.message("A landmark needs a finite point within ±1000000 meters")
            }
            notes.landmarks[key] = mark
        }
    }

    /// Rename a landmark as one undo step.
    func renameSculptLandmark(_ old: String, to fresh: String) {
        let key = fresh.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key != old else { return }
        applySculptNotes("Rename landmark") { notes, _ in
            try Sculpt.validateLandmarkName(key)
            guard let mark = notes.landmarks[old] else { throw StudioError.message("No landmark named \(old)") }
            guard notes.landmarks[key] == nil else { throw StudioError.message("A landmark named \(key) already exists") }
            notes.landmarks.removeValue(forKey: old)
            notes.landmarks[key] = mark
        }
    }

    /// Remove a landmark as one undo step.
    func removeSculptLandmark(_ key: String) {
        applySculptNotes("Remove landmark \(key)") { notes, _ in
            guard notes.landmarks.removeValue(forKey: key) != nil else { throw StudioError.message("No landmark named \(key)") }
        }
    }

    /// Turn the camera to center a landmark.
    func frameSculptLandmark(_ key: String) {
        guard let mode = sculptMode, let sculpt = game.sculpt(mode.name),
              let mark = game.sculptNotes(mode.name).landmarks[key], let pos = sculpt.position(of: mark) else { return }
        var camera = game.camera
        let target = sculptWorldPoint(pos)
        let distance = Double(length(V3(target - camera.position)))
        camera.position = target - D3(camera.forward) * distance
        navigate(camera)
    }

    /// Nearest landmark within 12 pixels of `p`, preferring unoccluded pins.
    func sculptLandmarkHit(at p: V2, view: ViewRays) -> String? {
        guard let mode = sculptMode, mode.showLandmarks, let bench = sculptBench else { return nil }
        let sculpt = bench.shown, eye = sculptObjectPoint(view.camera.position)
        let span = max(1e-4, (sculpt.bounds.high - sculpt.bounds.low).max())
        var best: (name: String, occluded: Bool, dist: Float)?
        let notes = game.sculptNotes(mode.name)
        for key in notes.landmarks.keys.sorted() {
            guard let mark = notes.landmarks[key], let pos = sculpt.position(of: mark),
                  let screen = view.project(sculptWorldPoint(pos)) else { continue }
            let d = screenLength(screen - p)
            guard d <= 12 else { continue }
            let reach = length(pos - eye)
            let wall = bench.hit(from: eye, direction: pos - eye)
            let occluded = wall.map { $0.distance < reach - 0.015 * span } ?? false
            if let current = best {
                if (!occluded && current.occluded) || (occluded == current.occluded && d < current.dist) {
                    best = (key, occluded, d)
                }
            } else { best = (key, occluded, d) }
        }
        return best?.name
    }

    func updateSculptLandmarkHover(_ p: V2, view: ViewRays) {
        guard let bench = sculptBench else { return }
        bench.hoveredLandmark = sculptLandmarkHit(at: p, view: view)
    }

    func beginSculptLandmark(at p: V2, view: ViewRays) {
        guard let mode = sculptMode, let bench = sculptBench else { return }
        if let key = sculptLandmarkHit(at: p, view: view),
           let mark = game.sculptNotes(mode.name).landmarks[key] {
            bench.gesture = .landmark(name: key, original: mark, current: mark)
            return
        }
        guard let hit = sculptHit(p, view: view) else { return }
        let chosen = mode.landmarkName
        let usedCustom = !chosen.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let key = usedCustom ? chosen.trimmingCharacters(in: .whitespacesAndNewlines) : nextSculptLandmarkName()
        let placed = applySculptNotes("Set landmark \(key)") { notes, _ in
            try Sculpt.validateLandmarkName(key)
            notes.landmarks[key] = SculptLandmark(vertices: hit.vertices, weights: hit.weights)
        }
        if placed && usedCustom { changeSculptMode(store: false) { $0.landmarkName = "" } }
        bench.hoveredLandmark = key
    }

    func dragSculptLandmark(to p: V2, name: String, original: SculptLandmark, view: ViewRays) {
        guard let bench = sculptBench, let hit = sculptHit(p, view: view) else { return }
        bench.gesture = .landmark(name: name, original: original, current: SculptLandmark(vertices: hit.vertices, weights: hit.weights))
    }

    func endSculptLandmark(name: String, original: SculptLandmark, current: SculptLandmark) {
        guard current != original else { return }
        applySculptNotes("Move landmark \(name)") { notes, _ in
            notes.landmarks[name] = current
        }
    }

    /// Draw all landmarks as crosshairs and crisp pills on the viewport guide layer.
    func drawSculptLandmarks(_ mode: SculptMode, view: ViewRays) {
        guard mode.showLandmarks, let bench = sculptBench else { return }
        let sculpt = bench.shown, eye = sculptObjectPoint(view.camera.position)
        let span = max(1e-4, (sculpt.bounds.high - sculpt.bounds.low).max())
        var marks = game.sculptNotes(mode.name).landmarks
        if case .landmark(let dragged, _, let current) = bench.gesture { marks[dragged] = current }
        guard !marks.isEmpty else { return }
        let gold = NSColor(srgbRed: 1, green: 0.88, blue: 0.3, alpha: 1)
        let mint = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1)
        for key in marks.keys.sorted() {
            guard let mark = marks[key], let pos = sculpt.position(of: mark),
                  let screen = view.project(sculptWorldPoint(pos)) else { continue }
            let reach = length(pos - eye)
            let wall = bench.hit(from: eye, direction: pos - eye)
            let occluded = wall.map { $0.distance < reach - 0.015 * span } ?? false
            let active = bench.hoveredLandmark == key
            let color = (active ? mint : gold).withAlphaComponent(occluded && !active ? 0.38 : 0.98)
            let c = CGPoint(x: CGFloat(screen.x), y: CGFloat(screen.y)), arm: CGFloat = active ? 7 : 5.5
            let cross = NSBezierPath()
            cross.move(to: CGPoint(x: c.x - arm, y: c.y))
            cross.line(to: CGPoint(x: c.x + arm, y: c.y))
            cross.move(to: CGPoint(x: c.x, y: c.y - arm))
            cross.line(to: CGPoint(x: c.x, y: c.y + arm))
            sculptStrokePath(cross, color, active ? 1.8 : 1.4)
            sculptDrawBadge(key, at: CGPoint(x: c.x + arm + 4, y: c.y - 9), color: color,
                            background: NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: occluded && !active ? 0.45 : 0.84))
        }
    }
}

/// Panel controls for placing, renaming, framing and removing landmarks.
struct SculptLandmarksSection: View {
    @ObservedObject var editor: Editor
    let mode: SculptMode
    @State private var editing: String?
    @State private var draft = ""

    var body: some View {
        let items = editor.sculptLandmarks
        sculptToggle("Show landmarks", mode.showLandmarks, hint: "Draw landmark pins and names on the surface") { on in
            editor.changeSculptMode(store: false) { $0.showLandmarks = on }
        }
        HStack(spacing: 5) {
            TextField("New landmark name", text: Binding(get: { mode.landmarkName }, set: { v in
                editor.changeSculptMode(store: false) { $0.landmarkName = v }
            })).textFieldStyle(.roundedBorder).controlSize(.small)
            Button(mode.tool == .landmark ? "Placing" : "Place") { editor.selectSculptTool(.landmark) }
                .controlSize(.small).disabled(mode.tool == .landmark)
                .help("Landmark tool  P: click the surface to place, drag a pin to move")
        }
        ForEach(items, id: \.name) { item in
            HStack(spacing: 4) {
                Image(systemName: "mappin").font(.system(size: 10)).foregroundStyle(Ink.gold)
                if editing == item.name {
                    TextField("Name", text: $draft, onCommit: {
                        editor.renameSculptLandmark(item.name, to: draft)
                        editing = nil
                    }).textFieldStyle(.roundedBorder).controlSize(.small)
                    GlyphButton("checkmark", "Save name") {
                        editor.renameSculptLandmark(item.name, to: draft)
                        editing = nil
                    }
                } else {
                    Text(item.name).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    GlyphButton("scope", "Center view on landmark") { editor.frameSculptLandmark(item.name) }
                    GlyphButton("pencil", "Rename landmark") { editing = item.name; draft = item.name }
                    GlyphButton("xmark", "Remove landmark") { editor.removeSculptLandmark(item.name) }
                }
            }.frame(height: 24)
        }
        sculptNote(items.isEmpty ? "P activates the Landmark tool. Click the surface to place a pin, or drag one to move it. Saved with the scene."
                   : "\(items.count) landmark\(items.count == 1 ? "" : "s"), saved with the scene and shared with the agent.")
    }
}
#endif
