#if os(macOS)
import AppKit
import Meridian

/// Camera entities in the editor: adding, looking through, flying with the
/// view, picking a focus target and framing. Every change is one undo step;
/// a flight is one gesture that ends a moment after navigation stops.
extension Editor {
    var cameraEntity: Entity? { entity?.camera == nil ? nil : entity }

    /// A 35 mm camera where the view is, looking the same way.
    func addCamera() {
        focusViewport()
        let view = game.camera
        var item = Entity(id: name("Camera"), position: view.position)
        item.yaw = view.yaw
        item.pitch = view.pitch == 0 ? nil : view.pitch
        item.roll = view.roll
        item.camera = view.orthographicHeight.map { CameraRig(orthographicHeight: $0) } ?? CameraRig(focalLength: 35)
        edit("Add \(item.id)") { game in
            try game.upsert(item)
            showingMission = false
            choose(.entity(item.id))
            tool = .move
        }
    }

    /// Look through a camera entity, or back through the free view with nil.
    func lookThrough(_ id: String?) {
        finishGesture()
        if let id, game.entities[id]?.camera != nil {
            if shots.camera == nil { shotCache.freeCamera = game.camera }
            shots.camera = id
        } else {
            if shots.camera != nil, let free = shotCache.freeCamera { game.camera = free }
            shotCache.freeCamera = nil
            shots.camera = nil
        }
        focusViewport()
    }

    /// The camera the view looks through: the chosen entity, or with the
    /// timeline's look-through the active shot's camera.
    var steeredCamera: String? {
        if let id = shots.camera { return game.entities[id]?.camera == nil ? nil : id }
        guard posing, timeline.lookThrough, let sequence else { return nil }
        let take = shots.pinned.flatMap { sequence.shot(named: $0) } ?? sequence.shotIndex(at: sequenceTick).map { sequence.shots![$0] }
        return take?.camera
    }

    /// Navigation while looking through: with the lock it moves the camera
    /// (keying it where the timeline animates it), without it the free view
    /// takes over from the camera's place. Returns true when handled.
    func steerCamera(_ view: Camera) -> Bool {
        guard !playing else { return false }
        if shots.camera != nil && !shots.lockToView {
            shotCache.freeCamera = nil
            shots.camera = nil
            return false
        }
        guard shots.lockToView else { return false }
        let take = shots.camera == nil ? stagedGame()?.currentShot : nil
        let view = take?.untrimmedPose(view) ?? view
        if let id = steeredCamera { fly(id, to: view); return true }
        guard posing, timeline.lookThrough else { return false }
        flyGesture {
            var values: [(target: AnimationTarget, path: String, value: [Double])] = [
                (.camera, "position", [view.position.x, view.position.y, view.position.z]),
                (.camera, "yaw", [Double(view.yaw)]), (.camera, "pitch", [Double(view.pitch)]),
                (.camera, "roll", [Double(view.roll ?? 0)])
            ]
            if let height = view.orthographicHeight { values.append((.camera, "orthographicHeight", [Double(height)])) }
            keyValues(values, label: "Fly camera")
        }
        return true
    }

    private func fly(_ id: String, to view: Camera) {
        guard let item = game.entities[id] else { return }
        let source = stagedGame() ?? game
        let parent = item.parent.flatMap { source.presentedEntity($0) }
        let placed: Entity
        do { placed = try source.placingCamera(id, at: view, parent: parent) } catch { report(error); return }
        flyGesture {
            let old = game.camera.orthographicHeight
            place(item, as: placed)
            if let height = view.orthographicHeight, let old, height != old,
               let current = source.cameraView(id)?.orthographicHeight {
                let span = current * (height / old)
                updateRig(id) { $0.orthographicHeight = min(Camera.heightRange.upperBound, max(Camera.heightRange.lowerBound, span)) }
            }
        }
    }

    /// Store or key a camera's transform, through the timeline when it animates it.
    func place(_ item: Entity, as placed: Entity) {
        let apply: (inout Entity) -> Void = {
            $0.position = placed.position
            $0.yaw = placed.yaw
            $0.pitch = placed.pitch
            $0.roll = placed.roll
        }
        if modifyKeyed(item, apply) { return }
        var next = item
        apply(&next)
        guard next != item else { return }
        edit("Move \(item.id)") { try $0.upsert(next) }
    }

