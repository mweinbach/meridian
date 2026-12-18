#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI

extension SculptReference.Side {
    /// Matching engine `InspectionSide` so Studio Compare and `sculptCompare` frame the exact same view.
    var inspectionSide: InspectionSide {
        switch self {
        case .front: .front
        case .side: .right
        case .top: .top
        }
    }
}

/// Settings for silhouette comparison against a reference picture, matching `sculptCompare`.
struct SculptCompareDraft: Equatable {
    var fit = true
    var tolerance: Float = 0.12
    var size = 384
    var gaps = 6
    var background: V3?
}

/// Latest outline comparison displayed over the viewport.
struct SculptComparisonOverlay {
    let side: SculptReference.Side
    let view: InspectionView
    let comparison: SilhouetteComparison
    let missingShare: Float
    let extraShare: Float
    let image: CGImage?
    let sculptKey: String
}

extension Editor {
    /// Reference side whose normal best aligns with the current camera, or the first reference if none is within 30 degrees.
    var activeReferenceSide: SculptReference.Side? {
        guard let mode = sculptMode, !mode.references.isEmpty else { return nil }
        let toward = -sculptObjectDirection(D3(game.camera.forward))
        let aligned = mode.references.map { ($0.side, dot(toward, $0.side.normal)) }.max { $0.1 < $1.1 }
        if let aligned, aligned.1 > 0.866 { return aligned.0 }
        return mode.references.first?.side
    }

