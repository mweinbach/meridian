#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI

/// One clicked sample in the Measure tool, anchored as a `SculptLandmark` when available.
struct SculptMeasurePoint: Equatable {
    let landmark: SculptLandmark
    let probe: SculptProbe
}

extension Editor {
    /// Update the live probe readout under the pointer while the Measure tool is active.
    func updateSculptMeasureHover(_ p: V2, view: ViewRays) {
        guard let mode = sculptMode, mode.tool == .measure, let bench = sculptBench else { return }
        bench.probe = sculptHit(p, view: view).map { bench.shown.probe($0) }
        objectWillChange.send()
    }

    /// Add a surface point to the Measure chain (up to 64 points, matching `sculptProbe`).
    func pickSculptMeasurePoint(at p: V2, view: ViewRays) {
        guard let bench = sculptBench, let hit = sculptHit(p, view: view) else { return }
        let probe = bench.shown.probe(hit)
        if bench.measures.count >= 64 { bench.measures.removeFirst() }
        bench.measures.append(SculptMeasurePoint(landmark: probe.landmark, probe: probe))
        bench.probe = probe
        objectWillChange.send()
        invalidate()
    }

    func removeSculptMeasurePoint(at index: Int) {
        guard let bench = sculptBench, bench.measures.indices.contains(index) else { return }
        bench.measures.remove(at: index)
        objectWillChange.send()
        invalidate()
    }

    func clearSculptMeasures() {
        sculptBench?.measures.removeAll()
        objectWillChange.send()
        invalidate()
    }

    /// Current `SculptProbe` values for the picked points, refreshed against the live surface.
    var sculptMeasuredProbes: [SculptProbe] {
        guard let bench = sculptBench else { return [] }
        let sculpt = bench.shown
        return bench.measures.compactMap { item in
            let point = sculpt.position(of: item.landmark) ?? item.probe.position
            return sculpt.closest(to: point).map { sculpt.probe($0) }
        }
    }

    /// Draw the Measure tool's picked points, segment distances, corner angles and hover readout.
    func drawSculptMeasure(_ mode: SculptMode, view: ViewRays) {
        guard mode.tool == .measure, let bench = sculptBench, !playing else { return }
        let mint = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1)
        let gold = NSColor(srgbRed: 1, green: 0.78, blue: 0.34, alpha: 1)
        let probes = sculptMeasuredProbes
        let measured = Sculpt.measureProbes(probes)
        // Lines and markers first, then every badge, so no line crosses a reading.
        var badges: [(text: String, at: CGPoint, color: NSColor)] = []
        if probes.count >= 2 {
            let lines = NSBezierPath()
            for i in 1..<probes.count {
                guard let a = view.project(sculptWorldPoint(probes[i - 1].position)),
                      let b = view.project(sculptWorldPoint(probes[i].position)) else { continue }
                lines.move(to: CGPoint(x: CGFloat(a.x), y: CGFloat(a.y)))
                lines.line(to: CGPoint(x: CGFloat(b.x), y: CGFloat(b.y)))
                let mid = (a + b) * 0.5
                let dist = length(probes[i].position - probes[i - 1].position)
                badges.append((SculptFormat.length(dist), CGPoint(x: CGFloat(mid.x) + 4, y: CGFloat(mid.y) - 9), mint))
            }
            sculptStrokePath(lines, mint, 1.8)
        }
        // Numbered markers and corner angles.
        for (i, probe) in probes.enumerated() {
            guard let p = view.project(sculptWorldPoint(probe.position)) else { continue }
            let c = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
            sculptStrokePath(NSBezierPath(ovalIn: CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9)), mint, 1.8)
            var caption = "\(i + 1)"
            if let corner = measured.corners.first(where: { $0.at == i }) {
                caption += " · \(SculptFormat.angle(corner.angle))"
            }
            badges.append((caption, CGPoint(x: c.x + 8, y: c.y - 10), .white))
        }
        for badge in badges { sculptDrawBadge(badge.text, at: badge.at, color: badge.color) }
        // Hover readout pill near the pointer.
        if let probe = bench.probe, let cursor = bench.cursor {
            let thickness = probe.thickness.map(SculptFormat.length) ?? "open"
            let lines = [
                "curv \(SculptFormat.curvature(probe.curvature, places: 2)) · thick \(thickness)",
                "group \(probe.group) · mask \(SculptFormat.percent(probe.mask))",
            ]
            sculptDrawBadge(lines.joined(separator: "\n"), at: CGPoint(x: CGFloat(cursor.x) + 14, y: CGFloat(cursor.y) - 44), color: gold, size: 10.5)
        }
    }
}

/// Panel readout for `sculptProbe` hover and picked point distances/angles.
struct SculptMeasureSection: View {
    @ObservedObject var editor: Editor
    let mode: SculptMode

    var body: some View {
        let probes = editor.sculptMeasuredProbes
        let measured = Sculpt.measureProbes(probes)
        if mode.tool != .measure {
            Button("Activate Measure tool (I)") { editor.selectSculptTool(.measure) }.controlSize(.small)
        }
        if let probe = editor.sculptBench?.probe {
            VStack(alignment: .leading, spacing: 2) {
                Text("Under pointer").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Ink.gold)
                Text("pos \(SculptFormat.position(probe.position))")
                Text("curv \(SculptFormat.curvature(probe.curvature, places: 3)) · thick \(probe.thickness.map(SculptFormat.length) ?? "open")")
                Text("group \(probe.group) · mask \(SculptFormat.percent(probe.mask))")
            }.font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.text).padding(6).frame(maxWidth: .infinity, alignment: .leading).well()
        }
        if !probes.isEmpty {
            HStack {
                Text("\(probes.count) point\(probes.count == 1 ? "" : "s")").font(.system(size: 11, weight: .semibold))
                Spacer()
                Button("Clear") { editor.clearSculptMeasures() }.controlSize(.mini)
            }
            ForEach(Array(probes.enumerated()), id: \.offset) { i, probe in
                HStack(spacing: 4) {
                    Text("\(i + 1). \(SculptFormat.position(probe.position))")
                        .font(.system(size: 10.5)).monospacedDigit()
                    Spacer(minLength: 0)
                    GlyphButton("xmark", "Remove point") { editor.removeSculptMeasurePoint(at: i) }
                }.frame(height: 20)
            }
            if !measured.pairs.isEmpty {
                Divider().padding(.vertical, 2)
                ForEach(Array(measured.pairs.enumerated()), id: \.offset) { _, pair in
                    Text("\(pair.from + 1)→\(pair.to + 1)  \(SculptFormat.length(pair.distance)) · Δn \(SculptFormat.angle(pair.normalAngle))")
                        .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.mint)
                }
            }
            if !measured.corners.isEmpty {
                ForEach(Array(measured.corners.enumerated()), id: \.offset) { _, corner in
                    Text("∠ at \(corner.at + 1)  \(SculptFormat.angle(corner.angle))")
                        .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.gold)
                }
            }
        }
        sculptNote("I activates Measure. Hover reads curvature and thickness; click points for distances and angles. Calls Sculpt.probe.")
    }
}
#endif
