#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// The texture layout beside the viewport in edit mode. It draws the layout with the core's
/// `uvPicture`, picks and box-selects with the core's selectors, and every button adds one
/// stack entry, the same entries an agent writes with `shapeEdits`.
struct UVEditorPanel: View {
    @ObservedObject var editor: Editor
    @AppStorage(UVEditorPanel.key) private var showing = false

    static let key = "uvEditorShown"
    static var shown: Bool { UserDefaults.standard.bool(forKey: key) }

    var body: some View {
        if showing, let session = editor.meshShown {
            HStack(spacing: 0) {
                Divider()
                VStack(spacing: 0) {
                    header(session)
                    Divider()
                    UVCanvas(editor: editor, revision: session.revision, selection: session.selectionRevision)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    UVStatus(session: session)
                    Divider()
                    tools(session)
                }.frame(width: 380).background(Ink.inset)
            }
        }
    }

    private func header(_ session: MeshEdit) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "map").foregroundStyle(Ink.mint)
            Text("UV").font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 4)
            Picker("", selection: Binding(get: { session.uv.color }, set: { session.uv.color = $0; editor.meshChanged() })) {
                Text("Islands").tag("islands")
                Text("Stretch").tag("stretch")
                Text("Angle").tag("angle")
                Text("Plain").tag("plain")
            }.labelsHidden().controlSize(.small).fixedSize().help("Colour the islands, or show stretch or angle distortion")
            Menu {
                Button("Grey checker") { session.uv.texture = nil; editor.meshChanged() }
                ForEach(editor.game.textureNames.filter { $0 != Editor.uvCheckerKey }, id: \.self) { key in
                    Button(key) { session.uv.texture = key; editor.meshChanged() }
                }
            } label: { Text(session.uv.texture ?? "Checker").font(.system(size: 11)) }
                .menuStyle(.borderlessButton).controlSize(.small).fixedSize().help("Drawn under the islands")
            GlyphButton("checkerboard.rectangle", "Checker on the model while editing", active: session.uv.checker) {
                session.uv.checker.toggle()
                editor.meshChanged()
            }
            GlyphButton("arrow.up.left.and.arrow.down.right", "Frame the unit square  Home") {
                session.uv.low = V2(-0.05, -0.05)
                session.uv.high = V2(1.05, 1.05)
                editor.meshChanged()
            }
        }.padding(.horizontal, 10).frame(height: 36)
    }

    private func tools(_ session: MeshEdit) -> some View {
        let busy = session.operation != nil
        return VStack(alignment: .leading, spacing: 5) {
            row([("map", "Unwrap", "Unwrap the selected faces, or all, holding pins", { editor.uvUnwrap() }),
                 ("map.fill", "Organic", "Unwrap with automatic seams along concave and less visible edges", { editor.uvUnwrap(mode: "organic") }),
                 ("square.grid.3x3.square", "Pack", "Pack every island into the square", editor.uvPack),
                 ("wind", "Relax", "Relax toward true shapes without folding", editor.uvRelax),
                 ("camera.viewfinder", "From view", "Project the selection, or all, as the viewport looks", editor.uvProjectFromView)])
            row([("square.grid.2x2", "Straighten", "Quads to a grid, or an edge chain to a line", editor.uvStraighten),
                 ("link", "Stitch", "Close the selected seam edges", editor.uvStitch),
                 ("arrow.triangle.merge", "Weld", "Join each selected vertex's corners", editor.uvWeld),
                 ("rectangle.split.2x1", "Split", "Separate the selected faces from their island", editor.uvSplit)])
            row([("align.horizontal.left", "Align u", "Put the selection on one vertical line", { editor.uvAlign("u") }),
                 ("align.vertical.top", "Align v", "Put the selection on one horizontal line", { editor.uvAlign("v") }),
                 ("scissors", "Seam", "Mark the selected edges as seams", { editor.uvSeams("mark") }),
                 ("eraser", "Clear", "Clear seams on the selected edges", { editor.uvSeams("clear") })])
            HStack(spacing: 5) {
                wide("pin", session.uv.pins == nil ? "Pin selection" : "Pin selection (pins set)",
                     "Unwrap and relax hold the selected vertices; with nothing selected, pins clear", editor.uvSetPins)
                wide("scissors.badge.ellipsis", "Seams from islands", "Mark every edge where the layout already splits") { editor.uvSeams("islands") }
            }
        }.padding(10).disabled(busy)
    }

    private func wide(_ symbol: String, _ title: String, _ hint: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 11)).lineLimit(1).frame(maxWidth: .infinity).frame(height: 26)
        }.buttonStyle(.plain).background(Ink.raised, in: RoundedRectangle(cornerRadius: 5)).help(hint)
    }

    private func row(_ items: [(String, String, String, () -> Void)]) -> some View {
        HStack(spacing: 5) {
            ForEach(items.indices, id: \.self) { i in
                let (symbol, title, hint, action) = items[i]
                Button(action: action) {
                    VStack(spacing: 2) {
                        Image(systemName: symbol).frame(height: 14)
                        Text(title).font(.system(size: 9.5)).lineLimit(1)
                    }.frame(maxWidth: .infinity).frame(height: 36)
                }.buttonStyle(.plain).background(Ink.raised, in: RoundedRectangle(cornerRadius: 5)).help(hint)
            }
        }
    }
}

