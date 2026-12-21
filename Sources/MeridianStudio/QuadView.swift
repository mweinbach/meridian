#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI

/// One of the four view panes in Studio's 2x2 Quad-View layout.
enum QuadViewPane: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case top
    case front
    case right
    case perspective

    var id: String { rawValue }

    var title: String {
        switch self {
        case .top: "Top Ortho"
        case .front: "Front Ortho"
        case .right: "Right Ortho"
        case .perspective: "Perspective"
        }
    }

    var isOrthographic: Bool { self != .perspective }
}

/// Session-only framing state shared by the three orthographic Quad-View panes.
struct QuadViewState: Equatable, Sendable {
    static let distanceRange: ClosedRange<Double> = 0.5...5000.0
    var pivot: D3 = .zero
    var distance: Double = 14.0

    mutating func zoom(by factor: Double) {
        guard factor.isFinite, factor > 0 else { return }
        distance = min(Self.distanceRange.upperBound, max(Self.distanceRange.lowerBound, distance * factor))
    }
}

/// Pure 2x2 layout geometry for Quad-View (top-left origin matching `StageView.isFlipped`).
///
/// Layout matches standard 3D editors:
/// - Top-left: `top`
/// - Top-right: `perspective`
/// - Bottom-left: `front`
/// - Bottom-right: `right`
enum QuadViewLayout {
    static func rects(in size: CGSize) -> [QuadViewPane: CGRect] {
        guard size.width > 0, size.height > 0 else { return [:] }
        let leftW = floor(size.width * 0.5)
        let rightW = size.width - leftW
        let topH = floor(size.height * 0.5)
        let bottomH = size.height - topH
        return [
            .top: CGRect(x: 0, y: 0, width: leftW, height: topH),
            .perspective: CGRect(x: leftW, y: 0, width: rightW, height: topH),
            .front: CGRect(x: 0, y: topH, width: leftW, height: bottomH),
            .right: CGRect(x: leftW, y: topH, width: rightW, height: bottomH),
        ]
    }

    static func pane(at point: CGPoint, in size: CGSize) -> QuadViewPane? {
        guard size.width > 0, size.height > 0,
              point.x >= 0, point.y >= 0, point.x <= size.width, point.y <= size.height else { return nil }
        let layout = rects(in: size)
        for candidate in QuadViewPane.allCases {
            if let rect = layout[candidate], rect.contains(point) {
                return candidate
            }
        }
        // Handle exact right/bottom edge points deterministically.
        let rightSide = point.x >= floor(size.width * 0.5)
        let bottomSide = point.y >= floor(size.height * 0.5)
        switch (rightSide, bottomSide) {
        case (false, false): return .top
        case (true, false): return .perspective
        case (false, true): return .front
        case (true, true): return .right
        }
    }

    static func localUV(for point: CGPoint, in rect: CGRect) -> V2 {
        guard rect.width > 0, rect.height > 0 else { return V2(0.5, 0.5) }
        let u = min(1, max(0, Float((point.x - rect.minX) / rect.width)))
        let v = min(1, max(0, Float((point.y - rect.minY) / rect.height)))
        return V2(u, v)
    }
}

/// Pure camera builder for Quad-View panes.
///
/// `Meridian.Camera` does not currently carry a native orthographic projection matrix,
/// so the `top`, `front`, and `right` panes use a narrow-FOV telecentric fallback
/// (`orthographicFOV = 0.02` rad, ~1.15 deg) centered on `pivot` with tightened clip
/// planes around the standoff distance to preserve depth precision.
enum QuadViewCamera {
    static let orthographicFOV: Float = 0.02
    /// Slight pitch offset from exact `-pi/2` so `cos(pitch)` remains strictly positive.
    static let topPitch: Float = -(.pi / 2) + 1e-4

    static func camera(for pane: QuadViewPane, around pivot: D3, distance: Double,
                       aspect: Float, perspective: Camera? = nil) -> Camera {
        let clampedDist = min(QuadViewState.distanceRange.upperBound,
                              max(QuadViewState.distanceRange.lowerBound, distance.isFinite ? distance : 14.0))
        if pane == .perspective {
            if let perspective, perspective.isValid { return perspective }
            var fallback = Camera(position: pivot + D3(clampedDist * 0.65, clampedDist * 0.45, clampedDist * 0.8),
                                  yaw: 0, pitch: 0)
            fallback = CameraGuides.aiming(fallback, at: pivot)
            return fallback
        }

        let yaw: Float
        let pitch: Float
        switch pane {
        case .top:
            yaw = 0
            pitch = topPitch
        case .front:
            yaw = 0
            pitch = 0
        case .right:
            yaw = -(.pi / 2)
            pitch = 0
        case .perspective:
            yaw = 0
            pitch = 0
        }

        let halfHeight = max(0.25, clampedDist * 0.5)
        let _ = aspect // Vertical framing is matched across panes; renderer applies aspect horizontally.
        let standoff = halfHeight / Double(tanf(orthographicFOV * 0.5))
        let halfSpan = max(clampedDist * 8.0, 400.0)
        let near = Float(max(0.1, min(standoff * 0.25, standoff - halfSpan)))
        let far = Float(min(1e8, max(Double(near) + 10.0, standoff + halfSpan)))

        var cam = Camera(position: pivot, yaw: yaw, pitch: pitch,
                         fovY: orthographicFOV, near: near, far: far)
        cam.position = pivot - D3(cam.forward) * standoff
        return cam
    }

    /// World-space pan translation for dragging an orthographic pane by `delta` points.
    static func panOffset(for pane: QuadViewPane, delta: V2, paneHeight: CGFloat, distance: Double) -> D3 {
        guard pane.isOrthographic, paneHeight > 0 else { return .zero }
        let cam = camera(for: pane, around: .zero, distance: distance, aspect: 1)
        let worldPerPoint = max(0.25, distance) / Double(paneHeight)
        return (D3(cam.right) * Double(-delta.x) + D3(cam.up) * Double(delta.y)) * worldPerPoint
    }
}

