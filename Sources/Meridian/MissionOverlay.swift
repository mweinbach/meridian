#if os(macOS)
import AppKit

extension HUDPresentation {
    /// Call with a top-left origin, in the same units as the viewport.
    public func paint(in context: CGContext, viewport: HUDViewport) {
        var hud = PortableHUD()
        hud.compose(self, in: viewport)
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        for stroke in hud.strokes {
            let c = stroke.color, p = stroke.endpoints, r = CGFloat(stroke.shape.z)
            let ink = CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(c.w))
            if stroke.shape.x == 0 && stroke.shape.y == 0 && (p.x != p.z || p.y != p.w) {
                context.setStrokeColor(ink)
                context.setLineWidth(2 * r)
                context.move(to: CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
                context.addLine(to: CGPoint(x: CGFloat(p.z), y: CGFloat(p.w)))
                context.strokePath()
            } else {
                let dx = CGFloat(stroke.shape.x) + r, dy = CGFloat(stroke.shape.y) + r
                let box = CGRect(x: CGFloat(p.x) - dx, y: CGFloat(p.y) - dy, width: 2 * dx, height: 2 * dy)
                context.setFillColor(ink)
                if r == 0 { context.fill(box) }
                else {
                    context.addPath(CGPath(roundedRect: box, cornerWidth: r, cornerHeight: r, transform: nil))
                    context.fillPath()
                }
            }
        }
    }
}

/// A non-interactive layer in display points. The world renders at any resolution;
/// progress, compass and action prompts stay legible at the display's native scale.
@MainActor public final class MissionOverlay: NSView {
    private var status: MissionStatus?
    private var shot: CutsceneStatus?
    private var camera = Camera()
    private var impact = false
    private var gamepad = false
    private var authored: HUDPresentation?
    private var ownedKeys = Set<UInt16>()

    /// The same physical key positions work in both AppKit hosts. Keep
    /// ownership until key-up even when confirmation closes the menu.
    public func handleHUDKey(_ event: NSEvent, game: Game) -> Bool {
        let key = event.keyCode
        if event.type == .keyUp { return ownedKeys.remove(key) != nil }
        if !event.isARepeat { ownedKeys.remove(key) }
        guard game.hud != nil, !event.modifierFlags.contains(.command) else { return false }
        if event.isARepeat && ownedKeys.contains(key) { return true }
        let input: HUDInput?
        switch key {
        case 123, 126, 13: input = .previous
        case 124, 125, 1: input = .next
        case 36, 76, 49, 3: input = .accept
        case 53, 51: input = .cancel
        case 48: input = .toggle
        default: input = nil
        }
        guard game.hudCapturesInput || (!event.isARepeat && input == .toggle) else { return false }
        if !event.isARepeat, let input, !game.handleHUD(input) { return false }
        ownedKeys.insert(key)
        return true
    }
    private static let ink = NSColor(srgbRed: 0.032, green: 0.085, blue: 0.107, alpha: 0.85)
    private static let gold = NSColor(srgbRed: 1, green: 0.825, blue: 0.46, alpha: 1)
    private static let mint = NSColor(srgbRed: 0.59, green: 0.94, blue: 0.83, alpha: 1)

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public func update(_ game: Game, gamepad: Bool = false) {
        let scene = game.cutsceneStatus
        let display = game.hudPresentation(gamepad: gamepad)
        let next = game.player == nil || scene != nil || display != nil ? nil : game.missionStatus
        guard display != authored || gamepad != self.gamepad ||
              scene?.caption != shot?.caption || scene?.skippable != shot?.skippable ||
              next != status || impact != game.hasFractures || (next != nil && game.camera != camera) else { return }
        shot = scene
        authored = display
        self.gamepad = gamepad
        impact = game.hasFractures
        status = next
        camera = game.camera
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        if let authored, let context = NSGraphicsContext.current?.cgContext {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            authored.paint(in: context, viewport: hudViewport)
            return
        }
        Self.paint(status, camera: camera, size: bounds.size, impact: impact, shot: shot, gamepad: gamepad)
    }

    public var hudViewport: HUDViewport {
        let insets = safeAreaInsets
        return HUDViewport(size: V2(Float(bounds.width), Float(bounds.height)),
                           topLeft: V2(Float(insets.left), Float(insets.top)),
                           bottomRight: V2(Float(insets.right), Float(insets.bottom)))
    }

    /// The same overlay as live play. HDR exports intentionally omit display-referred UI.
    public static func capture(_ game: Game, frame: HDRFrame, settings: RenderSettings) throws -> Data {
        let status = game.player == nil ? nil : game.missionStatus
        guard status != nil || game.hasFractures || game.playback != nil || game.hud != nil else { return frame.png(settings: settings) }
        var pixels = frame.rgba8(settings: settings)
        guard let image = try composite(game, into: &pixels, settings: settings),
              let result = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return result
    }