/// The toggle for the panel in the stage bar.
struct UVEditorToggle: View {
    @ObservedObject var editor: Editor
    @AppStorage(UVEditorPanel.key) private var showing = false

    var body: some View {
        GlyphButton("map", showing ? "Hide the UV editor" : "Show the UV editor beside the viewport", active: showing) {
            showing.toggle()
            editor.meshChanged()
        }
    }
}

/// Island count, use of the square, distortion and faults of the layout on show; or the drag in progress.
private struct UVStatus: View {
    let session: MeshEdit
    /// The last measurement, so redraws between edits do not measure again.
    @MainActor private static var cached: (session: ObjectIdentifier, revision: Int, metrics: UVLayoutMetrics?)?

    var body: some View {
        HStack(spacing: 10) {
            if let drag = session.uv.drag {
                Text(drag.summary).foregroundStyle(Ink.gold)
                Spacer()
                Text("X Y axis · 0–9 value · ↩ confirm · Esc cancel").foregroundStyle(Ink.muted)
            } else if let m = metrics {
                Text("\(m.islands) island\(m.islands == 1 ? "" : "s")")
                Text(String(format: "%.0f%% used", m.coverage * 100))
                Text(String(format: "stretch %.3f", m.stretch))
                if m.overlap > 0 { Text(String(format: "overlap %.1f%%", m.overlap * 100)).foregroundStyle(Ink.gold) }
                if m.flipped > 0 { Text("\(m.flipped) flipped").foregroundStyle(Ink.gold) }
                if m.outside > 0 { Text("\(m.outside) outside").foregroundStyle(Ink.gold) }
                Spacer()
            } else { Spacer() }
        }.font(.system(size: 10, design: .monospaced)).lineLimit(1).padding(.horizontal, 10).frame(height: 24)
    }

    private var metrics: UVLayoutMetrics? {
        if let cached = Self.cached, cached.session == ObjectIdentifier(session), cached.revision == session.revision { return cached.metrics }
        let measured = try? session.mesh.uvLayout()
        Self.cached = (ObjectIdentifier(session), session.revision, measured)
        return measured
    }
}

/// The layout picture with pointer and key handling.
private struct UVCanvas: NSViewRepresentable {
    let editor: Editor
    /// Passed so SwiftUI redraws when the mesh or selection changes.
    let revision: Int
    let selection: Int

    func makeNSView(context: Context) -> UVCanvasView { UVCanvasView(editor: editor) }

    func updateNSView(_ view: UVCanvasView, context: Context) {
        view.editor = editor
        view.needsDisplay = true
    }
}

/// Draws the core's layout picture for the window on show, then the vertex or edge
/// selection, pins and the box being dragged. Texture v runs down, as in the view.
final class UVCanvasView: NSView {
    var editor: Editor
    private var picture: (key: [AnyHashable], image: CGImage, low: V2, high: V2)?
    private var press: (point: CGPoint, uv: V2)?
    private var pointer: CGPoint?