extension Editor {
    /// Toggle Quad-View on or off, seeding the orthographic pivot from the selection or camera.
    func toggleQuadView() {
        guard !playing else { return }
        quadView.toggle()
        if quadView {
            syncQuadViewPivot()
        }
    }

    func syncQuadViewPivot() {
        let cam = game.camera
        if let target = transformPivot ?? worldPosition {
            quadViewState.pivot = target
            let offset = target - cam.position
            let dist = (offset.x * offset.x + offset.y * offset.y + offset.z * offset.z).squareRoot()
            if dist.isFinite, dist > 0.5 {
                let halfH = dist * Double(tanf(cam.fovY * 0.5))
                quadViewState.distance = min(QuadViewState.distanceRange.upperBound,
                                             max(QuadViewState.distanceRange.lowerBound, halfH * 2.0))
            }
        } else {
            quadViewState.pivot = cam.position + D3(cam.forward) * 10.0
            quadViewState.distance = 14.0
        }
    }

    func quadViewCamera(for pane: QuadViewPane, aspect: Float) -> Camera {
        QuadViewCamera.camera(
            for: pane,
            around: quadViewState.pivot,
            distance: quadViewState.distance,
            aspect: aspect,
            perspective: pane == .perspective ? game.camera : nil
        )
    }
}

/// Overlay view that composites the four rendered Quad-View images without allocating
/// extra `MTKView` swapchains or leaking GPU resources when disabled.
@MainActor final class QuadViewOverlay: NSView {
    private var images: [QuadViewPane: CGImage] = [:]
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
    }
    required init?(coder: NSCoder) { nil }

    func update(_ rendered: [QuadViewPane: CGImage]) {
        images = rendered
        isHidden = rendered.isEmpty
        needsDisplay = true
    }

    func clear() {
        guard !images.isEmpty || !isHidden else { return }
        images.removeAll(keepingCapacity: false)
        isHidden = true
        needsDisplay = false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !images.isEmpty, let cg = NSGraphicsContext.current?.cgContext else { return }
        NSColor(srgbRed: 0.081, green: 0.09, blue: 0.11, alpha: 1).setFill()
        dirtyRect.fill()
        let rects = QuadViewLayout.rects(in: bounds.size)
        for pane in QuadViewPane.allCases {
            guard let rect = rects[pane], let image = images[pane] else { continue }
            cg.saveGState()
            cg.translateBy(x: rect.minX, y: rect.maxY)
            cg.scaleBy(x: 1, y: -1)
            cg.draw(image, in: CGRect(origin: .zero, size: rect.size))
            cg.restoreGState()
        }
    }

    func drawInto(_ cg: CGContext, in targetRect: CGRect, images sourceImages: [QuadViewPane: CGImage]) {
        let rects = QuadViewLayout.rects(in: targetRect.size)
        for pane in QuadViewPane.allCases {
            guard let rect = rects[pane], let image = sourceImages[pane] else { continue }
            // `cg` here is in standard bottom-up CG coordinates after `targetRect` placement.
            let dst = CGRect(x: targetRect.minX + rect.minX,
                             y: targetRect.maxY - rect.maxY,
                             width: rect.width,
                             height: rect.height)
            cg.draw(image, in: dst)
        }
    }

    var currentImages: [QuadViewPane: CGImage] { images }

    /// Draw crisp 2x2 hairline dividers, active-pane accent border, and compact top-left pane labels.
    /// Assumes a flipped top-left-origin `NSGraphicsContext`.
    static func drawChrome(in size: CGSize, active: QuadViewPane) {
        let rects = QuadViewLayout.rects(in: size)
        guard !rects.isEmpty else { return }

        let leftW = floor(size.width * 0.5)
        let topH = floor(size.height * 0.5)
        let divider = NSBezierPath()
        divider.move(to: CGPoint(x: leftW, y: 0))
        divider.line(to: CGPoint(x: leftW, y: size.height))
        divider.move(to: CGPoint(x: 0, y: topH))
        divider.line(to: CGPoint(x: size.width, y: topH))
        divider.lineWidth = 1.0
        NSColor.white.withAlphaComponent(0.22).setStroke()
        divider.stroke()

        let mint = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1)
        if let activeRect = rects[active] {
            let border = NSBezierPath(rect: activeRect.insetBy(dx: 0.75, dy: 0.75))
            border.lineWidth = 1.5
            mint.withAlphaComponent(0.85).setStroke()
            border.stroke()
        }

        let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        for pane in QuadViewPane.allCases {
            guard let rect = rects[pane], rect.width > 40, rect.height > 24 else { continue }
            let isActive = pane == active
            let textColor = isActive ? mint : NSColor(srgbRed: 0.88, green: 0.90, blue: 0.93, alpha: 0.92)
            let attr = NSAttributedString(string: pane.title, attributes: [
                .font: font,
                .foregroundColor: textColor,
            ])
            let textSize = attr.size()
            let pill = CGRect(x: rect.minX + 8, y: rect.minY + 8,
                              width: ceil(textSize.width) + 12, height: ceil(textSize.height) + 6)
            NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: isActive ? 0.86 : 0.72).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
            let outline = NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4)
            outline.lineWidth = 0.75
            (isActive ? mint.withAlphaComponent(0.65) : NSColor.white.withAlphaComponent(0.16)).setStroke()
            outline.stroke()
            attr.draw(at: CGPoint(x: pill.minX + 6, y: pill.minY + 3))
        }
    }
}
#endif