    /// Fold continuous navigation into one undo step.
    private func flyGesture(_ change: () -> Void) {
        if pending == nil { beginGesture() }
        change()
        shotCache.flyEnd?.cancel()
        shotCache.flyEnd = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.finishGesture(label: "Fly camera")
        }
    }

    // MARK: Lens

    /// Change a camera's rig through the timeline's keying.
    func updateRig(_ id: String, label: String? = nil, _ change: (inout CameraRig) -> Void) {
        guard let item = game.entities[id], var rig = shown(item).camera else { return }
        change(&rig)
        if let problem = rig.problem { message = problem; return }
        if modifyKeyed(item, { $0.camera = rig }) { return }
        var next = item
        next.camera = rig
        guard next != item else { return }
        edit(label) { try $0.upsert(next) }
    }

    /// Switch between focal length and field of view, keeping the view.
    func setLensMode(_ id: String, focal: Bool) {
        updateRig(id, label: focal ? "Use focal length" : "Use field of view") { rig in
            let fov = rig.verticalFieldOfView
            if focal { rig.fovY = nil; rig.focalLength = CameraRig.focalLength(fovY: fov, sensorHeightMM: rig.gate) }
            else { rig.focalLength = nil; rig.fovY = fov }
        }
    }

    func pickFocusTarget(uv: V2, aspect: Float) {
        guard let id = shots.pickingFocus else { return }
        shots.pickingFocus = nil
        guard let hit = game.pick(uv: uv, aspect: aspect), hit != id else { return }
        updateRig(id, label: "Focus \(id) on \(hit)") { $0.focusTarget = hit; $0.focusDistance = nil }
    }

    // MARK: Framing

    /// The eye a camera entity presents at the playhead.
    func cameraEye(_ id: String) -> Camera? { (stagedGame() ?? game).cameraView(id) }

    /// Place a camera so `subjects` fill part of its frame, with the core's framing solver.
    func frame(_ subjects: [String], with id: String, fill: Double = 0.6) {
        let ids = subjects.filter { $0 != id }
        guard !ids.isEmpty else { message = "Select objects to frame as well as the camera (⇧-click them)."; return }
        guard let item = game.entities[id], let eye = cameraEye(id) else { return }
        let source = stagedGame() ?? game
        do {
            var framed = try source.framing(ids, fill: fill, from: eye, aspect: shots.guides.aspect)
            framed.roll = eye.roll
            let parent = item.parent.flatMap { source.presentedEntity($0) }
            let placed = try source.placingCamera(id, at: framed, parent: parent)
            finishGesture()
            beginGesture()
            place(item, as: placed)
            if let height = framed.orthographicHeight { updateRig(id) { $0.orthographicHeight = height } }
            if let distance = framed.lens?.focusDistance, let rig = game.entities[id]?.camera, rig.focusTarget == nil, rig.fStop != nil {
                updateRig(id) { $0.focusDistance = distance }
            }
            finishGesture(label: "Frame \(ids.count == 1 ? ids[0] : "\(ids.count) objects") with \(id)")
        } catch { report(error) }
    }

    /// Camera gizmos projected into the view, for picking them by their outline.
    func cameraOutlines(size: CGSize) -> [(id: String, points: [CGPoint])] {
        let source = stagedGame() ?? game, eye = game.camera
        return game.cameraIDs.flatMap { id -> [(id: String, points: [CGPoint])] in
            guard id != steeredCamera, pickable(id), let view = source.cameraView(id), let item = game.entities[id] else { return [] }
            let corners = CameraGuides.frustum(view, aspect: shots.guides.aspect, distance: CameraGuides.gizmoDistance(item.scale))
            if view.isOrthographic {
                let back = CameraGuides.frustum(view, aspect: shots.guides.aspect, distance: 0)
                let projected = (back + corners).map { CameraGuides.project($0, eye: eye, size: size) }
                let edges = [(0,1), (1,2), (2,3), (3,0), (4,5), (5,6), (6,7), (7,4), (0,4), (1,5), (2,6), (3,7)]
                // Each outline is closed by the hit tester. Keep each visible
                // edge separate to avoid picking diagonals across the box.
                return edges.compactMap { a, b in
                    guard let p = projected[a], let q = projected[b] else { return nil }
                    return (id, [p, q])
                }
            }
            let points = ([view.position] + corners).compactMap { CameraGuides.project($0, eye: eye, size: size) }
            guard points.count == 5 else { return [] }
            return [(id, [points[0], points[1], points[2], points[0], points[3], points[4]])]
        }
    }

    func cameraHit(_ point: CGPoint, size: CGSize) -> String? { CameraGuides.nearest(point, outlines: cameraOutlines(size: size)) }
}
#endif
