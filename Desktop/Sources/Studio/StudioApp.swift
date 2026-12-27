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
    try verifyAuthoring(in: directory)
    print("Studio headless: edit, undo, redo, save, reopen, pick, step and stop OK. \(scene.draws.count) draws, \(canvas.hud.strokes.count) UI strokes")
}

/// A small independent take keeps the render budget and expected keys fixed
/// even when --verify was asked to round-trip a larger project.
private func verifyAuthoring(in folder: URL) throws {
    let doc = try StudioDocument()
    doc.eye = Camera(position: D3(0, 0, 5))
    let editor = Workspace(doc)
    try doc.add(mesh: "cube", name: "Left")
    try editor.request(.panel(.mesh))
    try editor.request(.tool(.mesh(.extrude)))
    editor.prompt?.type("0.2")
    try editor.submit()
    let edited = try Surface(doc)
    guard edited.polygons.faceCount > 6 else { throw StudioIssue("Extrude did not create side faces.") }
    try doc.add(mesh: "cube", name: "Right")
    try doc.set("position", values: [2, 0, 0])
    try editor.request(.toggle("Left"))
    try doc.newSequence("Two")
    try editor.request(.key("position"))
    try doc.seek(6)
    try editor.request(.tool(.group(.move(0))))
    editor.prompt?.type("3")
    try editor.submit()
    try doc.undo()
    guard doc.members.count == 2, doc.keyTimes("position") == [0] else {
        throw StudioIssue("Group undo did not restore the selection and keys.")
    }
    try doc.undo(redo: true)
    doc.selection = "Left"
    try doc.seek(0)
    try editor.request(.panel(.curve))
    try editor.request(.tool(.curve(.shape(.constant))))
    try doc.seek(3)
    let scene = folder.appendingPathComponent("authoring.scene.json")
    try doc.save(to: scene)
    let reopened = try StudioDocument(opening: scene)
    reopened.selection = "Left"
    try reopened.choose("Two")
    try reopened.seek(3)
    guard reopened.shot?.tracks?.count == 6,
          reopened.displayed.presentedEntity("Left")?.position.x == 0,
          reopened.displayed.presentedEntity("Right")?.position.x == 3.5,
          reopened.selected?.mesh == doc.selected?.mesh else {
        throw StudioIssue("Group or curve did not survive the portable round trip.")
    }
    let workspace = Workspace(reopened)
    var canvas = StudioCanvas(pixels: V2(1080, 720))
    for panel in Panel.allCases {
        try workspace.request(.panel(panel))
        canvas.layout(workspace)
        guard canvas.hits.contains(where: { $0.1 == .panel(panel) }) else { throw StudioIssue("Missing panel hit target.") }
    }
    let job = try FilmJob(reopened, folder: folder.appendingPathComponent("Frames", isDirectory: true),
                          start: 0, ticks: 4, width: 96, height: 64)
    let result = try job.run(reopened.game.fork(suspendingGameplay: true))
    guard result.written == 2, reopened.tick == 3, !reopened.dirty else {
        throw StudioIssue("Frame job changed the document or wrote the wrong number of frames.")
    }
    for i in 0..<result.written {
        let url = job.folder.appendingPathComponent(job.plan.path(frame: i))
        let bytes = try Data(contentsOf: url)
        guard bytes.count > 32, bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
            throw StudioIssue("Invalid saved PNG at \(url.path)")
        }
    }
    print("Portable authoring OK. Mesh stack, keyed group, curve, scene reload and two 96 x 64 software PNGs.")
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