    init(editor: Editor) {
        self.editor = editor
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var session: MeshEdit? { editor.meshShown }

    /// The window the picture shows, widened to the view's shape around the requested one.
    private func visible(_ state: UVEditorState) -> (low: V2, high: V2) {
        let size = V2(Float(max(1, bounds.width)), Float(max(1, bounds.height)))
        var low = state.low, high = state.high
        let center = (low + high) / 2, span = high - low
        let perPoint = max(span.x / size.x, span.y / size.y)
        low = center - size * perPoint / 2
        high = center + size * perPoint / 2
        return (low, high)
    }

    func uv(at p: CGPoint) -> V2? {
        guard let session else { return nil }
        let (low, high) = visible(session.uv)
        return low + V2(Float(p.x / max(1, bounds.width)), Float(p.y / max(1, bounds.height))) * (high - low)
    }

    private func point(_ uv: V2, low: V2, high: V2) -> CGPoint {
        let t = (uv - low) / (high - low)
        return CGPoint(x: CGFloat(t.x) * bounds.width, y: CGFloat(t.y) * bounds.height)
    }

    override func draw(_ dirty: NSRect) {
        guard let session, let context = NSGraphicsContext.current?.cgContext else { return }
        let (low, high) = visible(session.uv)
        let scale = window?.backingScaleFactor ?? 2
        let width = min(2048, max(64, Int(bounds.width * scale))), height = min(2048, max(64, Int(bounds.height * scale)))
        let faces = session.element == .face ? session.selection.mask : nil
        let key: [AnyHashable] = [session.revision, session.selectionRevision, width, height, low.x, low.y, high.x, high.y,
                                  session.uv.color, session.uv.texture ?? "", ObjectIdentifier(session)]
        if picture?.key != key {
            var options = UVPictureOptions()
            options.width = width
            options.height = height
            options.low = low
            options.high = high
            options.color = session.uv.color
            options.labels = session.uv.color == "islands"
            options.texture = session.uv.texture.flatMap { editor.game.texture($0) }
            options.checker = options.texture == nil
            options.selected = faces.flatMap { $0.contains(true) ? $0 : nil }
            if let made = try? session.mesh.uvPicture(options), let image = Self.image(made) {
                picture = (key, image, made.low, made.high)
            }
        }
        if let picture { context.saveGState(); context.interpolationQuality = .high
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(picture.image, in: bounds)
            context.restoreGState()
        }
        let mesh = session.mesh
        // Vertex and edge selections, which the picture's face highlight does not show.
        context.setFillColor(NSColor.systemYellow.cgColor)
        context.setStrokeColor(NSColor.systemYellow.cgColor)
        context.setLineWidth(2)
        switch session.element {
        case .vertex:
            for h in mesh.corners.indices where session.selection.mask[mesh.corners[h]] {
                let p = point(mesh.uvs[h], low: low, high: high)
                context.fillEllipse(in: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5))
            }
        case .edge:
            for h in mesh.corners.indices where session.selection.mask[mesh.edges[h]] {
                context.move(to: point(mesh.uvs[h], low: low, high: high))
                context.addLine(to: point(mesh.uvs[mesh.next(h)], low: low, high: high))
            }
            context.strokePath()
        case .face: break
        }
        let pinned = editor.uvPinned(session)
        if !pinned.isEmpty {
            context.setFillColor(NSColor.systemRed.cgColor)
            for h in mesh.corners.indices where pinned[mesh.corners[h]] {
                let p = point(mesh.uvs[h], low: low, high: high)
                context.fill(CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6))
            }
        }
        if let drag = session.uv.drag {
            let p = point(drag.pivot, low: low, high: high)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(1)
            context.strokeEllipse(in: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
        }
        if let (a, b) = session.uv.box {
            let pa = point(a, low: low, high: high), pb = point(b, low: low, high: high)
            let rect = CGRect(x: min(pa.x, pb.x), y: min(pa.y, pb.y), width: abs(pa.x - pb.x), height: abs(pa.y - pb.y))
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.8).cgColor)
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [4, 3])
            context.stroke(rect)
        }
    }

    static func image(_ picture: UVPicture) -> CGImage? {
        var rgba = [UInt8](repeating: 255, count: picture.width * picture.height * 4)
        for i in 0..<(picture.width * picture.height) { for k in 0..<3 { rgba[i * 4 + k] = picture.rgb[i * 3 + k] } }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: picture.width, height: picture.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: picture.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Texture units one screen point covers.
    private var perPoint: Float {
        guard let session else { return 0.01 }
        let (low, high) = visible(session.uv)
        return (high.x - low.x) / Float(max(1, bounds.width))
    }

    private func mode(_ event: NSEvent) -> SelectMode {
        event.modifierFlags.contains(.shift) ? .extend : event.modifierFlags.contains(.command) ? .toggle : .replace
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if session?.uv.drag != nil { editor.confirmUVDrag(); return }
        guard let uv = uv(at: p) else { return }
        if event.clickCount == 2 || event.modifierFlags.contains(.option) {
            editor.uvPick(at: uv, reach: 6 * perPoint, mode: mode(event), island: true)
            return
        }
        press = (p, uv)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let press, let session, let uv = uv(at: p) else { return }
        if hypot(p.x - press.point.x, p.y - press.point.y) > 3 { session.uv.box = (press.uv, uv); needsDisplay = true }
    }

    override func mouseUp(with event: NSEvent) {
        defer { press = nil }
        guard let press, let session else { return }
        if let (a, b) = session.uv.box {
            session.uv.box = nil
            editor.uvBoxSelect(a, b, mode: mode(event))
        } else { editor.uvPick(at: press.uv, reach: 6 * perPoint, mode: mode(event)) }
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        if session?.uv.drag != nil { editor.cancelUVDrag() } else { super.rightMouseDown(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pointer = p
        if session?.uv.drag != nil, let uv = uv(at: p) { editor.driveUVDrag(to: uv) }
    }

    /// Two-finger scroll or the wheel pans; with Command or Option, or a pinch, it zooms about the pointer.
    override func scrollWheel(with event: NSEvent) {
        guard let session else { return }
        let p = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            zoom(by: exp(Float(-event.scrollingDeltaY) * 0.01), about: p)
            return
        }
        let shift = V2(Float(-event.scrollingDeltaX), Float(-event.scrollingDeltaY)) * perPoint * (event.hasPreciseScrollingDeltas ? 1 : 8)
        session.uv.low += shift
        session.uv.high += shift
        editor.meshChanged()
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 / max(0.05, 1 + Float(event.magnification)), about: convert(event.locationInWindow, from: nil))
    }

    private func zoom(by factor: Float, about p: CGPoint) {
        guard let session, let anchor = uv(at: p) else { return }
        let (low, high) = visible(session.uv)
        let f = min(max(factor, 0.2), 5), span = (high - low) * f
        guard span.x > 1e-4, span.x < 1e3 else { return }
        session.uv.low = anchor - (anchor - low) * f
        session.uv.high = session.uv.low + span
        editor.meshChanged()
    }

    override func keyDown(with event: NSEvent) {
        guard let session, let text = event.charactersIgnoringModifiers else { return super.keyDown(with: event) }
        if session.uv.drag != nil {
            let key = event.keyCode == 53 ? "\u{1b}" : event.keyCode == 36 || event.keyCode == 76 ? "\r" : event.keyCode == 51 ? "\u{7f}" : text
            if editor.uvDragKey(key) == .ignored { super.keyDown(with: event) }
            return
        }
        let at = pointer.flatMap { uv(at: $0) } ?? (session.uv.low + session.uv.high) / 2
        switch text.lowercased() {
        case "g": editor.beginUVDrag(.move, at: at)
        case "r": editor.beginUVDrag(.rotate, at: at)
        case "s": editor.beginUVDrag(.scale, at: at)
        case "a" where event.modifierFlags.contains(.command): editor.meshSelectAll()
        default:
            if event.keyCode == 115 {
                session.uv.low = V2(-0.05, -0.05)
                session.uv.high = V2(1.05, 1.05)
                editor.meshChanged()
            } else { super.keyDown(with: event) }
        }
    }

    override func resignFirstResponder() -> Bool {
        if session?.uv.drag != nil { editor.cancelUVDrag() }
        return super.resignFirstResponder()
    }
}
#endif
