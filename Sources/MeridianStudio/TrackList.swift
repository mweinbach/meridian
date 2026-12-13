#if os(macOS)
import AppKit
import Meridian
import SwiftUI

extension ChannelInk {
    static let extra = [Ink.gold, Color(red: 0.78, green: 0.58, blue: 1)]

    static func color(_ lane: KeyLane, in doc: TimelineDocument) -> Color {
        guard let c = index(lane, in: doc) else { return Ink.gold }
        return c < 3 ? Ink.axes[c] : extra[(c - 3) % extra.count]
    }
}

/// Track names beside the dope sheet or graph, scrolled with the dope sheet.
struct TrackList: View {
    @ObservedObject var editor: Editor
    let doc: TimelineDocument
    let rows: [TimelineRow]
    let scroll: Double

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Tracks").panelHeading()
                Spacer()
                if !editor.timeline.rows.isEmpty {
                    Button("Show all") { editor.timeline.rows = [] }.buttonStyle(.plain).font(.system(size: 10))
                        .foregroundStyle(Ink.mint).help("The graph shows the picked tracks; clear the pick")
                }
            }.padding(.horizontal, 10).frame(height: DopeLayout.ruler).background(Ink.inset)
            GeometryReader { _ in
                VStack(spacing: 0) {
                    ForEach(rows, id: \.id) { row in line(row).frame(height: DopeLayout.rowHeight) }
                    if rows.isEmpty {
                        Text(editor.timeline.loop == nil ? "Select an object and press I to key it." : "Key an object to start this loop.")
                            .foregroundStyle(Ink.muted).font(.system(size: 11)).padding(10)
                    }
                }.offset(y: -scroll)
            }.clipped()
        }
    }

    private func line(_ row: TimelineRow) -> some View {
        let state = editor.timeline, picked = state.rows.contains(row.id)
        return HStack(spacing: 4) {
            Color.clear.frame(width: Double(row.depth) * 12, height: 1)
            if row.expandable {
                Button { toggleExpanded(row.id) } label: {
                    Image(systemName: row.expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold))
                        .frame(width: 12, height: 18).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Ink.muted).accessibilityLabel(row.expanded ? "Collapse" : "Expand")
            } else { Color.clear.frame(width: 12, height: 1) }
            if let lane = row.lanes.first, row.channel != nil, row.kind != .group {
                Circle().fill(ChannelInk.color(lane, in: doc)).frame(width: 7, height: 7)
            } else if !row.symbol.isEmpty {
                Image(systemName: row.symbol).font(.system(size: 10)).foregroundStyle(Ink.muted).frame(width: 14)
            }
            Text(row.title).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(row.kind == .group ? Ink.text : picked ? Ink.mint : Ink.text.opacity(0.85))
                .fontWeight(row.kind == .group ? .semibold : .regular)
            Spacer(minLength: 2)
            flags(row)
        }.font(.system(size: 11)).padding(.trailing, 6)
            .background(picked ? Ink.mint.opacity(0.1) : Color.clear)
            .contentShape(Rectangle())
            .onTapGesture { pick(row) }
            .contextMenu { menu(row) }
    }

    @ViewBuilder private func flags(_ row: TimelineRow) -> some View {
        let state = editor.timeline
        if state.mode == .graph, row.kind != .group {
            let lanes = row.lanes.filter { $0.track != nil }
            if !lanes.isEmpty {
                let hidden = lanes.allSatisfy(state.hidden.contains)
                small(hidden ? "eye.slash" : "eye", hidden ? "Show curve" : "Hide curve", on: !hidden) {
                    if hidden { editor.timeline.hidden.subtract(lanes) } else { editor.timeline.hidden.formUnion(lanes) }
                }
            }
        }
        if let id = row.trackID, row.kind != .group, row.depth < 2 {
            small(state.muted.contains(id) ? "speaker.slash" : "speaker.wave.1", "Mute in previews",
                  on: state.muted.contains(id), tint: Ink.gold) { editor.toggle(\.muted, id) }
            small("s.circle", "Solo in previews", on: state.soloed.contains(id)) { editor.toggle(\.soloed, id) }
            small(state.locked.contains(id) ? "lock" : "lock.open", "Lock against edits",
                  on: state.locked.contains(id), tint: Ink.gold) { editor.toggle(\.locked, id) }
        }
    }

    private func small(_ symbol: String, _ hint: String, on: Bool, tint: Color = Ink.mint,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9.5)).foregroundStyle(on ? tint : Ink.muted.opacity(0.55))
                .frame(width: 16, height: 18).contentShape(Rectangle())
        }.buttonStyle(.plain).help(hint).accessibilityLabel(hint).accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func menu(_ row: TimelineRow) -> some View {
        Button("Select keys") {
            editor.timeline.selection = Set(row.lanes.flatMap { lane in doc.ticks(in: lane).map { KeyRef(lane: lane, tick: $0) } })
        }
        if editor.timeline.loop == nil, let lane = row.lanes.first, row.kind == .lane {
            switch lane {
            case .camera, .actor: Button("Convert to curves") { editor.convertToCurves(lane) }
            default: EmptyView()
            }
        }
    }

    private func toggleExpanded(_ id: String) {
        if editor.timeline.expanded.remove(id) == nil { editor.timeline.expanded.insert(id) }
    }

    private func pick(_ row: TimelineRow) {
        if NSEvent.modifierFlags.contains(.shift) {
            if editor.timeline.rows.remove(row.id) == nil { editor.timeline.rows.insert(row.id) }
        } else { editor.timeline.rows = editor.timeline.rows == [row.id] ? [] : [row.id] }
    }
}
#endif
