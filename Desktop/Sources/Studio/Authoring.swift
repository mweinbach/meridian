import Foundation
import Meridian

enum Panel: String, CaseIterable {
    case object, mesh, curve, pose, film
}

enum ToolAction: Equatable {
    case group(GroupOperation)
    case face(Int), faceIndex, mesh(MeshAction)
    case property(String), channel(Int), curve(CurveAction)
    case jumpToKey(Int)
    case joint(Int), findJoint, pose(PoseChannel), clearPose(PoseChannel)
    case cameraKey, clipRange, resolution, rate, format, saveFrames, stopFrames
    case reviewCamera
}

/// Inspector state is local to a workspace. Avoid rebuilding a polygon cage
/// or evaluating an entire skeleton every time SDL repaints a window.
struct Authoring {
    var panel = Panel.object
    var face = 0, channel = 0, joint = 0
    var start = 0, ticks = 60, width = 640, height = 360, fps = 30
    var exr = false
    var review = false
    var surface: Surface?
    var joints = [JointInfo]()
    var hint = ""
    private var id: String?
    private var version: UUID?
    private var active: Panel?
    private var tick = 0
    private var sequence: String?

    mutating func refresh(_ doc: StudioDocument) {
        let single = doc.members.count == 1 ? doc.selection : nil
        guard single != id || version != doc.version || active != panel || sequence != doc.sequence ||
                (panel == .pose && tick != doc.tick) else { return }
        if single != id { face = 0; joint = 0; channel = 0 }
        if sequence != doc.sequence {
            review = false
            start = 0
            ticks = min(60, doc.lastTick + 1)
        }
        id = single
        version = doc.version
        active = panel
        sequence = doc.sequence
        tick = doc.tick
        surface = nil
        joints = []
        hint = ""
        guard let single else { return }
        do {
            switch panel {
            case .mesh:
                surface = try Surface(doc)
                face = min(face, max(0, (surface?.polygons.faceCount ?? 0) - 1))
            case .pose:
                joints = try doc.game.joints(of: single, sequence: sequence, tick: sequence == nil ? nil : tick)
                joint = min(joint, max(0, joints.count - 1))
            default: break
            }
        } catch { hint = String(describing: error) }
    }

    var currentJoint: JointInfo? { joints.indices.contains(joint) ? joints[joint] : nil }
    var range: String { "\(start) \(ticks)" }
    var resolution: String { "\(width) \(height)" }
}

