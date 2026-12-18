#if os(macOS)
import Meridian
import SwiftUI

/// The right column while baking: the high objects, the maps, the size and
/// cage, then progress and the last bake's findings.
struct DetailBakePanel: View {
    @ObservedObject var editor: Editor
    @ObservedObject var session: DetailBakeSession

    static let sizes = [64, 128, 256, 512, 1024, 2048, 4096, 8192]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.down.right").foregroundStyle(Ink.mint)
                Text("Bake onto \(session.low)").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Done") { editor.closeDetailBake() }.controlSize(.small)
            }.padding(.horizontal, 12).frame(height: 42)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    GroupPanel("High objects", "cube.transparent") { sources }
                    GroupPanel("Maps", "square.grid.2x2") { maps }
                    GroupPanel("Size", "aspectratio") { size }
                    GroupPanel("Cage", "circle.dashed") { cage }
                    GroupPanel("Result", "checkmark.seal") { result }
                }.padding(.bottom, 14)
            }.disabled(session.running)
            Divider()
            footer.padding(12)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var sources: some View {
        let candidates = session.candidates(editor.game)
        if candidates.isEmpty { note("Add the dense model to the scene as another object.") }
        ForEach(candidates, id: \.self) { id in
            Toggle(id, isOn: Binding(get: { session.high.contains(id) }, set: { on in
                session.high = on ? (session.high + [id]).sorted() : session.high.filter { $0 != id }
            })).toggleStyle(.checkbox).controlSize(.small)
        }
        note("Each model is read at rest in its own space, so build the dense and light models on top of each other.")
    }

    @ViewBuilder private var maps: some View {
        note("Color, normal and ORM are always baked.")
        let extras = DetailBakeMap.allCases.filter { !DetailBakeMap.materialSet.contains($0) }
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 4) {
            ForEach(extras, id: \.self) { map in
                Toggle(map.rawValue, isOn: Binding(get: { session.extra.contains(map) }, set: { on in
                    if on { session.extra.insert(map) } else { session.extra.remove(map) }
                })).toggleStyle(.checkbox).controlSize(.small)
            }
        }
    }

    @ViewBuilder private var size: some View {
        HStack(spacing: 6) {
            Picker("Width", selection: $session.width) { ForEach(Self.sizes, id: \.self) { Text("\($0)").tag($0) } }
            Picker("Height", selection: $session.height) { ForEach(Self.sizes, id: \.self) { Text("\($0)").tag($0) } }
        }.controlSize(.small)
        Picker("Antialiasing", selection: $session.samples) {
            Text("1").tag(1); Text("4").tag(4); Text("16").tag(16)
        }.pickerStyle(.segmented).controlSize(.small).help("Rays per texel")
    }

    @ViewBuilder private var cage: some View {
        Toggle("Automatic distance per vertex", isOn: $session.automaticCage).toggleStyle(.checkbox).controlSize(.small)
        if !session.automaticCage {
            HStack(spacing: 7) {
                Text("Distance · m").lineLimit(1).frame(width: 78, alignment: .leading).foregroundStyle(Ink.muted)
                Slider(value: $session.cageDistance, in: 0.001...0.5).controlSize(.small).accessibilityLabel("Cage distance")
                NumberField(value: Double(session.cageDistance), fieldLabel: "Cage distance") {
                    session.cageDistance = min(max(Float($0), 0.000_01), 1_000_000)
                }.frame(width: 56)
            }
        }
        Toggle("Respect hard edges", isOn: $session.hardEdges).toggleStyle(.checkbox).controlSize(.small)
            .help("Rays follow each corner's own normal and part at hard edges. Off, directions are smoothed and leave no gaps.")
        note("The orange outline in the viewport is the cage the rays start from.")
    }

    @ViewBuilder private var result: some View {
        HStack(spacing: 7) {
            Text("Name").frame(width: 46, alignment: .leading).foregroundStyle(Ink.muted)
            TextField("Name", text: $session.name).textFieldStyle(.roundedBorder).controlSize(.small)
        }
        Toggle("Put the maps on \(session.low)", isOn: $session.assign).toggleStyle(.checkbox).controlSize(.small)
        if let report = session.report {
            let percent = FloatingPointFormatStyle<Float>.Percent().precision(.fractionLength(1))
            note("Covered \(report.coverage.formatted(percent)) of the image; missed \(report.missed.formatted(percent)), overlapping \(report.overlap.formatted(percent)).")
            if let amount = report.heightAmount {
                note("Height: 0 and 1 are ±\((amount / 2).formatted(.number.precision(.significantDigits(3)))) m.")
            }
            note("Took \(report.seconds.total.formatted(.number.precision(.fractionLength(2)))) s for \(report.rays.formatted()) rays.")
            ForEach(Array(report.missedRegions.prefix(3).enumerated()), id: \.offset) { _, region in
                note("Missed \(region.texels) texels near UV \(region.low.x.formatted(.number.precision(.fractionLength(2)))), \(region.low.y.formatted(.number.precision(.fractionLength(2)))).")
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if let progress = session.progress {
            HStack(spacing: 8) {
                ProgressView(value: progress).controlSize(.small)
                Button(session.cancelling ? "Stopping" : "Cancel") { session.cancel() }.controlSize(.small).disabled(session.cancelling)
            }
        } else {
            HStack(spacing: 8) {
                if let estimate = session.estimate() {
                    let time = estimate.seconds < 0.1 ? "Under 0.1 s" : "About \(estimate.seconds.formatted(.number.precision(.fractionLength(1)))) s"
                    Text("\(time) · \(ByteCountFormatter.string(fromByteCount: Int64(estimate.bytes), countStyle: .memory))")
                        .font(.system(size: 11)).foregroundStyle(Ink.muted)
                }
                Spacer()
                Button("Bake") { session.start() }.controlSize(.regular).keyboardShortcut(.defaultAction)
                    .disabled(session.high.isEmpty || session.name.isEmpty)
            }
        }
    }
}
#endif
