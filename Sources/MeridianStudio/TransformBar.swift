#if os(macOS)
import Meridian
import SwiftUI

/// Pivot, orientation and snapping controls beside the tool buttons.
struct TransformBar: View {
    @ObservedObject var editor: Editor

    var body: some View {
        HStack(spacing: 3) {
            Menu {
                Picker("Pivot", selection: $editor.pivot) {
                    ForEach(PivotMode.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
                }.pickerStyle(.inline)
                Divider()
                Button("Cursor to Selection", action: editor.cursorToSelection).disabled(editor.transformPivot == nil)
                Button("Cursor to World Origin") { editor.cursor3D = .zero }
            } label: { Image(systemName: editor.pivot.icon) }
                .menuStyle(.borderlessButton).fixedSize().help("Transform pivot · \(editor.pivot.rawValue)  (⇧-right-click places the 3D cursor)")
            Menu {
                Picker("Orientation", selection: $editor.orientation) {
                    ForEach(TransformOrientation.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
            } label: { Text(editor.orientation.rawValue).frame(minWidth: 34) }
                .menuStyle(.borderlessButton).fixedSize().help("Gizmo and axis-lock orientation")
            GlyphButton("grid", "Increment snap · \(steps)  (Shift inverts)", active: editor.snapping.increments) {
                editor.snapping.increments.toggle()
            }
            Menu {
                Section("Snap moves to") {
                    ForEach(SnapTarget.allCases) { target in
                        Toggle(isOn: Binding(get: { editor.snapping.targets.contains(target) }, set: { on in
                            if on { editor.snapping.targets.insert(target) } else { editor.snapping.targets.remove(target) }
                        })) { Label(target.rawValue, systemImage: target.icon) }
                            .disabled(target == .terrain && !editor.game.terrainEnabled)
                    }
                    Toggle("Align rotation to surface", isOn: $editor.snapping.alignToNormal)
                }
                Section("Increments") {
                    stepMenu("Move", values: [0.01, 0.05, 0.1, 0.25, 0.5, 1, 2], unit: "m", value: $editor.snapping.move)
                    stepMenu("Rotate", values: [1, 5, 10, 15, 30, 45, 90], unit: "°", value: $editor.snapping.rotateDegrees)
                    stepMenu("Scale", values: [0.01, 0.05, 0.1, 0.25, 0.5], unit: "×", value: $editor.snapping.scale)
                    stepMenu("Grid", values: [0.1, 0.25, 0.5, 1, 2, 5, 10], unit: "m", value: $editor.snapping.grid)
                }
            } label: {
                Image(systemName: editor.snapping.targets.isEmpty ? "magnet" : "magnet.fill")
                    .foregroundStyle(editor.snapping.targets.isEmpty ? Ink.muted : Ink.mint)
            }.menuStyle(.borderlessButton).fixedSize().help(targetsHint)
        }
    }

    private var steps: String {
        let s = editor.snapping
        return String(format: "%g m / %g° / %g×", s.move, s.rotateDegrees, s.scale)
    }

    private var targetsHint: String {
        let names = SnapTarget.allCases.filter(editor.snapping.targets.contains).map(\.rawValue)
        return names.isEmpty ? "Snap moves to geometry" : "Snapping to " + names.joined(separator: ", ")
    }

    private func stepMenu(_ title: String, values: [Double], unit: String, value: Binding<Double>) -> some View {
        Picker("\(title) · \(String(format: "%g", value.wrappedValue)) \(unit)", selection: value) {
            ForEach(values, id: \.self) { Text("\(String(format: "%g", $0)) \(unit)").tag($0) }
        }
    }
}

/// Every step in the history, oldest first. Choosing one undoes or redoes to just after it.
struct HistoryList: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let undone = editor.history.undo, pending = editor.history.redo.reversed()
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("History").panelHeading()
                Spacer()
                Text("\(undone.count + pending.count) steps · \(ByteCountFormatter.string(fromByteCount: Int64(editor.history.footprint), countStyle: .memory))")
                    .font(.system(size: 10)).foregroundStyle(Ink.muted)
            }.padding(.horizontal, 12).frame(height: 32)
            Divider()
            if let notice = editor.historyNotice {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "clock.badge.exclamationmark").foregroundStyle(Ink.gold).font(.system(size: 11))
                    Text(notice).font(.system(size: 10.5)).foregroundStyle(Ink.gold).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { editor.historyNotice = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.muted)
                    }.buttonStyle(.plain).help("Dismiss notice")
                }.padding(.horizontal, 10).padding(.vertical, 6).background(Ink.gold.opacity(0.08))
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        row("Opened scene", index: 0, applied: true, compact: true)
                        ForEach(Array(undone.enumerated()), id: \.offset) { i, record in
                            row(record.label, index: i + 1, applied: true, compact: record.isCompact)
                        }
                        ForEach(Array(pending.enumerated()), id: \.offset) { i, record in
                            row(record.label, index: undone.count + i + 1, applied: false, compact: record.isCompact)
                        }
                    }.padding(6)
                }.onAppear { proxy.scrollTo(undone.count, anchor: .center) }
            }
        }.frame(width: 260, height: 320).background(Ink.surface).foregroundStyle(Ink.text)
    }

    private func row(_ label: String, index: Int, applied: Bool, compact: Bool) -> some View {
        let current = index == editor.history.undo.count
        return Button { editor.jump(toUndoCount: index) } label: {
            HStack(spacing: 7) {
                Image(systemName: current ? "arrowtriangle.right.fill" : compact ? "circle.fill" : "square.stack.3d.up.fill")
                    .font(.system(size: current ? 8 : 5)).frame(width: 12)
                    .help(compact ? "Stored as object changes" : "Stored as a scene image")
                Text(label).lineLimit(1)
                Spacer(minLength: 0)
                let marks = editor.history.checkpointLabels(at: index)
                if !marks.isEmpty {
                    Text(marks.joined(separator: ", ")).font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.gold)
                        .padding(.horizontal, 4).padding(.vertical, 1).background(Ink.gold.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
                        .lineLimit(1)
                }
            }.font(.system(size: 11, weight: current ? .semibold : .regular))
                .foregroundStyle(current ? Ink.mint : applied ? Ink.text : Ink.muted.opacity(0.7))
                .padding(.horizontal, 8).frame(height: 22)
                .background(current ? Ink.mint.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).id(index)
    }
}
#endif
