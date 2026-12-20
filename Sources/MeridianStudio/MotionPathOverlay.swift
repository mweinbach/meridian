#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI

/// Session-only display settings for viewport motion paths and onion-skin ghosts.
/// Never saved in the scene.
struct MotionPathSettings: Equatable, Sendable {
    var showMotionPath = false
    var showOnionSkin = false
    var rangeBefore = 24
    var rangeAfter = 24
    var step = 2
    var onionBefore = 2
    var onionAfter = 2
    var onionStep = 4

    var clampedStep: Int { Swift.min(60, Swift.max(1, step)) }
    var clampedRangeBefore: Int { Swift.min(600, Swift.max(1, rangeBefore)) }
    var clampedRangeAfter: Int { Swift.min(600, Swift.max(1, rangeAfter)) }

    var onionOffsets: [Int] {
        let beforeCount = Swift.min(8, Swift.max(0, onionBefore))
        let afterCount = Swift.min(8, Swift.max(0, onionAfter))
        let tickStep = Swift.min(60, Swift.max(1, onionStep))
        var result: [Int] = []
        if beforeCount > 0 {
            for k in 1...beforeCount { result.append(-k * tickStep) }
        }
        if afterCount > 0 {
            for k in 1...afterCount { result.append(k * tickStep) }
        }
        return Array(result.sorted().prefix(OnionSkinFrame.maximumOffsets))
    }
}

struct MotionPathCacheKey: Equatable {
    let token: UUID
    let tick: Int
    let sequence: String?
    let entity: String
    let joint: String?
    let settings: MotionPathSettings
}

struct MotionPathCache {
    let key: MotionPathCacheKey
    let path: MotionPath?
    let onionFrames: [OnionSkinFrame]
}