extension Workspace {
    func author(_ action: ToolAction, value: String? = nil) throws {
        tools.refresh(doc)
        func field(_ title: String, _ initial: String) {
            text(.tool(action), title, initial)
        }
        func pair() throws -> (Int, Int) {
            let words = (value ?? "").split(separator: " ")
            guard words.count == 2, let a = Int(words[0]), let b = Int(words[1]) else {
                throw StudioIssue("Enter two whole numbers separated by a space.")
            }
            return (a, b)
        }
        switch action {
        case .group(let operation):
            if operation == .key {
                try doc.transform(.key, by: 0)
                property = "position"
                status = "Keyed group transforms at tick \(doc.tick)"
                return
            }
            guard let value else { return field(operation.title, operation == .scale ? "1" : "0") }
            guard let amount = Double(value) else { throw StudioIssue("Enter a number.") }
            try doc.transform(operation, by: amount)
            status = "Transformed \(doc.members.count) selected objects at \(doc.sequence ?? "Base")"
        case .face(let direction):
            guard let count = tools.surface?.polygons.faceCount, count > 0 else { throw StudioIssue("No faces.") }
            tools.face = (tools.face + direction + count) % count
        case .faceIndex:
            guard let value else { return field("Face number, starting at zero", String(tools.face)) }
            guard let i = Int(value), i >= 0, i < (tools.surface?.polygons.faceCount ?? 0) else {
                throw StudioIssue("Enter an existing face number.")
            }
            tools.face = i
        case .mesh(let action):
            var amount: Float = 0
            if action == .extrude || action == .inset {
                guard let value else { return field("Distance on face \(tools.face) in local units", "0.1") }
                guard let distance = Float(value) else { throw StudioIssue("Enter a distance.") }
                amount = distance
            }
            try doc.model(action, face: tools.face, amount: amount)
            status = "Updated mesh stack. Ctrl Z to undo."
        case .property(let path): property = path; tools.channel = 0
        case .channel(let c): tools.channel = c
        case .jumpToKey(let tick): try doc.seek(tick)
        case .curve(let change):
            guard let key = doc.curveKey(property, channel: tools.channel) else {
                throw StudioIssue("Seek a key on this channel first.")
            }
            if change == .incoming || change == .outgoing {
                let incoming = change == .incoming
                guard let value else {
                    let handle = incoming ? key.inHandle : key.outHandle
                    let heading = incoming ? "In handle   /   negative ticks and value delta" : "Out handle   /   positive ticks and value delta"
                    return field(heading, handle.map { "\($0.ticks) \($0.value)" } ?? (incoming ? "-1 0" : "1 0"))
                }
                let words = value.split(separator: " ")
                guard words.count == 2, let time = Double(words[0]), let delta = Double(words[1]) else {
                    throw StudioIssue("Enter two numbers separated by a space.")
                }
                try doc.changeCurve(change, path: property, channel: tools.channel,
                                    handle: CurveHandle(ticks: time, value: delta))
                return
            }
            if change == .value && value == nil { return field("Channel value", String(key.value)) }
            if change == .move && value == nil { return field("Move keys at this tick to", String(doc.tick)) }
            try doc.changeCurve(change, path: property, channel: tools.channel, number: value.flatMap { Double($0) })
        case .joint(let direction):
            guard !tools.joints.isEmpty else { throw StudioIssue("Select a skinned actor.") }
            tools.joint = (tools.joint + direction + tools.joints.count) % tools.joints.count
        case .findJoint:
            guard let value else { return field("Joint name or part of a name", tools.currentJoint?.name ?? "") }
            let matches = tools.joints.indices.filter { tools.joints[$0].name.localizedCaseInsensitiveContains(value) }
            guard let i = matches.first(where: { tools.joints[$0].name == value }) ?? matches.first else {
                throw StudioIssue("No matching joint.")
            }
            tools.joint = i
        case .pose(let channel), .clearPose(let channel):
            guard let joint = tools.currentJoint else { throw StudioIssue("Choose a joint on a skinned model.") }
            let remove = action == .clearPose(channel)
            let current = joint.values(for: channel)
            let title = channel == .rotation ? "Yaw pitch roll in radians" : channel.rawValue + " X Y Z"
            if !remove && value == nil { return field(title + "  /  space separated", current.map { String($0) }.joined(separator: " ")) }
            let values = value?.split(separator: " ").compactMap { Double($0) } ?? current
            guard value == nil || value?.split(separator: " ").count == 3 else { throw StudioIssue("Enter three numbers.") }
            try doc.poseJoint(joint.name, channel: channel, values: values, remove: remove)
            status = "\(remove ? "Removed" : "Set") \(joint.name) \(channel.rawValue) key"
        case .cameraKey:
            try doc.keyCamera()
            status = "Camera keyed at tick \(doc.tick)"
        case .reviewCamera:
            tools.review.toggle()
            status = tools.review ? "Looking through the take camera. Scrub to check framing." : "Free view. Navigate and key the camera."
        case .clipRange:
            guard value != nil else { return field("First tick and tick count, separated by a space", tools.range) }
            let (start, count) = try pair()
            guard (0...doc.lastTick).contains(start), (1...600).contains(count), count <= doc.lastTick - start + 1 else {
                throw StudioIssue("Use 1-600 ticks inside the take.")
            }
            tools.start = start
            tools.ticks = count
        case .resolution:
            guard value != nil else { return field("Frame width and height, separated by a space", tools.resolution) }
            let (w, h) = try pair()
            guard (64...1920).contains(w), (64...1080).contains(h) else { throw StudioIssue("Use 64-1920 x 64-1080 pixels.") }
            tools.width = w
            tools.height = h
        case .rate: tools.fps = tools.fps == 30 ? 60 : tools.fps == 60 ? 24 : 30
        case .format: tools.exr.toggle()
        case .saveFrames:
            guard let value else { return field("Save numbered \(tools.exr ? "EXR" : "PNG") frames in a new folder", "Frames") }
            guard !value.isEmpty else { throw StudioIssue("Enter a new folder path.") }
            let folder = URL(fileURLWithPath: value, relativeTo: doc.root).standardizedFileURL
            let job = try FilmJob(doc, folder: folder, start: tools.start, ticks: tools.ticks, width: tools.width,
                                  height: tools.height, fps: tools.fps, exr: tools.exr)
            try startFilm(job)
        case .stopFrames: export?.worker.cancel()
        }
    }
}

extension JointInfo {
    func values(for channel: PoseChannel) -> [Double] {
        switch channel {
        case .rotation: offset.rotation
        case .translation: offset.translation
        case .scale: offset.scale
        }
    }
}
