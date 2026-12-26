import DesktopHost
import Foundation
import Meridian

struct LaunchOptions {
    var scene: URL?
    var headless = false
    var smoke: URL?

    init(_ args: [String]) throws {
        var args = args.makeIterator()
        while let option = args.next() {
            switch option {
            case "--scene", "--project":
                guard let path = args.next(), scene == nil else { throw StudioIssue("Supply one scene or project path.") }
                scene = URL(fileURLWithPath: path)
            case "--smoke":
                guard let path = args.next() else { throw StudioIssue("--smoke needs a new PNG path.") }
                smoke = URL(fileURLWithPath: path)
            case "--verify": headless = true
            case "--new": break
            default: throw StudioIssue("Usage: meridian-studio-desktop [--project PATH | --scene PATH | --new] [--verify | --smoke OUTPUT.png]")
            }
        }
        guard !headless || smoke == nil else { throw StudioIssue("Use --verify or --smoke separately.") }
    }
}

/// Check an actual command path without a display server or a writable input.
/// Copy the scene with all its dependencies before editing the scratch scene.
func verify(_ input: URL?) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try StudioDocument(opening: input)
    let destination = directory.appendingPathComponent("check.scene.json")
    let editor = Workspace(source)
    let name = source.unique("StudioCheck")
    try source.add(mesh: "cube", name: name)
    try editor.request(.frame)
    try editor.request(.value("roughness", 0))
    editor.prompt?.type("0.33")
    try editor.submit()
    try editor.request(.undo)
    try editor.request(.redo)
    try source.save(to: destination)
    try editor.request(.open, file: destination)
    let doc = editor.doc
    guard doc.game.entities[name] != nil else { throw StudioIssue("New entity missing after reopen.") }
    doc.selection = name
    try editor.request(.frame)
    doc.pick(V2(repeating: 0.5), aspect: editor.viewport.aspect)
    guard doc.selection == name, doc.selected?.roughness == Float(0.33) else {
        throw StudioIssue("Pick or inspector round trip failed.")
    }
    try editor.request(.play)
    try doc.step(Input(), ticks: 1)
    doc.stop()
    let settings = try RenderSettings(width: 96, height: 64)
    let scene = doc.displayed.scene(indirect: false, from: doc.camera, aspect: settings.renderAspect)
    let frame = SoftwareRenderer().render(scene, settings: settings)
    guard !scene.draws.isEmpty, frame.pixels.contains(where: { $0.x > 0 || $0.y > 0 || $0.z > 0 }) else {
        throw StudioIssue("Editor scene did not render.")
    }
    var canvas = StudioCanvas(pixels: V2(1080, 720))
    canvas.layout(editor)
    print("Studio headless: edit, undo, redo, save, reopen, pick, step and stop OK. \(scene.draws.count) draws, \(canvas.hud.strokes.count) UI strokes")
}

@main
struct StudioApp {
    static func main() {
        do {
            let options = try LaunchOptions(Array(CommandLine.arguments.dropFirst()))
            if options.headless { return try verify(options.scene) }
            let editor = try Workspace(StudioDocument(opening: options.scene))
            try withWindow(title: "Meridian Studio", width: 1280, height: 800, hidden: options.smoke != nil) {
                try studio(window: $0, editor: editor, smoke: options.smoke)
            }
        } catch {
            FileHandle.standardError.write(Data("meridian-studio-desktop: \(error)\n".utf8))
            exit(1)
        }
    }
}
