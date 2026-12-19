#if os(macOS)
import AppKit
import CoreGraphics
import Meridian
import SwiftUI

/// SwiftUI wrapper hosting the high-frame-rate CoreGraphics node canvas.
struct TextureGraphCanvas: NSViewRepresentable {
    @ObservedObject var state: TextureGraphEditorState
    let revision: Int

    func makeNSView(context: Context) -> TextureGraphCanvasView {
        TextureGraphCanvasView(state: state)
    }

    func updateNSView(_ view: TextureGraphCanvasView, context: Context) {
        view.state = state
        view.needsDisplay = true
    }
}

/// Interactive 2D node graph canvas supporting pan, pointer-centered zoom, node drag,
/// Bézier wire routing/detaching, marquee selection, inline renaming and hotkeys.
final class TextureGraphCanvasView: NSView, NSTextFieldDelegate {
    private enum SocketRef: Equatable {
        case output(node: String)
        case input(node: String, port: String)
    }

    private enum DragMode {
        case pan(startScreen: CGPoint, startPan: CGPoint)
        case nodes(startGraph: CGPoint, origins: [String: CGPoint])
        case wire(anchor: SocketRef, currentGraph: CGPoint, hoveredTarget: SocketRef?)
        case marquee(startGraph: CGPoint, currentGraph: CGPoint, extend: Bool, baseSelection: Set<String>)
    }

    var state: TextureGraphEditorState
    private var drag: DragMode?
    private var hoveredSocket: SocketRef?
    private var hoveredWire: TextureGraphWire?
    private var hoveredNode: String?
    private var spaceHeld = false
    private var lastPointerGraph: CGPoint?
    private var lastKnownSize: CGSize = .zero
    private var renameField: NSTextField?
    private var renameTarget: String?

    init(state: TextureGraphEditorState) {
        self.state = state
        super.init(frame: .zero)
        let options: NSTrackingArea.Options = [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited]
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        guard bounds.width > 20, bounds.height > 20 else { return }
        if lastKnownSize != bounds.size {
            lastKnownSize = bounds.size
            let size = bounds.size
            let shouldFit = state.needsFit
            state.lastCanvasSize = size
            if shouldFit {
                Task { @MainActor [weak self] in
                    guard let self, self.state.needsFit, self.bounds.width > 20 else { return }
                    self.state.fitView(in: self.bounds.size)
                }
            }
        }
    }

    /// Returns the active (pan, zoom), computing a fitted transform immediately on the first
    /// paint if `needsFit` has not yet been committed (so offscreen captures frame cleanly).
    private func activeTransform() -> (pan: CGPoint, zoom: CGFloat) {
        if state.needsFit, bounds.width > 20, bounds.height > 20 {
            let content = TextureGraphLayout.bounds(of: state.positions, graph: state.graph, showThumbnails: state.showThumbnails)
            let pad: CGFloat = 44
            let usableW = max(1, bounds.width - pad * 2)
            let usableH = max(1, bounds.height - pad * 2)
            let scale = min(max(min(usableW / max(1, content.width), usableH / max(1, content.height)),
                                TextureGraphEditorState.minZoom), 1.35)
            let pan = CGPoint(x: bounds.width * 0.5 - content.midX * scale,
                              y: bounds.height * 0.5 - content.midY * scale)
            return (pan, scale)
        }
        return (state.pan, state.zoom)
    }

    private func toGraph(_ screen: CGPoint) -> CGPoint {
        let (pan, zoom) = activeTransform()
        return CGPoint(x: (screen.x - pan.x) / zoom, y: (screen.y - pan.y) / zoom)
    }

    private func toScreen(_ graph: CGPoint) -> CGPoint {
        let (pan, zoom) = activeTransform()
        return CGPoint(x: graph.x * zoom + pan.x, y: graph.y * zoom + pan.y)
    }

