import Foundation

extension Game {
    /// Preview a solve without mutation. On apply, stage the edit on a fork
    /// and reproject through the final shot before committing. This catches
    /// constraints and drivers that would override the requested placement.
    @discardableResult
    public func solveCamera(_ plate: CameraPlate, in name: String, at tick: Int,
                            apply: Bool = false, maximumError: Double = 2) throws -> CameraCalibration {
        let source = try posed(sequence: name, at: tick)
        let solution = try plate.solve(from: source.viewCamera)
        guard apply else { return solution }
        guard maximumError.isFinite, maximumError >= 0, solution.maxPixels <= maximumError else {
            throw TrackError("Worst reprojection error \(solution.maxPixels) px exceeds \(maximumError) px. Check the matches.")
        }
        guard var sequence = cutscenes[name] else { throw TrackError("No sequence named \(name)") }
        let take = source.currentShot
        let eye = take?.untrimmedPose(solution.camera) ?? solution.camera

        var tracks = sequence.tracks ?? []
        if let id = take?.camera {
            let local = try source.placingCamera(id, at: eye)
            guard let rig = source.presentedEntity(id)?.camera else { throw TrackError("Cannot pose camera \(id)") }
            let target = AnimationTarget.entity(id)
            func key(_ path: String, _ values: [Double]) {
                let key = PropertyTrack(target: target, path: path, keys: [(Double(tick), values)], interpolation: .linear)
                guard let i = tracks.firstIndex(where: { $0.target == target && $0.path == path }) else {
                    tracks.append(key)
                    return
                }
                for channel in values.indices {
                    tracks[i].channels[channel].setKey(key.channels[channel].keys[0])
                }
            }
            key("position", local.position.channels)
            let angles = [Double(local.yaw), Double(local.pitch ?? 0), Double(local.roll ?? 0)]
            if tracks.contains(where: { $0.target == target && $0.path == "rotation" }) {
                key("rotation", angles)
            } else {
                key("yaw", [angles[0]])
                key("pitch", [angles[1]])
                key("roll", [angles[2]])
            }
            if rig.focalLength != nil {
                let focal = CameraRig.focalLength(fovY: eye.fovY, sensorHeightMM: rig.gate)
                key("camera.focalLength", [Double(focal)])
            } else { key("camera.fovY", [Double(eye.fovY)]) }
            sequence.tracks = tracks
        } else {
            guard !tracks.contains(where: { $0.target == .camera && ["aim", "position", "yaw", "pitch", "roll", "fovY"].contains($0.path) }) else {
                throw TrackError("Camera tracks override director keys. Bind a rig or clear those tracks before applying.")
            }
            let base = source.keyedCamera(sequence, at: tick)
            let old = sequence.cameras.first { $0.tick == tick }
            let key = CameraKey(tick: tick, position: eye.position, yaw: eye.yaw, pitch: eye.pitch, fovY: eye.fovY,
                                roll: eye.roll, interpolation: old?.interpolation ?? .linear, lens: base.lens,
                                pinholeSensorHeightMM: base.pinholeSensorHeightMM)
            sequence.cameras.removeAll { $0.tick == tick }
            sequence.cameras.append(key)
            sequence.cameras.sort { $0.tick < $1.tick }
        }
        let copy = try fork()
        try copy.setCutscene(sequence, named: name)
        try copy.playCutscene(name)
        copy.step(ticks: tick)
        let final = copy.viewCamera
        let size = SIMD2<Double>(Double(plate.width), Double(plate.height))
        let aspect = Float(solution.optics.aspect)
        for i in plate.world.indices {
            guard let hit = final.project(plate.world[i], aspect: aspect) else {
                throw TrackError("Keying the camera clips landmark \(i)")
            }
            let error = SIMD2<Double>(hit.uv) * size - plate.pixels[i]
            guard hypot(error.x, error.y) <= maximumError else {
                throw TrackError("Staged landmark \(i) exceeds the error limit. Check rig constraints and animation.")
            }
        }
        try setCutscene(sequence, named: name)
        return solution
    }
}