    /// Freeze only the overlay at shutter open, before advancing the simulation.
    struct Snapshot {
        let status: MissionStatus?
        let camera: Camera
        let impact: Bool
        let shot: CutsceneStatus?
        let authored: HUDPresentation?

        init(_ game: Game) {
            status = game.player == nil ? nil : game.missionStatus
            camera = game.camera
            impact = game.hasFractures
            shot = game.cutsceneStatus
            authored = game.hudPresentation()
        }

        /// Only a caption, as an edit shows it.
        init(caption: String) {
            authored = nil
            status = nil
            camera = Camera()
            impact = false
            shot = CutsceneStatus(name: "", tick: 0, duration: 1, paused: false, skippable: false, caption: caption)
        }
    }

    static func composite(_ game: Game, into pixels: inout [UInt8], settings: RenderSettings,
                          movie: Bool = false) throws -> CGImage? {
        try composite(Snapshot(game), into: &pixels, settings: settings, movie: movie)
    }

    static func composite(_ overlay: Snapshot, into pixels: inout [UInt8], settings: RenderSettings,
                          movie: Bool) throws -> CGImage? {
        _ = NSApplication.shared
        let w = settings.width, h = settings.height
        return try pixels.withUnsafeMutableBytes { storage -> CGImage? in
            guard let context = CGContext(data: storage.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: 4 * w, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw CocoaError(.fileWriteUnknown) }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            if let display = overlay.authored {
                if movie { return nil }
                context.translateBy(x: 0, y: CGFloat(h))
                context.scaleBy(x: 1, y: -1)
                display.paint(in: context, viewport: HUDViewport(size: V2(Float(w), Float(h))))
                return context.makeImage()
            }
            let scale = max(1, CGFloat(h) / 650)
            context.scaleBy(x: scale, y: scale)
            paint(overlay.status, camera: overlay.camera, size: NSSize(width: CGFloat(w) / scale, height: CGFloat(h) / scale),
                  impact: overlay.impact, shot: overlay.shot, showSkip: !movie)
            return movie ? nil : context.makeImage()
        }
    }