    private func commitFittedTransformIfNeeded() {
        guard state.needsFit, bounds.width > 20, bounds.height > 20 else { return }
        state.fitView(in: bounds.size)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let (pan, zoom) = activeTransform()

        // Background
        context.setFillColor(NSColor(srgbRed: 0.072, green: 0.080, blue: 0.098, alpha: 1).cgColor)
        context.fill(bounds)

        drawGrid(in: context, pan: pan, zoom: zoom)

        context.saveGState()
        context.translateBy(x: pan.x, y: pan.y)
        context.scaleBy(x: zoom, y: zoom)

        let wires = state.wires
        for wire in wires {
            let isSelected = state.selectedWire == wire
            let isHovered = hoveredWire == wire
            drawWire(wire, selected: isSelected, hovered: isHovered, in: context)
        }

        if case .wire(let anchor, let current, let target) = drag {
            drawDraftWire(anchor: anchor, current: current, target: target, in: context)
        }

        // Draw unselected nodes first, then selected nodes on top.
        let allIDs = state.graph.nodes.keys.sorted() + [TextureGraphLayout.outputNodeID]
        let unselected = allIDs.filter { !state.selection.contains($0) }
        let selected = allIDs.filter { state.selection.contains($0) }
        for id in unselected { drawNode(id, in: context) }
        for id in selected { drawNode(id, in: context) }

        if case .marquee(let start, let current, _, _) = drag {
            let rect = CGRect(x: min(start.x, current.x), y: min(start.y, current.y),
                              width: abs(current.x - start.x), height: abs(current.y - start.y))
            context.setFillColor(NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 0.09).cgColor)
            context.fill(rect)
            context.setStrokeColor(NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 0.75).cgColor)
            context.setLineWidth(1.2 / zoom)
            context.setLineDash(phase: 0, lengths: [5 / zoom, 3 / zoom])
            context.stroke(rect)
            context.setLineDash(phase: 0, lengths: [])
        }

        context.restoreGState()
    }

    private func drawGrid(in context: CGContext, pan: CGPoint, zoom: CGFloat) {
        let minorStep: CGFloat = 24 * zoom
        let majorStep: CGFloat = 120 * zoom
        if majorStep >= 24 {
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.038).cgColor)
            context.setLineWidth(1)
            let startX = pan.x.truncatingRemainder(dividingBy: majorStep)
            let startY = pan.y.truncatingRemainder(dividingBy: majorStep)
            var x = startX < 0 ? startX + majorStep : startX
            while x <= bounds.width {
                context.move(to: CGPoint(x: x + 0.5, y: 0))
                context.addLine(to: CGPoint(x: x + 0.5, y: bounds.height))
                x += majorStep
            }
            var y = startY < 0 ? startY + majorStep : startY
            while y <= bounds.height {
                context.move(to: CGPoint(x: 0, y: y + 0.5))
                context.addLine(to: CGPoint(x: bounds.width, y: y + 0.5))
                y += majorStep
            }
            context.strokePath()
        }
        if minorStep >= 10 {
            let alpha = min(0.11, max(0.03, (minorStep - 10) / 140))
            context.setFillColor(NSColor.white.withAlphaComponent(alpha).cgColor)
            let startX = pan.x.truncatingRemainder(dividingBy: minorStep)
            let startY = pan.y.truncatingRemainder(dividingBy: minorStep)
            var y = startY < 0 ? startY + minorStep : startY
            while y <= bounds.height {
                var x = startX < 0 ? startX + minorStep : startX
                while x <= bounds.width {
                    context.fill(CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                    x += minorStep
                }
                y += minorStep
            }
        }
    }

    private func bezierPath(from start: CGPoint, to end: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.move(to: start)
        let dx: CGFloat
        if end.x >= start.x {
            dx = max(46, min(180, (end.x - start.x) * 0.52))
        } else {
            dx = max(72, min(220, (start.x - end.x) * 0.38 + 52))
        }
        path.addCurve(to: end, control1: CGPoint(x: start.x + dx, y: start.y), control2: CGPoint(x: end.x - dx, y: end.y))
        return path
    }

    private func drawWire(_ wire: TextureGraphWire, selected: Bool, hovered: Bool, in context: CGContext) {
        guard let srcOrigin = state.positions[wire.source],
              let dstOrigin = state.positions[wire.target],
              let start = TextureGraphNodeMetrics.outputSocketPoint(for: wire.source, origin: srcOrigin),
              let end = TextureGraphNodeMetrics.inputSocketPoint(for: wire.target, port: wire.port, origin: dstOrigin, graph: state.graph)
        else { return }
        let kind = state.graph.nodes[wire.source]?.kind ?? ""
        let tone: TextureWireTone
        if wire.target == TextureGraphLayout.outputNodeID {
            tone = TextureGraphCatalog.wireTone(forGraphOutput: wire.port)
        } else {
            tone = TextureGraphCatalog.wireTone(forOutput: kind, isColour: state.nodeIsColour[wire.source])
        }
        let path = bezierPath(from: start, to: end)

        // Subtle dark casing so wires stay legible over grid and crossings.
        context.saveGState()
        context.addPath(path)
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        context.setLineWidth(selected ? 6.0 : hovered ? 5.2 : 4.2)
        context.setLineCap(.round)
        context.strokePath()

        context.addPath(path)
        if selected {
            context.setStrokeColor(NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1).cgColor)
            context.setLineWidth(3.4)
        } else if hovered {
            context.setStrokeColor(tone.nsColor.blended(withFraction: 0.35, of: .white)?.cgColor ?? tone.nsColor.cgColor)
            context.setLineWidth(3.0)
        } else {
            context.setStrokeColor(tone.nsColor.withAlphaComponent(0.88).cgColor)
            context.setLineWidth(2.2)
        }
        context.setLineCap(.round)
        context.strokePath()
        context.restoreGState()
    }

    private func drawDraftWire(anchor: SocketRef, current: CGPoint, target: SocketRef?, in context: CGContext) {
        guard let anchorPoint = socketPoint(anchor) else { return }
        let endPoint = target.flatMap(socketPoint) ?? current
        let (start, end): (CGPoint, CGPoint) = switch anchor {
        case .output: (anchorPoint, endPoint)
        case .input: (endPoint, anchorPoint)
        }
        let path = bezierPath(from: start, to: end)
        var strokeColor = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 0.95)
        if let target {
            let valid: Bool = switch (anchor, target) {
            case (.output(let s), .input(let t, let p)):
                state.canConnect(from: s, toNode: t, port: p) == nil
            case (.input(let t, let p), .output(let s)):
                state.canConnect(from: s, toNode: t, port: p) == nil
            default: false
            }
            if !valid { strokeColor = NSColor(srgbRed: 0.95, green: 0.35, blue: 0.35, alpha: 0.95) }
        }
        context.saveGState()
        context.addPath(path)
        context.setStrokeColor(strokeColor.cgColor)
        context.setLineWidth(2.6)
        context.setLineDash(phase: 0, lengths: [6, 4])
        context.setLineCap(.round)
        context.strokePath()
        context.restoreGState()
    }

    private func drawNode(_ id: String, in context: CGContext) {
        let isOutput = id == TextureGraphLayout.outputNodeID
        let origin = state.positions[id] ?? .zero
        let rect = TextureGraphNodeMetrics.rect(for: id, origin: origin, graph: state.graph, showThumbnails: state.showThumbnails)
        let selected = state.selection.contains(id)
        let isUnused = !isOutput && state.unused.contains(id)
        let errorMessage = state.nodeErrors[id]
        let radius = TextureGraphNodeMetrics.cornerRadius
        let cardPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Card fill + soft shadow.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -4), blur: 12,
                          color: NSColor.black.withAlphaComponent(selected ? 0.55 : 0.42).cgColor)
        let bodyFill = selected
            ? NSColor(srgbRed: 0.145, green: 0.162, blue: 0.194, alpha: 0.98)
            : NSColor(srgbRed: 0.118, green: 0.130, blue: 0.155, alpha: 0.96)
        context.addPath(cardPath)
        context.setFillColor(bodyFill.cgColor)
        context.fillPath()
        context.restoreGState()

        // Header strip clipped to card rounded rect.
        let headerRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: TextureGraphNodeMetrics.headerHeight)
        let accent: NSColor
        let kindLabel: String
        if isOutput {
            accent = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1)
            kindLabel = "material"
        } else {
            let kind = state.graph.nodes[id]?.kind ?? "?"
            let entry = TextureGraphCatalog.entry(for: kind)
            accent = entry?.category.nsColor ?? NSColor(srgbRed: 0.55, green: 0.58, blue: 0.65, alpha: 1)
            kindLabel = entry?.spec.kind ?? kind
        }
        context.saveGState()
        context.addPath(cardPath)
        context.clip()
        context.setFillColor(accent.withAlphaComponent(isOutput ? 0.24 : 0.22).cgColor)
        context.fill(headerRect)
        // Crisp 2.5pt colored top accent bar.
        context.setFillColor(accent.withAlphaComponent(isUnused ? 0.55 : 0.92).cgColor)
        context.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 2.5))
        // Subtle separator under header.
        context.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        context.fill(CGRect(x: rect.minX, y: headerRect.maxY - 0.5, width: rect.width, height: 0.5))
        context.restoreGState()

        // Header title + right-aligned kind tag.
        let title = isOutput ? "Output" : id
        let kindParagraph = NSMutableParagraphStyle()
        kindParagraph.alignment = .right
        kindParagraph.lineBreakMode = .byTruncatingTail
        let kindAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.0, weight: .medium),
            .foregroundColor: NSColor(srgbRed: 0.72, green: 0.76, blue: 0.82, alpha: 0.72),
            .paragraphStyle: kindParagraph,
        ]
        let kindWidth: CGFloat = errorMessage != nil ? 44 : 52
        let kindRect = CGRect(x: rect.maxX - kindWidth - (isOutput ? 9 : 13), y: headerRect.minY + 9, width: kindWidth, height: 13)
        if renameTarget != id {
            (kindLabel as NSString).draw(in: kindRect, withAttributes: kindAttrs)
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.lineBreakMode = .byTruncatingMiddle
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: isUnused ? 0.72 : 1),
                .paragraphStyle: titleParagraph,
            ]
            let titleRect = CGRect(x: rect.minX + 10, y: headerRect.minY + 7.5,
                                   width: max(40, kindRect.minX - rect.minX - 14), height: 15)
            (title as NSString).draw(in: titleRect, withAttributes: titleAttrs)
        }

        // Error indicator dot in header if node has a validation error.
        if errorMessage != nil {
            let dot = CGRect(x: rect.maxX - (isOutput ? 10 : 14), y: headerRect.minY + 6, width: 6, height: 6)
            context.setFillColor(NSColor(srgbRed: 0.96, green: 0.34, blue: 0.34, alpha: 1).cgColor)
            context.fillEllipse(in: dot)
        }

        // Input ports & labels.
        let ports = TextureGraphNodeMetrics.inputPorts(for: id, graph: state.graph)
        if isOutput {
            let divY = TextureGraphNodeMetrics.outputDividerY(origin: origin)
            context.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
            context.fill(CGRect(x: rect.minX + 10, y: divY, width: rect.width - 20, height: 0.5))
        }
        let labelAttrsWired: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor(srgbRed: 0.90, green: 0.92, blue: 0.95, alpha: 1),
        ]
        let labelAttrsIdle: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor(srgbRed: 0.62, green: 0.66, blue: 0.72, alpha: 0.92),
        ]
        let badgeParagraph = NSMutableParagraphStyle()
        badgeParagraph.alignment = .right
        badgeParagraph.lineBreakMode = .byTruncatingTail
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.2, weight: .regular),
            .foregroundColor: NSColor(srgbRed: 0.58, green: 0.63, blue: 0.70, alpha: 0.9),
            .paragraphStyle: badgeParagraph,
        ]

        let entry = isOutput ? nil : TextureGraphCatalog.entry(for: state.graph.nodes[id]?.kind ?? "")
        for port in ports {
            guard let pt = TextureGraphNodeMetrics.inputSocketPoint(for: id, port: port, origin: origin, graph: state.graph) else { continue }
            let rawValue: TextureValue? = isOutput ? state.graph.outputs[port] : state.graph.nodes[id]?.inputs[port]
            let ref = TextureGraphCatalog.referenceName(in: rawValue)
            let isWired = ref != nil
            let isDangling = ref != nil && state.graph.nodes[ref!] == nil
            let labelRect = CGRect(x: rect.minX + 11, y: pt.y - 6.5, width: rect.width - 70, height: 14)
            (port as NSString).draw(in: labelRect, withAttributes: isWired ? labelAttrsWired : labelAttrsIdle)

            if !isWired {
                if let swatch = TextureGraphCatalog.nsColor(from: rawValue) {
                    let swRect = CGRect(x: rect.maxX - 24, y: pt.y - 5, width: 14, height: 10)
                    let swPath = CGPath(roundedRect: swRect, cornerWidth: 2, cornerHeight: 2, transform: nil)
                    context.addPath(swPath)
                    context.setFillColor(swatch.cgColor)
                    context.fillPath()
                    context.addPath(swPath)
                    context.setStrokeColor(NSColor.white.withAlphaComponent(0.25).cgColor)
                    context.setLineWidth(0.75)
                    context.strokePath()
                } else {
                    let badgeText: String?
                    if isOutput {
                        if case .number(let x)? = rawValue { badgeText = TextureGraphCatalog.formatNumber(x) }
                        else { badgeText = nil }
                    } else if let spec = entry?.spec.inputs.first(where: { $0.name == port }) {
                        badgeText = TextureGraphCatalog.compactBadge(for: rawValue, port: spec)
                    } else { badgeText = nil }
                    if let badgeText {
                        let bRect = CGRect(x: rect.maxX - 62, y: pt.y - 5.5, width: 52, height: 12)
                        (badgeText as NSString).draw(in: bRect, withAttributes: badgeAttrs)
                    }
                }
            } else if isOutput, let ref {
                let bRect = CGRect(x: rect.maxX - 74, y: pt.y - 5.5, width: 64, height: 12)
                (ref as NSString).draw(in: bRect, withAttributes: badgeAttrs)
            }

            let tone: TextureWireTone
            if isOutput {
                tone = TextureGraphCatalog.wireTone(forGraphOutput: port)
            } else if let spec = entry?.spec.inputs.first(where: { $0.name == port }) {
                tone = TextureGraphCatalog.wireTone(forInput: spec.kind)
            } else {
                tone = .any
            }
            let socketRef = SocketRef.input(node: id, port: port)
            let highlighted = isSocketHighlighted(socketRef)
            drawSocket(at: pt, color: isDangling ? NSColor.systemRed : tone.nsColor,
                       filled: isWired || (isOutput && rawValue != nil),
                       highlighted: highlighted, in: context)
        }

        // Inline thumbnail for non-output nodes.
        if !isOutput, state.showThumbnails, let thumbRect = TextureGraphNodeMetrics.thumbnailRect(for: id, origin: origin, graph: state.graph) {
            let thumbPath = CGPath(roundedRect: thumbRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            context.saveGState()
            context.addPath(thumbPath)
            context.clip()
            drawCheckerboard(in: thumbRect, cell: 8, context: context)
            if let image = state.thumbnails[id] {
                context.saveGState()
                context.interpolationQuality = .medium
                context.translateBy(x: thumbRect.minX, y: thumbRect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: thumbRect.size))
                context.restoreGState()
            } else {
                context.setFillColor(NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.7).cgColor)
                context.fill(thumbRect)
            }
            context.restoreGState()
            context.addPath(thumbPath)
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
            context.setLineWidth(1)
            context.strokePath()
        }

        // Output socket on header right edge for regular nodes.
        if !isOutput, let outPt = TextureGraphNodeMetrics.outputSocketPoint(for: id, origin: origin) {
            let kind = state.graph.nodes[id]?.kind ?? ""
            let tone = TextureGraphCatalog.wireTone(forOutput: kind, isColour: state.nodeIsColour[id])
            let socketRef = SocketRef.output(node: id)
            drawSocket(at: outPt, color: tone.nsColor, filled: true,
                       highlighted: isSocketHighlighted(socketRef), in: context)
        }

        // Card border (error overrides selection border).
        context.saveGState()
        context.addPath(cardPath)
        if errorMessage != nil {
            context.setStrokeColor(NSColor(srgbRed: 0.96, green: 0.34, blue: 0.34, alpha: 0.96).cgColor)
            context.setLineWidth(2.0)
        } else if selected {
            context.setStrokeColor(NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 0.95).cgColor)
            context.setLineWidth(1.8)
        } else if hoveredNode == id {
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.24).cgColor)
            context.setLineWidth(1.1)
        } else {
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.11).cgColor)
            context.setLineWidth(1.0)
        }
        context.strokePath()
        context.restoreGState()
    }

    private func isSocketHighlighted(_ ref: SocketRef) -> Bool {
        if hoveredSocket == ref { return true }
        if case .wire(_, _, let target) = drag, target == ref { return true }
        return false
    }

    private func drawSocket(at center: CGPoint, color: NSColor, filled: Bool, highlighted: Bool, in context: CGContext) {
        let r = TextureGraphNodeMetrics.socketRadius + (highlighted ? 1.8 : 0)
        let circle = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        context.saveGState()
        if highlighted {
            let halo = circle.insetBy(dx: -3, dy: -3)
            context.setFillColor(color.withAlphaComponent(0.32).cgColor)
            context.fillEllipse(in: halo)
        }
        context.setFillColor((filled ? color : NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)).cgColor)
        context.fillEllipse(in: circle)
        context.setStrokeColor((highlighted ? NSColor.white : color).cgColor)
        context.setLineWidth(highlighted ? 2.0 : 1.6)
        context.strokeEllipse(in: circle)
        context.restoreGState()
    }

    private func drawCheckerboard(in rect: CGRect, cell: CGFloat, context: CGContext) {
        let dark = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1).cgColor
        let light = NSColor(srgbRed: 0.16, green: 0.18, blue: 0.20, alpha: 1).cgColor
        let cols = Int(ceil(rect.width / cell))
        let rows = Int(ceil(rect.height / cell))
        for r in 0..<rows {
            for c in 0..<cols {
                context.setFillColor((r + c).isMultiple(of: 2) ? dark : light)
                context.fill(CGRect(x: rect.minX + CGFloat(c) * cell, y: rect.minY + CGFloat(r) * cell, width: cell, height: cell))
            }
        }
    }

    // MARK: - Hit Testing

    private func socketPoint(_ ref: SocketRef) -> CGPoint? {
        switch ref {
        case .output(let node):
            guard let origin = state.positions[node] else { return nil }
            return TextureGraphNodeMetrics.outputSocketPoint(for: node, origin: origin)
        case .input(let node, let port):
            guard let origin = state.positions[node] else { return nil }
            return TextureGraphNodeMetrics.inputSocketPoint(for: node, port: port, origin: origin, graph: state.graph)
        }
    }

    private func hitSocket(at graphPoint: CGPoint, onlyOppositeOf anchor: SocketRef? = nil) -> SocketRef? {
        let (_, zoom) = activeTransform()
        let maxDist = max(TextureGraphNodeMetrics.socketHitRadius, 11 / zoom)
        var best: (ref: SocketRef, dist: CGFloat)?
        let ids = [TextureGraphLayout.outputNodeID] + state.graph.nodes.keys.sorted()
        for id in ids {
            guard let origin = state.positions[id] else { continue }
            let wantOutput: Bool
            let wantInput: Bool
            switch anchor {
            case nil: wantOutput = true; wantInput = true
            case .output: wantOutput = false; wantInput = true
            case .input: wantOutput = true; wantInput = false
            }
            if wantOutput, id != TextureGraphLayout.outputNodeID,
               let pt = TextureGraphNodeMetrics.outputSocketPoint(for: id, origin: origin) {
                let d = hypot(pt.x - graphPoint.x, pt.y - graphPoint.y)
                if d <= maxDist, best.map({ d < $0.dist }) ?? true {
                    best = (.output(node: id), d)
                }
            }
            if wantInput {
                for port in TextureGraphNodeMetrics.inputPorts(for: id, graph: state.graph) {
                    guard let pt = TextureGraphNodeMetrics.inputSocketPoint(for: id, port: port, origin: origin, graph: state.graph) else { continue }
                    let d = hypot(pt.x - graphPoint.x, pt.y - graphPoint.y)
                    if d <= maxDist, best.map({ d < $0.dist }) ?? true {
                        best = (.input(node: id, port: port), d)
                    }
                }
            }
        }
        return best?.ref
    }

    private func hitNode(at graphPoint: CGPoint) -> String? {
        let allIDs = state.graph.nodes.keys.sorted() + [TextureGraphLayout.outputNodeID]
        // Check selected nodes first (matching top-most draw order).
        let ordered = allIDs.filter { state.selection.contains($0) }.reversed() + allIDs.filter { !state.selection.contains($0) }.reversed()
        for id in ordered {
            let origin = state.positions[id] ?? .zero
            let rect = TextureGraphNodeMetrics.rect(for: id, origin: origin, graph: state.graph, showThumbnails: state.showThumbnails)
            if rect.contains(graphPoint) { return id }
        }
        return nil
    }

    private func hitWire(at graphPoint: CGPoint) -> TextureGraphWire? {
        let (_, zoom) = activeTransform()
        let threshold = max(6, 7 / zoom)
        var best: (wire: TextureGraphWire, dist: CGFloat)?
        for wire in state.wires {
            guard let srcOrigin = state.positions[wire.source],
                  let dstOrigin = state.positions[wire.target],
                  let p0 = TextureGraphNodeMetrics.outputSocketPoint(for: wire.source, origin: srcOrigin),
                  let p3 = TextureGraphNodeMetrics.inputSocketPoint(for: wire.target, port: wire.port, origin: dstOrigin, graph: state.graph)
            else { continue }
            let dx: CGFloat = p3.x >= p0.x ? max(46, min(180, (p3.x - p0.x) * 0.52)) : max(72, min(220, (p0.x - p3.x) * 0.38 + 52))
            let p1 = CGPoint(x: p0.x + dx, y: p0.y)
            let p2 = CGPoint(x: p3.x - dx, y: p3.y)
            let steps = 20
            var prev = p0
            for s in 1...steps {
                let t = CGFloat(s) / CGFloat(steps)
                let mt = 1 - t
                let cur = CGPoint(
                    x: mt * mt * mt * p0.x + 3 * mt * mt * t * p1.x + 3 * mt * t * t * p2.x + t * t * t * p3.x,
                    y: mt * mt * mt * p0.y + 3 * mt * mt * t * p1.y + 3 * mt * t * t * p2.y + t * t * t * p3.y
                )
                let d = distanceToSegment(graphPoint, prev, cur)
                if d <= threshold, best.map({ d < $0.dist }) ?? true {
                    best = (wire, d)
                }
                prev = cur
            }
        }
        return best?.wire
    }

    private func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let abx = b.x - a.x, aby = b.y - a.y
        let len2 = abx * abx + aby * aby
        guard len2 > 1e-6 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * abx + (p.y - a.y) * aby) / len2))
        return hypot(p.x - (a.x + t * abx), p.y - (a.y + t * aby))
    }

    // MARK: - Pointer & Scroll Input

    override func mouseMoved(with event: NSEvent) {
        let screen = convert(event.locationInWindow, from: nil)
        let gp = toGraph(screen)
        lastPointerGraph = gp
        let nextSocket = hitSocket(at: gp)
        let nextNode = nextSocket == nil ? hitNode(at: gp) : nil
        let nextWire = (nextSocket == nil && nextNode == nil) ? hitWire(at: gp) : nil
        if nextSocket != hoveredSocket || nextNode != hoveredNode || nextWire != hoveredWire {
            hoveredSocket = nextSocket
            hoveredNode = nextNode
            hoveredWire = nextWire
            updateTooltip()
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredSocket = nil
        hoveredNode = nil
        hoveredWire = nil
        toolTip = nil
        needsDisplay = true
    }

    private func updateTooltip() {
        if let id = hoveredNode {
            if let error = state.nodeErrors[id] {
                toolTip = error
            } else if id == TextureGraphLayout.outputNodeID {
                toolTip = "Material outputs — drag wires from node outputs into any map slot."
            } else if let kind = state.graph.nodes[id]?.kind, let entry = TextureGraphCatalog.entry(for: kind) {
                var text = "\(id) (\(entry.spec.kind)): \(entry.spec.summary)"
                if let seam = state.seams.first(where: { $0.hasPrefix("\(id):") }) {
                    text += "\nSeam: \(seam)"
                }
                toolTip = text
            } else {
                toolTip = id
            }
        } else {
            toolTip = nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        commitInlineRename()
        window?.makeFirstResponder(self)
        commitFittedTransformIfNeeded()
        if state.showAddNodeMenu { state.showAddNodeMenu = false }
        let screen = convert(event.locationInWindow, from: nil)
        let gp = toGraph(screen)
        lastPointerGraph = gp

        if spaceHeld || event.modifierFlags.contains(.option) {
            drag = .pan(startScreen: screen, startPan: state.pan)
            NSCursor.closedHand.push()
            return
        }

        if let socket = hitSocket(at: gp) {
            switch socket {
            case .output:
                drag = .wire(anchor: socket, currentGraph: gp, hoveredTarget: nil)
            case .input(let node, let port):
                // Dragging off an occupied input detaches its wire so it can be re-routed or dropped.
                if let existingSource = state.wireReference(in: node, port: port), state.graph.nodes[existingSource] != nil {
                    state.disconnect(node: node, port: port)
                    drag = .wire(anchor: .output(node: existingSource), currentGraph: gp, hoveredTarget: nil)
                } else {
                    drag = .wire(anchor: socket, currentGraph: gp, hoveredTarget: nil)
                }
            }
            needsDisplay = true
            return
        }

        if let id = hitNode(at: gp) {
            let origin = state.positions[id] ?? .zero
            let headerRect = CGRect(x: origin.x, y: origin.y,
                                    width: TextureGraphNodeMetrics.width(for: id),
                                    height: TextureGraphNodeMetrics.headerHeight)
            if event.clickCount == 2, id != TextureGraphLayout.outputNodeID, headerRect.contains(gp) {
                state.selectOnly(id)
                beginInlineRename(for: id)
                return
            }
            if event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command) {
                state.toggleSelection(id)
            } else if !state.selection.contains(id) {
                state.selectOnly(id)
            } else {
                state.primarySelection = id
            }
            let moving = state.selection.isEmpty ? [id] : state.selection
            var origins = [String: CGPoint]()
            for mid in moving { origins[mid] = state.positions[mid] ?? .zero }
            state.beginContinuousEdit()
            drag = .nodes(startGraph: gp, origins: origins)
            needsDisplay = true
            return
        }

        if let wire = hitWire(at: gp) {
            state.selectWire(wire)
            needsDisplay = true
            return
        }

        let extend = event.modifierFlags.contains(.shift)
        if !extend { state.selectOnly(nil) }
        drag = .marquee(startGraph: gp, currentGraph: gp, extend: extend, baseSelection: extend ? state.selection : [])
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let currentDrag = drag else { return }
        let screen = convert(event.locationInWindow, from: nil)
        let gp = toGraph(screen)
        lastPointerGraph = gp

        switch currentDrag {
        case .pan(let startScreen, let startPan):
            state.pan = CGPoint(x: startPan.x + (screen.x - startScreen.x),
                                y: startPan.y + (screen.y - startScreen.y))
            state.canvasRevision += 1
        case .nodes(let startGraph, let origins):
            let delta = CGSize(width: gp.x - startGraph.x, height: gp.y - startGraph.y)
            state.moveNodes(Set(origins.keys), by: delta, from: origins)
        case .wire(let anchor, _, _):
            let target = hitSocket(at: gp, onlyOppositeOf: anchor)
            drag = .wire(anchor: anchor, currentGraph: gp, hoveredTarget: target)
        case .marquee(let start, _, let extend, let base):
            let box = CGRect(x: min(start.x, gp.x), y: min(start.y, gp.y),
                             width: abs(gp.x - start.x), height: abs(gp.y - start.y))
            var next = base
            for id in Array(state.graph.nodes.keys) + [TextureGraphLayout.outputNodeID] {
                let origin = state.positions[id] ?? .zero
                let rect = TextureGraphNodeMetrics.rect(for: id, origin: origin, graph: state.graph, showThumbnails: state.showThumbnails)
                if rect.intersects(box) { next.insert(id) }
            }
            state.setSelection(next)
            drag = .marquee(startGraph: start, currentGraph: gp, extend: extend, baseSelection: base)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let currentDrag = drag else { return }
        drag = nil
        switch currentDrag {
        case .pan:
            NSCursor.pop()
        case .nodes:
            state.endContinuousEdit()
        case .wire(let anchor, _, let target):
            if let target {
                switch (anchor, target) {
                case (.output(let s), .input(let t, let p)): state.connect(from: s, toNode: t, port: p)
                case (.input(let t, let p), .output(let s)): state.connect(from: s, toNode: t, port: p)
                default: break
                }
            }
        case .marquee:
            break
        }
        needsDisplay = true
    }

    override func otherMouseDown(with event: NSEvent) {
        commitInlineRename()
        window?.makeFirstResponder(self)
        commitFittedTransformIfNeeded()
        let screen = convert(event.locationInWindow, from: nil)
        drag = .pan(startScreen: screen, startPan: state.pan)
        NSCursor.closedHand.push()
    }

    override func otherMouseDragged(with event: NSEvent) {
        mouseDragged(with: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        mouseUp(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        commitInlineRename()
        window?.makeFirstResponder(self)
        commitFittedTransformIfNeeded()
        let screen = convert(event.locationInWindow, from: nil)
        let gp = toGraph(screen)
        lastPointerGraph = gp
        if let id = hitNode(at: gp), id != TextureGraphLayout.outputNodeID {
            if !state.selection.contains(id) { state.selectOnly(id) }
            let menu = NSMenu()
            let rename = menu.addItem(withTitle: "Rename…", action: #selector(contextRename(_:)), keyEquivalent: "")
            rename.representedObject = id; rename.target = self
            let dup = menu.addItem(withTitle: "Duplicate", action: #selector(contextDuplicate), keyEquivalent: "")
            dup.target = self
            let disc = menu.addItem(withTitle: "Disconnect All", action: #selector(contextDisconnect(_:)), keyEquivalent: "")
            disc.representedObject = id; disc.target = self
            menu.addItem(.separator())
            let del = menu.addItem(withTitle: "Delete", action: #selector(contextDelete), keyEquivalent: "")
            del.target = self
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            state.openAddNodeMenu(at: gp)
        }
    }

    @objc private func contextRename(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { beginInlineRename(for: id) }
    }
    @objc private func contextDuplicate() { state.duplicateSelection() }
    @objc private func contextDisconnect(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { state.disconnectAll(node: id) }
    }
    @objc private func contextDelete() { state.deleteSelection() }

    override func scrollWheel(with event: NSEvent) {
        commitFittedTransformIfNeeded()
        let screen = convert(event.locationInWindow, from: nil)
        let zoomModifier = event.modifierFlags.contains(.control) || event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option)
        if zoomModifier || !event.hasPreciseScrollingDeltas {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.06
            state.setZoom(state.zoom * exp(delta), around: screen)
            return
        }
        state.pan = CGPoint(x: state.pan.x + event.scrollingDeltaX, y: state.pan.y + event.scrollingDeltaY)
        state.canvasRevision += 1
    }

    override func magnify(with event: NSEvent) {
        commitFittedTransformIfNeeded()
        let screen = convert(event.locationInWindow, from: nil)
        state.setZoom(state.zoom * max(0.5, 1 + event.magnification), around: screen)
    }

    // MARK: - Keyboard Shortcuts

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { // Space
            if !spaceHeld { spaceHeld = true }
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 { // Backspace / Forward Delete
            state.deleteSelection()
            return
        }
        if event.keyCode == 53 { // Escape
            if state.showAddNodeMenu { state.showAddNodeMenu = false }
            else if drag != nil { drag = nil; needsDisplay = true }
            else { state.selectOnly(nil) }
            return
        }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else {
            super.keyDown(with: event)
            return
        }
        if chars == "f" && mods.isEmpty {
            state.fitView(in: bounds.size)
        } else if chars == "a" && mods == [.shift] {
            let at = lastPointerGraph ?? toGraph(CGPoint(x: bounds.midX, y: bounds.midY))
            state.openAddNodeMenu(at: at)
        } else if chars == "d" && mods == [.command] {
            state.duplicateSelection()
        } else if chars == "z" && mods == [.command] {
            state.undo()
        } else if chars == "z" && mods == [.command, .shift] {
            state.redo()
        } else if chars == "a" && mods == [.command] {
            state.setSelection(Set(state.graph.nodes.keys))
        } else {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false }
        else { super.keyUp(with: event) }
    }

    override func resignFirstResponder() -> Bool {
        spaceHeld = false
        return super.resignFirstResponder()
    }

    // MARK: - Inline Node Rename

    private func beginInlineRename(for id: String) {
        commitInlineRename()
        guard let origin = state.positions[id] else { return }
        let topLeft = toScreen(origin)
        let (_, zoom) = activeTransform()
        let frame = NSRect(x: topLeft.x + 6, y: topLeft.y + 4,
                           width: max(90, (TextureGraphNodeMetrics.nodeWidth - 18) * zoom),
                           height: max(20, (TextureGraphNodeMetrics.headerHeight - 8) * zoom))
        let field = NSTextField(frame: frame)
        field.stringValue = id
        field.font = .systemFont(ofSize: max(10, 11.5 * zoom), weight: .semibold)
        field.textColor = .white
        field.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)
        field.drawsBackground = true
        field.isBordered = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.delegate = self
        addSubview(field)
        renameField = field
        renameTarget = id
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        needsDisplay = true
    }

    private func commitInlineRename() {
        guard let field = renameField, let target = renameTarget else { return }
        let next = field.stringValue
        renameField = nil
        renameTarget = nil
        field.removeFromSuperview()
        state.renameNode(target, to: next)
        needsDisplay = true
    }

    private func cancelInlineRename() {
        guard let field = renameField else { return }
        renameField = nil
        renameTarget = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        commitInlineRename()
        window?.makeFirstResponder(self)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelInlineRename()
            return true
        }
        return false
    }
}
#endif
