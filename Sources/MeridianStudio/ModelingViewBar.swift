#if os(macOS)
import Meridian
import SwiftUI

/// Where a workspace keeps the modeling view of its Studio: beside its
/// captures, never in a scene. There is no file while the view is the
/// plain scene view.
enum ModelingViewFile {
    static func url(in root: URL) -> URL { root.appendingPathComponent(".meridian/modeling-view.json") }

    /// The saved view, or nil where none is saved or the file does not hold one.
    static func read(in root: URL) -> ModelingView? {
        guard let data = try? Data(contentsOf: url(in: root)) else { return nil }
        return try? JSONDecoder().decode(ModelingView.self, from: data)
    }

    static func write(_ view: ModelingView, in root: URL) throws {
        let file = url(in: root)
        if view == ModelingView() {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(view)
        guard (try? Data(contentsOf: file)) != data else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }
}

extension Editor {
    /// The view changed: keep it with the workspace and draw again.
    func modelingViewChanged() {
        do { try ModelingViewFile.write(modelingView, in: root) } catch { report(error) }
        invalidate()
    }

    /// Puts the view on the selected object of the game about to be drawn
    /// and takes it off every other, so it follows the selection and is
    /// gone while the game plays. Rings and planes a tool laid on an
    /// object stay where they are.
    func showModelingView(in shown: Game) {
        let target = playing ? nil : entity?.id
        for id in shown.modelingDisplayed where id != target { show(ModelingView(), on: id, in: shown) }
        if let target { show(modelingView, on: target, in: shown) }
    }

    private func show(_ view: ModelingView, on id: String, in shown: Game) {
        var display = shown.modelingDisplay(for: id) ?? ModelingDisplay()
        guard display.view != view else { return }
        display.view = view
        shown.display(view.isScene && display.rings.isEmpty && display.planes.isEmpty ? nil : display, for: id)
    }
}

/// How the selected object is shaded while modeling, in the stage bar: the
/// scene's lights, clay, a matcap or a checking view, with polygon edges
/// and cavity over any of them. The same `ModelingView` an agent passes to
/// `previewAsset`.
struct ModelingViewBar: View {
    @ObservedObject var editor: Editor

    static let looks: [(look: Matcap, name: String)] = [
        (.clay, "Clay"), (.redWax, "Red wax"), (.pearl, "Pearl"), (.darkMetal, "Dark metal"), (.chrome, "Chrome"),
        (.zebra, "Zebra stripes"),
    ]
    static let symbols = (scene: "sun.max", clay: "circle.lefthalf.filled", more: "circle.hexagongrid.fill",
                          wire: "square.grid.3x3", cavity: "mountain.2")

    var body: some View {
        let view = editor.modelingView, picked = view.shading != .scene && view.shading != .clay
        Group {
            HStack(spacing: 2) {
                GlyphButton(Self.symbols.scene, "Shade with the scene's lights", active: view.shading == .scene) {
                    editor.modelingView.shading = .scene
                }
                GlyphButton(Self.symbols.clay, "Clay: one grey surface under a fixed light", active: view.shading == .clay) {
                    editor.modelingView.shading = .clay
                }
                Menu {
                    Section("Matcap") {
                        ForEach(Self.looks, id: \.look) { look, name in
                            item(name, on: view.shading == .matcap && view.matcap == look) {
                                editor.modelingView = Self.choosing(look, in: view)
                            }
                        }
                    }
                    Section("Check") {
                        item("Normals", on: view.shading == .normals) { editor.modelingView.shading = .normals }
                        item("UV checker", on: view.shading == .uvCheck) { editor.modelingView.shading = .uvCheck }
                    }
                    Divider()
                    item("Flat facets", on: view.flat) { editor.modelingView.flat.toggle() }
                } label: {
                    Image(systemName: Self.symbols.more).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(picked ? Ink.mint : Ink.muted).frame(width: 28, height: 26)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Matcap looks, normals, UV checker and flat facets").accessibilityLabel("Matcap and checking views")
            }.padding(2).well()
            GlyphButton(Self.symbols.wire, "Polygon edges over the surface", active: view.wireframe) {
                editor.modelingView.wireframe.toggle()
            }
            GlyphButton(Self.symbols.cavity, "Cavity: darker creases and lighter ridges", active: view.cavity > 0) {
                editor.modelingView.cavity = view.cavity > 0 ? 0 : 1
            }
            if view.cavity > 0 {
                Slider(value: $editor.modelingView.cavity, in: 0.1...ModelingView.cavityRange.upperBound).frame(width: 52)
                    .controlSize(.mini).help("Cavity strength")
            }
        }.disabled(editor.entity == nil).opacity(editor.viewportRender.mode == .pathTrace ? 0.55 : 1)
    }

    /// The view with a matcap look chosen: the look and the shading that shows it.
    static func choosing(_ look: Matcap, in view: ModelingView) -> ModelingView {
        var view = view
        view.shading = .matcap
        view.matcap = look
        return view
    }

    private func item(_ name: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if on { Label(name, systemImage: "checkmark") } else { Text(name) }
        }
    }
}
#endif
