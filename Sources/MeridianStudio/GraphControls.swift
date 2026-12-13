#if os(macOS)
import Meridian
import SwiftUI

extension CurveInterpolation {
    var title: String { switch self { case .constant: "Constant"; case .linear: "Linear"; case .bezier: "Bézier" } }
}

extension CurveEasing {
    var title: String {
        switch self {
        case .smooth: "Smooth"; case .easeIn: "Ease in"; case .easeOut: "Ease out"; case .easeInOut: "Ease in & out"
        case .backIn: "Back in"; case .backOut: "Back out"
        }
    }
}

extension HandleMode {
    var title: String {
        switch self {
        case .auto: "Automatic"; case .autoClamped: "Auto clamped"; case .aligned: "Aligned"; case .free: "Free"; case .vector: "Vector"
        }
    }
}

extension Extrapolation {
    var title: String {
        switch self { case .hold: "Hold"; case .linear: "Linear"; case .cycle: "Cycle"; case .cycleOffset: "Cycle with offset"; case .pingPong: "Ping-pong" }
    }
}

/// The graph's side panel: the picked key's time and value, and curve settings.
struct GraphControls: View {
    @ObservedObject var editor: Editor
    let doc: TimelineDocument
    let frameAll: () -> Void
    let frameSelected: () -> Void

    private var curveKeys: [(KeyRef, CurveKey)] {
        editor.timeline.selection.compactMap { ref in
            doc.curve(ref.lane)?.keys.first { $0.tick == ref.tick }.map { (ref, $0) }
        }.sorted { ($0.0.tick, $0.0.lane.trackID) < ($1.0.tick, $1.0.lane.trackID) }
    }

    var body: some View {
        let keys = curveKeys, rate = editor.timeline.rate
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 2) {
                    GlyphButton("arrow.up.left.and.arrow.down.right", "Frame all  F", action: frameAll)
                    GlyphButton("viewfinder", "Frame selected keys", action: frameSelected).disabled(keys.isEmpty)
                    GlyphButton("arrow.up.and.down.text.horizontal", "Normalized view  N", active: editor.timeline.normalized) {
                        editor.timeline.normalized.toggle()
                    }
                    GlyphButton("plus.diamond", "Insert keys on the shown curves at the playhead  K") { editor.insertKeysOnCurves() }
                }
                Text(keys.isEmpty ? "No key selected" : keys.count == 1 ? "Key" : "\(keys.count) keys").panelHeading()
                if keys.count == 1, let (ref, key) = keys.first {
                    field("Frame", rate.frame(key.tick)) { editor.setKey(ref, tick: rate.tick(frame: $0), value: key.value) }
                    field("Value", key.value) { editor.setKey(ref, tick: key.tick, value: $0) }
                }
                if !keys.isEmpty {
                    let shapes = Set(keys.map { $0.1.shape }), modes = Set(keys.map { $0.1.mode })
                    let eases = Set(keys.map { $0.1.easing })
                    menu("Shape", shapes.count == 1 ? (eases.count == 1 && eases.first! != nil ? eases.first!!.title : shapes.first!.title) : "Mixed") {
                        ForEach(CurveInterpolation.allCases, id: \.self) { shape in
                            Button(shape.title) { editor.setInterpolation(shape) }
                        }
                        Divider()
                        ForEach(CurveEasing.allCases, id: \.self) { ease in
                            Button(ease.title) { editor.setInterpolation(.linear, easing: ease) }
                        }
                    }
                    menu("Handles", modes.count == 1 ? modes.first!.title : "Mixed") {
                        ForEach(HandleMode.allCases, id: \.self) { mode in Button(mode.title) { editor.setHandleMode(mode) } }
                    }
                }
                Text("Extrapolation").panelHeading().padding(.top, 4)
                let curves = extrapolationLanes.compactMap(doc.curve)
                menu("Before", common(curves.map { $0.before ?? .hold })) {
                    ForEach(Extrapolation.allCases, id: \.self) { e in Button(e.title) { editor.setExtrapolation(before: e) } }
                }.disabled(curves.isEmpty)
                menu("After", common(curves.map { $0.after ?? .hold })) {
                    ForEach(Extrapolation.allCases, id: \.self) { e in Button(e.title) { editor.setExtrapolation(after: e) } }
                }.disabled(curves.isEmpty)
                Text("Drag keys and handles. ⇧ locks an axis, ⌥ drag pans, ⌘ scroll zooms time, ⌥ scroll zooms values. Double-click a curve to add a key.")
                    .font(.system(size: 10)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }.padding(10)
        }.background(Ink.raised).font(.system(size: 11))
    }

    /// Selected keys' curves, or every shown curve.
    private var extrapolationLanes: [KeyLane] {
        let picked = Set(editor.timeline.selection.map(\.lane)).filter { $0.track != nil }
        return picked.isEmpty ? editor.graphLanes(in: doc) : Array(picked)
    }

    private func common(_ values: [Extrapolation]) -> String {
        Set(values).count == 1 ? values[0].title : values.isEmpty ? "—" : "Mixed"
    }

    private func field(_ label: String, _ value: Double, update: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(label).foregroundStyle(Ink.muted)
            Spacer()
            NumberField(value: value, fieldLabel: label, update: update).frame(width: 104)
        }
    }

    private func menu<Content: View>(_ label: String, _ value: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(label).foregroundStyle(Ink.muted)
            Spacer()
            Menu { content() } label: { Text(value).lineLimit(1) }.menuStyle(.borderlessButton).fixedSize()
                .padding(.horizontal, 6).frame(height: 22).well()
        }
    }
}
#endif
