#if os(macOS)
import SwiftUI
import Meridian

struct TriggerPanel: View {
    @ObservedObject var editor: Editor
    let volume: String
    @State private var leaving = false

    private var binding: TriggerBinding { editor.game.triggers[volume] ?? TriggerBinding() }
    private var action: TriggerAction { (leaving ? binding.exit : binding.enter) ?? TriggerAction() }

    private func change(_ edit: (inout TriggerAction) -> Void) {
        var current = action
        edit(&current)
        let next: TriggerAction? = current == TriggerAction() ? nil : current
        let rule = TriggerBinding(enter: leaving ? binding.enter : next, exit: leaving ? next : binding.exit, once: binding.once)
        editor.edit { try $0.setTrigger(rule.enter == nil && rule.exit == nil ? nil : rule, on: volume) }
    }

    var body: some View {
        GroupPanel("Player trigger", "sensor") {
            Picker("Crossing", selection: $leaving) {
                Text("On entry").tag(false)
                Text("On exit").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            TriggerActionFields(editor: editor, action: action, change: change)
            if editor.game.triggers[volume] != nil {
                Divider()
                Toggle("Run once", isOn: Binding(get: { binding.once }, set: { once in
                    let rule = TriggerBinding(enter: binding.enter, exit: binding.exit, once: once)
                    editor.edit { try $0.setTrigger(rule, on: volume) }
                })).controlSize(.small)
                Button("Clear entry and exit") { editor.edit { try $0.setTrigger(nil, on: volume) } }.controlSize(.small)
            } else {
                Text("Pick an action above. Hide the sensor mesh to keep its volume invisible during play.")
                    .foregroundStyle(Ink.muted).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct TriggerActionFields: View {
    let editor: Editor
    let action: TriggerAction
    let change: ((inout TriggerAction) -> Void) -> Void

    var body: some View {
        let ids = editor.game.entities.keys.sorted()
        choice("Show", value: action.show, options: ids.filter { $0 != action.hide }) { id in change { $0.show = id } }
        choice("Hide", value: action.hide, options: ids.filter { $0 != action.show }) { id in change { $0.hide = id } }
        choice("Play sound", value: action.sound, options: editor.soundKeys) { id in change { $0.sound = id } }
        choice("Sequence", value: action.cutscene, options: editor.game.cutscenes.keys.sorted()) { id in
            change { $0.cutscene = id }
        }
        let movers = editor.game.entities.values.filter {
            $0.body?.kind == .kinematic && $0.parent == nil && $0.velocity == .zero
        }.map(\.id).sorted()
        choice("Move", value: action.slide?.target, options: movers) { id in
            let target = id.flatMap { editor.game.entities[$0] }
            change { $0.slide = target.map { Slide(target: $0.id, to: $0.position, duration: 60) } }
        }.help("Select a stationary kinematic root, such as a door or lift.")
        if let slide = action.slide {
            vector("End · m", slide.to) { axis, v in change { $0.slide?.to[axis] = v } }
            number("Duration · s", Double(slide.duration) / 60) { seconds in
                guard let ticks = Int(exactly: (seconds * 60).rounded()), (1...216000).contains(ticks) else {
                    editor.message = "Choose a duration from one frame to one hour."
                    return
                }
                change { $0.slide?.duration = ticks }
            }
        }
    }
}
#endif