    private static func paint(_ status: MissionStatus?, camera: Camera, size: CGSize, impact: Bool, shot: CutsceneStatus?,
                              showSkip: Bool = true, gamepad: Bool = false) {
        guard let context = NSGraphicsContext.current?.cgContext, size.width > 0, size.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let scale = min(1, size.width / 530, size.height / 320)
        context.scaleBy(x: scale, y: scale)
        let w = size.width / scale, h = size.height / scale
        func panel(_ rect: CGRect, radius: CGFloat, color: NSColor = ink) {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, width: CGFloat, size: CGFloat,
                   color: NSColor = .white, mono: Bool = false, centered: Bool = false, tracking: CGFloat = 0) {
            let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold) :
                              NSFont.systemFont(ofSize: size, weight: .semibold)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            paragraph.alignment = centered ? .center : .left
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color,
                .paragraphStyle: paragraph, .kern: tracking]
            (text as NSString).draw(in: CGRect(x: x, y: y, width: width, height: ceil(size * 1.35)), withAttributes: attributes)
        }
        if let shot {
            if let text = shot.caption {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 17, weight: .medium),
                    .foregroundColor: NSColor.white, .paragraphStyle: paragraph]
                let width = min(w - 88, 720)
                let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
                let bounds = (text as NSString).boundingRect(with: CGSize(width: width, height: h * 0.5),
                                                             options: options, attributes: style)
                let height = ceil(bounds.height)
                let span = min(width, ceil(bounds.width) + 4)
                panel(CGRect(x: (w - span) / 2 - 14, y: 46, width: span + 28, height: height + 14),
                      radius: 7, color: .black.withAlphaComponent(0.7))
                (text as NSString).draw(with: CGRect(x: (w - width) / 2, y: 53, width: width, height: height),
                                        options: options, attributes: style)
            }
            if showSkip && shot.skippable {
                panel(CGRect(x: w - 108, y: 12, width: 88, height: 25), radius: 12)
                label(gamepad ? "X   Skip" : "F   Skip", w - 108, 16, width: 88, size: 12, centered: true)
            }
            return
        }
        if impact {
            panel(CGRect(x: w / 2 - 3, y: h / 2 - 3, width: 6, height: 6), radius: 3)
            panel(CGRect(x: w / 2 - 1.7, y: h / 2 - 1.7, width: 3.4, height: 3.4), radius: 1.7, color: .white)
            if status?.canInteract != true && status?.finished != true {
                panel(CGRect(x: w - 134, y: 22, width: 112, height: 36), radius: 18)
                panel(CGRect(x: w - 126, y: 29, width: 23, height: 22), radius: 6, color: gold)
                label(gamepad ? "RT" : "G", w - 126, 32, width: 23, size: 12, color: ink, centered: true)
                label("Impact", w - 94, 32, width: 62, size: 12)
            }
        }
        guard let status else { return }
        let tint = status.finished || status.canInteract ? mint : gold
        func diamond(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, filled: Bool) {
            let path = NSBezierPath()
            path.move(to: CGPoint(x: x, y: y + r))
            path.line(to: CGPoint(x: x + r, y: y))
            path.line(to: CGPoint(x: x, y: y - r))
            path.line(to: CGPoint(x: x - r, y: y))
            path.close()
            tint.set()
            path.lineWidth = 1.5
            if filled { path.fill() } else { path.stroke() }
        }
        let edge: CGFloat = 22
        let top = h - edge
        let card = min(w - 2 * edge - 124, max(264, CGFloat(status.objective.count) * 7.6 + 68))
        panel(CGRect(x: edge, y: top - 68, width: card, height: 68), radius: 9)
        let cx = edge + 24
        diamond(cx, top - 29, 11, filled: false)
        diamond(cx, top - 29, 4.5, filled: true)
        label(status.title.uppercased(), edge + 46, top - 25, width: card - 112, size: 10, color: tint, tracking: 1.65)
        label("\(status.completedCount) / \(status.total)", edge + card - 64, top - 25, width: 56, size: 10, mono: true, centered: true)
        label(status.objective, edge + 46, top - 48, width: card - 54, size: 15)
        let barWidth = card - 32
        let progress = barWidth * CGFloat(status.completedCount) / CGFloat(status.total)
        panel(CGRect(x: edge + 16, y: top - 58, width: barWidth, height: 2), radius: 1, color: .white.withAlphaComponent(0.22))
        if progress > 0 { panel(CGRect(x: edge + 16, y: top - 58, width: progress, height: 2), radius: 1, color: tint) }
        let time = status.elapsedTicks / 60
        let clock = String(format: "%02ld:%02ld", time / 60, time % 60)
        let heading = (Int((camera.yaw.remainder(dividingBy: 2 * .pi) * 180 / .pi).rounded()) + 360) % 360
        let direction = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"][((heading + 22) / 45) % 8]
        let box = w - edge - 114
        panel(CGRect(x: box, y: top - 32, width: 114, height: 32), radius: 16)
        label("\(direction) \(heading)°", box + 3, top - 24, width: 58, size: 11, color: mint, mono: true, centered: true)
        label(clock, box + 58, top - 24, width: 51, size: 11, mono: true, centered: true)
        if let point = status.position, let distance = status.distance, !status.canInteract {
            let r = V3(point - camera.position)
            let z = Meridian.dot(camera.forward, r)
            let focal = h / CGFloat(camera.frameHeight(at: z))
            let side = CGFloat(Meridian.dot(camera.right, r))
            let up = CGFloat(Meridian.dot(camera.up, r))
            let x = z > camera.near ? w * 0.5 + side * focal : (side < 0 ? -w : 2 * w)
            let y = z > camera.near ? h * 0.5 + up * focal + 40 : h * 0.5
            let mx = max(48, min(w - 48, x)), my = max(72, min(h - 118, y))
            let direction = x < mx ? "‹ " : (x > mx ? "› " : "")
            let meters = distance < 1000 ? String(format: "%.0f m", distance.rounded(.up)) : String(format: "%.1f km", distance / 1000)
            context.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.cgColor)
            diamond(mx, my, 9, filled: false)
            diamond(mx, my, 3.7, filled: true)
            context.setShadow(offset: .zero, blur: 0, color: nil)
            panel(CGRect(x: mx - 35, y: my + 15, width: 70, height: 22), radius: 11)
            label(direction + meters, mx - 34, my + 18, width: 68, size: 11, color: gold, mono: true, centered: true)
        }
        if status.canInteract || status.finished {
            let action = status.finished ? "Play again" : status.objective
            let span = min(w - 44, max(184, 68 + CGFloat(action.count) * 7.6))
            let x = (w - span) / 2
            panel(CGRect(x: x, y: 38, width: span, height: 44), radius: 22)
            panel(CGRect(x: x + 11, y: 48, width: 25, height: 24), radius: 6, color: mint)
            label(gamepad ? "X" : (status.finished ? "↵" : "F"), x + 11, 51, width: 25, size: 13, color: ink, centered: true)
            label(action, x + 44, 51, width: span - 60, size: 13, centered: true)
        }
    }
}
#endif
