#if os(macOS)
import SwiftUI
import Meridian

extension Editor {
    /// Look through the selected camera, or the first, or back through the free view.
    func toggleLookThrough() {
        if shots.camera != nil { lookThrough(nil) } else { lookThrough(cameraEntity?.id ?? game.cameraIDs.first) }
    }
}

/// Stage bar controls: which camera the view looks through, and the lock.
struct CameraBar: View {
    @ObservedObject var editor: Editor

    var body: some View {
        if !editor.game.cameraIDs.isEmpty || editor.posing {
            Divider().frame(height: 16).padding(.horizontal, 6)
            Menu {
                Button("Free View") { editor.lookThrough(nil) }
                ForEach(editor.game.cameraIDs, id: \.self) { id in Button(id) { editor.lookThrough(id) } }
            } label: {
                Label(editor.shots.camera ?? "Free view", systemImage: editor.shots.camera == nil ? "video.slash" : "video.fill")
                    .foregroundStyle(editor.shots.camera == nil ? Ink.muted : Ink.mint)
            }.menuStyle(.borderlessButton).fixedSize().help("Look through a camera  ⌥⌘C")
            GlyphButton(editor.shots.lockToView ? "lock.fill" : "lock.open", "Lock camera to view: navigation flies the camera you look through",
                        active: editor.shots.lockToView) { editor.shots.lockToView.toggle() }
        }
    }
}

/// Header toggles for the shot list and the edit.
struct ShotButtons: View {
    @ObservedObject var editor: Editor

    var body: some View {
        GlyphButton("rectangle.stack", "Shots", active: editor.shots.showingShots) { editor.shots.showingShots.toggle() }
        GlyphButton("film", "Edit", active: editor.shots.showingEdit) {
            editor.shots.showingEdit.toggle()
            if editor.shots.showingEdit, editor.shots.edit == nil { editor.shots.edit = editor.game.edits.keys.sorted().first }
            if !editor.shots.showingEdit { editor.stopEditPlayback() }
        }
    }
}
#endif