    /// Decode a reference picture as `Texture2D` without sRGB conversion (matching `sculptCompare` for PNG/PPM/EXR).
    func loadReferenceTexture(_ path: String) throws -> Texture2D {
        if let texture = game.texture(path) { return texture }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) }
        catch { throw StudioError.message("No picture at \(path)") }
        if let texture = try? Texture2D(data: data, sRGB: false) { return texture }
        guard let cg = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw StudioError.message("\(path) could not be read as a picture")
        }
        let w = cg.width, h = cg.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw StudioError.message("Could not decode \(path)")
        }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var pixels = [V4]()
        pixels.reserveCapacity(w * h)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let a = Float(bytes[i + 3]) / 255
            let inv = a > 0 ? 1 / a : 0
            pixels.append(V4(Float(bytes[i]) / 255 * inv, Float(bytes[i + 1]) / 255 * inv, Float(bytes[i + 2]) / 255 * inv, a))
        }
        return try Texture2D(width: w, height: h, pixels: pixels)
    }

    /// Run `Sculpt.compare` against the reference picture for `side` (default `activeReferenceSide`)
    /// and show the resulting outline mismatch and gap arrows over the viewport.
    func compareSculpt(side requested: SculptReference.Side? = nil) {
        guard let mode = sculptMode, let bench = sculptBench, let sculpt = game.sculpt(mode.name) else { return }
        guard let side = requested ?? activeReferenceSide,
              let reference = mode.references.first(where: { $0.side == side }) else {
            report(StudioError.message("Add a reference picture before comparing"))
            return
        }
        let draft = mode.compare
        do {
            guard (64...1024).contains(draft.size) else { throw StudioError.message("size must be 64...1024 pixels") }
            let picture = try loadReferenceTexture(reference.path)
            let inspection = try sculpt.sideView(side.inspectionSide, size: draft.size)
            let result = try Sculpt.compare(sculpt: sculpt, to: picture, in: inspection, background: draft.background,
                                            tolerance: draft.tolerance, fit: draft.fit, most: draft.gaps)
            let overlay = SculptComparisonOverlay(
                side: side, view: inspection, comparison: result.comparison,
                missingShare: Float(result.comparison.missing) / Float(max(1, result.referenceCount)),
                extraShare: Float(result.comparison.extra) / Float(max(1, result.sculptCount)),
                image: Self.comparisonOverlayImage(result.comparison),
                sculptKey: sculpt.key
            )
            bench.comparison = overlay
            objectWillChange.send()
            invalidate()
        } catch { report(error) }
    }

    func clearSculptComparison() {
        sculptBench?.comparison = nil
        objectWillChange.send()
        invalidate()
    }

    /// Align the viewport camera with the framed comparison view for `side`.
    func lookFromSculptSide(_ side: SculptReference.Side) {
        guard let mode = sculptMode, let sculpt = game.sculpt(mode.name) else { return }
        guard let inspection = sculptBench?.comparison?.side == side ? sculptBench?.comparison?.view
            : (try? sculpt.sideView(side.inspectionSide, size: mode.compare.size)) else { return }
        let eye = sculptWorldPoint(inspection.eye), target = sculptWorldPoint(inspection.target)
        let toward = normalized(V3(eye - target))
        let pitch = max(-.pi / 2 + 1e-4, min(.pi / 2 - 1e-4, asinf(max(-1, min(1, -toward.y)))))
        let near = min(game.camera.near, max(0.001, inspection.size * 0.01))
        let camera = Camera(position: eye, yaw: atan2f(-toward.x, toward.z), pitch: pitch, fovY: inspection.camera.fovY, near: near)
        navigate(camera)
    }

    /// Transparent RGBA image highlighting where the two silhouettes part and their edges.
    private static func comparisonOverlayImage(_ comparison: SilhouetteComparison) -> CGImage? {
        let a = comparison.sculpt, b = comparison.reference, w = a.width, h = a.height
        func edge(_ s: Silhouette, _ x: Int, _ y: Int) -> Bool {
            guard s.covered[y * w + x] else { return false }
            return x == 0 || y == 0 || x == w - 1 || y == h - 1 || !s.covered[y * w + x - 1] || !s.covered[y * w + x + 1]
                || !s.covered[(y - 1) * w + x] || !s.covered[(y + 1) * w + x]
        }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        func put(_ i: Int, _ r: UInt8, _ g: UInt8, _ bl: UInt8, _ al: UInt8) {
            let at = i * 4
            rgba[at] = r; rgba[at + 1] = g; rgba[at + 2] = bl; rgba[at + 3] = al
        }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x, mine = a.covered[i], theirs = b.covered[i]
                if theirs && !mine { put(i, 48, 225, 110, 96) }
                else if mine && !theirs { put(i, 255, 88, 74, 96) }
                if edge(a, x, y) { put(i, 235, 240, 245, 200) }
                if edge(b, x, y) { put(i, 72, 255, 132, 240) }
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Draw the comparison mismatch mask (when facing that side) and numbered gap move arrows.
    func drawSculptComparison(_ mode: SculptMode, view: ViewRays, context: CGContext) {
        guard let overlay = sculptBench?.comparison, !playing else { return }
        let iv = overlay.view, normal = iv.camera.forward
        func planePoint(_ uv: V2) -> V3 {
            let ray = iv.ray(through: uv), denom = dot(ray.direction, normal)
            guard abs(denom) > 1e-6 else { return iv.target }
            return ray.origin + ray.direction * (dot(iv.target - ray.origin, normal) / denom)
        }
        let toward = -sculptObjectDirection(D3(view.camera.forward))
        if dot(toward, overlay.side.normal) > 0.7, let image = overlay.image,
           let origin = view.project(sculptWorldPoint(planePoint(V2(0, 1)))),
           let across = view.project(sculptWorldPoint(planePoint(V2(1, 1)))),
           let upward = view.project(sculptWorldPoint(planePoint(V2(0, 0)))) {
            let x = across - origin, y = upward - origin
            context.saveGState()
            context.concatenate(CGAffineTransform(a: CGFloat(x.x), b: CGFloat(x.y), c: CGFloat(y.x), d: CGFloat(y.y),
                                                  tx: CGFloat(origin.x), ty: CGFloat(origin.y)))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            context.restoreGState()
        }
        let outColor = NSColor(srgbRed: 0.3, green: 0.96, blue: 0.52, alpha: 1)
        let inColor = NSColor(srgbRed: 1, green: 0.44, blue: 0.38, alpha: 1)
        var placed: [CGRect] = []
        for (index, gap) in overlay.comparison.gaps.enumerated() {
            let start3 = gap.point ?? planePoint(gap.from)
            let end3 = start3 + gap.move
            guard let a = view.project(sculptWorldPoint(start3)), let b = view.project(sculptWorldPoint(end3)) else { continue }
            let color = gap.outward ? outColor : inColor
            let p = CGPoint(x: CGFloat(a.x), y: CGFloat(a.y)), q = CGPoint(x: CGFloat(b.x), y: CGFloat(b.y))
            let arrow = NSBezierPath()
            arrow.move(to: p); arrow.line(to: q)
            let delta = b - a, len = screenLength(delta)
            if len >= 6 {
                let dir = delta / len, wing = V2(-dir.y, dir.x) * 4.5
                let tip1 = b - dir * 8 + wing, tip2 = b - dir * 8 - wing
                arrow.move(to: CGPoint(x: CGFloat(tip1.x), y: CGFloat(tip1.y)))
                arrow.line(to: q)
                arrow.line(to: CGPoint(x: CGFloat(tip2.x), y: CGFloat(tip2.y)))
            }
            sculptStrokePath(arrow, color, 2)
            sculptStrokePath(NSBezierPath(ovalIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), color, 1.5)
            let sign = gap.outward ? "+" : "-"
            let text = String(format: "%d · %@%.3g m", index + 1, sign, gap.distance)
            let badge = sculptBadgeSize(text)
            let preferLeft = delta.x < -4
            var at = CGPoint(x: preferLeft ? q.x - badge.width - 2 : q.x + 8, y: q.y - badge.height * 0.5)
            at.x = max(8, min(CGFloat(view.size.x) - badge.width - 8, at.x))
            var rect = CGRect(x: at.x - 4, y: at.y - 2, width: badge.width, height: badge.height)
            for _ in 0..<12 where placed.contains(where: { $0.intersects(rect.insetBy(dx: -2, dy: -2)) }) {
                at.y += badge.height + 3
                rect.origin.y = at.y - 2
            }
            placed.append(rect)
            sculptDrawBadge(text, at: at, color: color)
        }
    }
}

