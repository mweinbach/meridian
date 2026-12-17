import Foundation

extension Game {
    public var currentPreset: String? {
        environmentPresets.keys.sorted().first { environmentPresets[$0] == environment }
    }

    public func storeEnvironment(as name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160 else {
            throw SceneError.invalidSnapshot(reason: "An environment preset name must be nonblank and at most 160 characters")
        }
        guard environmentPresets.count < 128 || environmentPresets[name] != nil else {
            throw SceneError.invalidSnapshot(reason: "The scene already has 128 environment presets; remove one or reuse a name")
        }
        guard environment.isValid else { throw SceneError.invalidSnapshot(reason: "The current environment has a setting out of range, so it cannot be stored") }
        if let key = environment.skyLight?.map, environmentProbe(key) == nil { throw SceneError.missingAsset(key) }
        environmentPresets[name] = environment
    }

    public func applyEnvironment(named name: String) throws {
        guard let sky = environmentPresets[name] else { throw SceneError.missingAsset(name) }
        environment = sky
        // Presets explicitly reset accumulated surface water. Time, physics,
        // player progress and active camera tracks continue uninterrupted.
        surfaceWater = 0
        rainField = nil
    }

    public func removeEnvironment(named name: String) { environmentPresets[name] = nil }

    @discardableResult public func nextEnvironment() -> String? {
        // Several named snapshots may be visually identical. Only cycle the
        // first of each kind, or an alias can send the user back to the start.
        var names: [String] = []
        for key in environmentPresets.keys.sorted() {
            if !names.contains(where: { environmentPresets[$0] == environmentPresets[key] }) {
                names.append(key)
            }
        }
        guard !names.isEmpty else { return nil }
        let current = currentPreset.flatMap { names.firstIndex(of: $0) }
        let next = names[((current ?? -1) + 1) % names.count]
        try? applyEnvironment(named: next)
        return next
    }

    /// Settle secondary motion in the current pose for the opening shot.
    /// The director, rigid bodies, world clock, and audio cues do not advance.
    public func preRoll(ticks count: Int, liquids: Bool = true) throws {
        guard (1...3600).contains(count) else { throw SceneError.invalidSnapshot(reason: "preRoll ticks is \(count); use 1...3600") }
        for _ in 0..<count {
            advanceSecondaryMotion(liquids: liquids)
        }
    }
}