/// Projects and draws motion paths and ghosted skeleton onion skins over the viewport.
enum MotionPathOverlay {
    static let beforePathColor = NSColor(srgbRed: 0.24, green: 0.72, blue: 1.0, alpha: 0.92)
    static let afterPathColor = NSColor(srgbRed: 1.0, green: 0.68, blue: 0.24, alpha: 0.92)
    static let currentTickColor = NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.98)
    static let beforeOnionColor = NSColor(srgbRed: 0.24, green: 0.72, blue: 1.0, alpha: 1.0)
    static let afterOnionColor = NSColor(srgbRed: 0.34, green: 0.90, blue: 0.56, alpha: 1.0)

    static func draw(path: MotionPath?, onionFrames: [OnionSkinFrame], currentTick: Int, view: ViewRays) {
        if !onionFrames.isEmpty {
            drawOnionSkin(onionFrames, view: view)
        }
        if let path, !path.samples.isEmpty {
            drawMotionPath(path, currentTick: currentTick, view: view)
        }
    }

    private static func drawOnionSkin(_ frames: [OnionSkinFrame], view: ViewRays) {
        let beforeOffsets = frames.map(\.tickOffset).filter { $0 < 0 }.sorted(by: >)
        let afterOffsets = frames.map(\.tickOffset).filter { $0 > 0 }.sorted()
        let maxBefore = Swift.max(1, beforeOffsets.count)
        let maxAfter = Swift.max(1, afterOffsets.count)

        // Draw farthest ghosts first so nearer frames stay readable on top.
        let ordered = frames.sorted { abs($0.tickOffset) > abs($1.tickOffset) }
        for frame in ordered {
            guard frame.tickOffset != 0 else { continue }
            let isBefore = frame.tickOffset < 0
            let rank: Int
            let total: Int
            if isBefore {
                rank = (beforeOffsets.firstIndex(of: frame.tickOffset) ?? 0) + 1
                total = maxBefore
            } else {
                rank = (afterOffsets.firstIndex(of: frame.tickOffset) ?? 0) + 1
                total = maxAfter
            }
            let fade = Swift.max(0.14, 0.58 * (1.0 - Double(rank - 1) / (Double(total) + 0.5)))
            let baseColor = isBefore ? beforeOnionColor : afterOnionColor
            let strokeColor = baseColor.withAlphaComponent(CGFloat(fade))
            let backingColor = NSColor.black.withAlphaComponent(CGFloat(fade * 0.45))

            let lines = NSBezierPath()
            lines.lineCapStyle = .round
            var joints: [CGPoint] = []
            for seg in frame.segments {
                guard let a = view.project(seg.head), let b = view.project(seg.tail) else { continue }
                let pa = CGPoint(x: CGFloat(a.x), y: CGFloat(a.y))
                let pb = CGPoint(x: CGFloat(b.x), y: CGFloat(b.y))
                lines.move(to: pa)
                lines.line(to: pb)
                joints.append(pa)
            }
            lines.lineWidth = 3.2
            backingColor.setStroke()
            lines.stroke()
            lines.lineWidth = 1.6
            strokeColor.setStroke()
            lines.stroke()

            let r: CGFloat = 2.0
            strokeColor.setFill()
            for pt in joints {
                NSBezierPath(ovalIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)).fill()
            }
        }
    }

    private static func drawMotionPath(_ path: MotionPath, currentTick: Int, view: ViewRays) {
        let projected: [CGPoint?] = path.samples.map { sample in
            view.project(sample.position).map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
        }
        let beforeLines = NSBezierPath()
        let afterLines = NSBezierPath()
        beforeLines.lineCapStyle = .round
        beforeLines.lineJoinStyle = .round
        afterLines.lineCapStyle = .round
        afterLines.lineJoinStyle = .round

        for i in 1..<path.samples.count {
            guard let a = projected[i - 1], let b = projected[i] else { continue }
            let isBefore = path.samples[i].tick <= currentTick
            let target = isBefore ? beforeLines : afterLines
            target.move(to: a)
            target.line(to: b)
        }

        func strokeSegment(_ bezier: NSBezierPath, color: NSColor) {
            guard !bezier.isEmpty else { return }
            bezier.lineWidth = 4.0
            NSColor.black.withAlphaComponent(0.5).setStroke()
            bezier.stroke()
            bezier.lineWidth = 2.1
            color.setStroke()
            bezier.stroke()
        }
        strokeSegment(beforeLines, color: beforePathColor)
        strokeSegment(afterLines, color: afterPathColor)

        for (i, sample) in path.samples.enumerated() {
            guard let pt = projected[i] else { continue }
            let isBefore = sample.tick <= currentTick
            let tint = isBefore ? beforePathColor : afterPathColor
            if sample.tick == currentTick {
                let outer = NSBezierPath(ovalIn: CGRect(x: pt.x - 5.5, y: pt.y - 5.5, width: 11, height: 11))
                NSColor.black.withAlphaComponent(0.65).setFill()
                outer.fill()
                outer.lineWidth = 1.6
                currentTickColor.setStroke()
                outer.stroke()
                let inner = NSBezierPath(ovalIn: CGRect(x: pt.x - 2.6, y: pt.y - 2.6, width: 5.2, height: 5.2))
                currentTickColor.setFill()
                inner.fill()
            } else if sample.isKeyframe {
                let r: CGFloat = 4.2
                let diamond = NSBezierPath()
                diamond.move(to: CGPoint(x: pt.x, y: pt.y - r))
                diamond.line(to: CGPoint(x: pt.x + r, y: pt.y))
                diamond.line(to: CGPoint(x: pt.x, y: pt.y + r))
                diamond.line(to: CGPoint(x: pt.x - r, y: pt.y))
                diamond.close()
                tint.setFill()
                diamond.fill()
                diamond.lineWidth = 1.2
                currentTickColor.setStroke()
                diamond.stroke()
            } else {
                let r: CGFloat = 1.8
                let dot = NSBezierPath(ovalIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
                tint.withAlphaComponent(0.85).setFill()
                dot.fill()
            }
        }
    }

    /// Render the overlay into an offscreen RGBA PNG using the same top-left `ViewRays`
    /// coordinate convention as `Viewport`. Used for visual verification and snapshots.
    static func renderSnapshot(size: CGSize, background: NSColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1),
                               path: MotionPath?, onionFrames: [OnionSkinFrame],
                               currentTick: Int, camera: Camera) -> Data? {
        let w = Int(size.width.rounded())
        let h = Int(size.height.rounded())
        guard w > 0, h > 0 else { return nil }
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        background.setFill()
        cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Flip Y to match Viewport's top-left pixel origin (NSView.isFlipped == true).
        cg.translateBy(x: 0, y: CGFloat(h))
        cg.scaleBy(x: 1, y: -1)
        let rays = ViewRays(camera: camera, size: V2(Float(w), Float(h)))
        draw(path: path, onionFrames: onionFrames, currentTick: currentTick, view: rays)
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}