/// Compare settings and results shown inside the Reference pictures panel.
struct SculptCompareSection: View {
    @ObservedObject var editor: Editor
    let mode: SculptMode

    var body: some View {
        let draft = mode.compare
        if !mode.references.isEmpty {
            Divider().padding(.vertical, 3)
            sculptToggle("Fit height to sculpt", draft.fit, hint: "Scale and center the reference outline to match the sculpt") { on in
                editor.changeSculptMode(store: false) { $0.compare.fit = on }
            }
            sculptSlider("Tolerance", draft.tolerance, 0...1) { v in
                editor.changeSculptMode(store: false) { $0.compare.tolerance = v }
            }
            Stepper("Size \(draft.size) px", value: Binding(get: { draft.size }, set: { n in
                editor.changeSculptMode(store: false) { $0.compare.size = n }
            }), in: 64...1024, step: 64).controlSize(.small)
            Stepper("Gaps \(draft.gaps)", value: Binding(get: { draft.gaps }, set: { n in
                editor.changeSculptMode(store: false) { $0.compare.gaps = n }
            }), in: 0...32).controlSize(.small)
            HStack(spacing: 5) {
                Button("Compare current") { editor.compareSculpt() }.controlSize(.small)
                if editor.sculptBench?.comparison != nil {
                    Button("Clear") { editor.clearSculptComparison() }.controlSize(.small)
                }
            }
            if let overlay = editor.sculptBench?.comparison {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "%@ · overlap %.1f%% · missing %.1f%% · extra %.1f%%",
                                overlay.side.title, overlay.comparison.overlap * 100,
                                overlay.missingShare * 100, overlay.extraShare * 100))
                        .font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(Ink.text)
                    if editor.game.sculpt(mode.name)?.key != overlay.sculptKey {
                        sculptNote("Sculpt changed since this comparison; click Compare to refresh.")
                    }
                    ForEach(Array(overlay.comparison.gaps.prefix(8).enumerated()), id: \.offset) { i, gap in
                        Text(String(format: "%d. %@ %.4g m (%d px)", i + 1, gap.outward ? "out" : "in", gap.distance, gap.area))
                            .font(.system(size: 10)).monospacedDigit().foregroundStyle(gap.outward ? Ink.mint : Ink.axes[0])
                    }
                }.padding(.top, 2)
            }
        }
    }
}
#endif