extension Editor {
    func drawMotionPathAndOnionSkin(view: ViewRays) {
        let settings = motionPath
        guard settings.showMotionPath || settings.showOnionSkin else { return }
        guard !playing else { return }
        guard let targetEntity = posed?.entity ?? entity?.id else { return }
        let targetJoint = posed?.active
        let seq: String?
        let currentTick: Int
        if let mode = posed, mode.target == .sequence, let shot = sequence {
            seq = sequenceName
            currentTick = Swift.min(shot.duration, Swift.max(0, sequenceTick))
        } else if showingTimeline, timeline.loop == nil, let shot = sequence {
            seq = sequenceName
            currentTick = Swift.min(shot.duration, Swift.max(0, sequenceTick))
        } else if showingTimeline, timeline.loop != nil {
            seq = nil
            currentTick = Swift.max(0, timeline.loopTick)
        } else {
            seq = nil
            currentTick = Swift.max(0, game.tick)
        }

        let key = MotionPathCacheKey(token: token, tick: currentTick, sequence: seq,
                                     entity: targetEntity, joint: targetJoint, settings: settings)
        let entry: MotionPathCache
        if let cached = motionPathCache, cached.key == key {
            entry = cached
        } else {
            let maxTick = seq.flatMap { game.cutscenes[$0]?.duration } ?? Int(Curve.tickLimit)
            let sampledPath: MotionPath?
            if settings.showMotionPath {
                let start = Swift.max(0, currentTick - settings.clampedRangeBefore)
                let end = Swift.min(maxTick, Swift.max(start, currentTick + settings.clampedRangeAfter))
                sampledPath = try? game.sampleMotionPath(
                    entity: targetEntity, joint: targetJoint,
                    startTick: start, endTick: end, step: settings.clampedStep, sequence: seq
                )
            } else {
                sampledPath = nil
            }
            let sampledOnion: [OnionSkinFrame]
            if settings.showOnionSkin, rigModel(targetEntity) != nil {
                sampledOnion = (try? game.sampleOnionSkin(
                    entity: targetEntity, offsets: settings.onionOffsets, tick: currentTick, sequence: seq
                )) ?? []
            } else {
                sampledOnion = []
            }
            entry = MotionPathCache(key: key, path: sampledPath, onionFrames: sampledOnion)
            motionPathCache = entry
        }
        MotionPathOverlay.draw(path: entry.path, onionFrames: entry.onionFrames, currentTick: currentTick, view: view)
    }
}

/// Compact session-only toggle strip for motion paths and onion skinning,
/// shared by `PoseBar` and `TimelineHeader` (never placed in the top header bar).
struct MotionPathControls: View {
    @ObservedObject var editor: Editor
    @State private var showingOptions = false

    var body: some View {
        HStack(spacing: 2) {
            GlyphButton("point.3.connected.trianglepath.dotted", "Motion path: show projected trajectory for the selected entity or bone",
                        active: editor.motionPath.showMotionPath) {
                editor.motionPath.showMotionPath.toggle()
            }
            GlyphButton("circle.dashed", "Onion skin: show ghosted skeleton poses before and after the playhead",
                        active: editor.motionPath.showOnionSkin) {
                editor.motionPath.showOnionSkin.toggle()
            }
            GlyphButton("slider.horizontal.3", "Motion path and onion skin range and step",
                        active: showingOptions) {
                showingOptions.toggle()
            }
            .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Motion Path").font(.system(size: 11, weight: .semibold))
                    rangeRow("Before (ticks)", value: $editor.motionPath.rangeBefore, range: 1...600, step: 6)
                    rangeRow("After (ticks)", value: $editor.motionPath.rangeAfter, range: 1...600, step: 6)
                    rangeRow("Step (ticks)", value: $editor.motionPath.step, range: 1...60, step: 1)
                    Divider()
                    Text("Onion Skin").font(.system(size: 11, weight: .semibold))
                    rangeRow("Before (frames)", value: $editor.motionPath.onionBefore, range: 0...8, step: 1)
                    rangeRow("After (frames)", value: $editor.motionPath.onionAfter, range: 0...8, step: 1)
                    rangeRow("Step (ticks)", value: $editor.motionPath.onionStep, range: 1...60, step: 1)
                }
                .padding(10)
                .frame(width: 220)
                .controlSize(.small)
            }
        }
    }

    private func rangeRow(_ label: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int) -> some View {
        HStack {
            Text(label).font(.system(size: 11)).foregroundStyle(Ink.muted)
            Spacer()
            Stepper(value: value, in: range, step: step) {
                Text("\(value.wrappedValue)").font(.system(size: 11, design: .monospaced)).frame(width: 32, alignment: .trailing)
            }.fixedSize()
        }
    }
}
#endif
