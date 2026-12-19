import Foundation

extension Entity {
    /// Inline fields `materialOverrides` may pin.
    public static let pinnableFields: Set<String> = ["metallic", "roughness"]

    static func validOverrides(_ fields: [String]) -> Bool {
        !fields.isEmpty && fields == Array(Set(fields)).sorted() && fields.allSatisfy(pinnableFields.contains)
    }

    /// Whether an inline field overrides a bound material even at its neutral value.
    public func pins(_ field: String) -> Bool { materialOverrides?.contains(field) == true }

    public mutating func pin(_ field: String, _ on: Bool) {
        guard Self.pinnableFields.contains(field) else { return }
        var fields = Set(materialOverrides ?? [])
        if on { fields.insert(field) } else { fields.remove(field) }
        materialOverrides = fields.isEmpty ? nil : fields.sorted()
    }
}

extension AnimationRegistry {
    public static func value(_ path: String, of material: VisualMaterial) -> [Double]? { materialPaths[path]?.read(material) }
    public static func set(_ values: [Double], _ path: String, on material: inout VisualMaterial) {
        materialPaths[path]?.apply(values, to: &material)
    }
}

extension Array where Element == PropertyTrack {
    var animatesMaterials: Bool { contains { $0.target.materialName != nil } }

    func apply(to library: inout [String: VisualMaterial], at time: Double) {
        for track in self {
            guard let name = track.target.materialName, var look = library[name],
                  let access = AnimationRegistry.materialPaths[track.path], let values = track.sample(at: time) else { continue }
            access.apply(values, to: &look)
            library[name] = look
        }
    }

    func renamingMaterial(_ old: String, to name: String) -> Self {
        map { track in
            var copy = track
            if track.target == .material(old) { copy.target = .material(name) }
            return copy
        }
    }

    func removingMaterial(_ name: String) -> Self { filter { $0.target != .material(name) } }
}

extension Cutscene {
    /// A library material as this sequence stages it at a tick.
    public func staging(_ material: VisualMaterial, named name: String, at tick: Double) -> VisualMaterial {
        var library = [name: material]
        tracks?.apply(to: &library, at: tick)
        return library[name] ?? material
    }
}

extension SceneLoop {
    public func staging(_ material: VisualMaterial, named name: String, at time: Double) -> VisualMaterial {
        var library = [name: material]
        tracks.apply(to: &library, at: time)
        return library[name] ?? material
    }
}

extension Game {
    /// The material library as presented now: loops in name order on the
    /// world clock, then the playing sequence's tracks. Like entity tracks
    /// this is visual only; physics and saved data use `visualMaterials`.
    public var presentedVisualMaterials: [String: VisualMaterial] {
        if let staged = driverStage?.materials { return staged }
        if !evaluatingDrivers && driverPlan.touchesMaterials {
            return withDriverStage { driverStage?.materials ?? basePresentedVisualMaterials }
        }
        return basePresentedVisualMaterials
    }

    private var basePresentedVisualMaterials: [String: VisualMaterial] {
        let shot = activeCutscene?.tracks
        guard !assets.materials.isEmpty, !animations.isEmpty || shot?.animatesMaterials == true else { return assets.materials }
        var library = assets.materials
        for loop in orderedLoops where loop.tracks.animatesMaterials {
            loop.tracks.apply(to: &library, at: loop.time(at: Double(tick)))
        }
        if let shot, let t = playback?.tick { shot.apply(to: &library, at: Double(t)) }
        return library
    }

    /// Whether any sequence or loop animates a library material.
    public func materialIsAnimated(_ name: String) -> Bool {
        cutscenes.values.contains { $0.tracks?.contains { $0.target == .material(name) } == true }
            || animations.values.contains { $0.tracks.contains { $0.target == .material(name) } }
    }

    /// Point every sequence and loop track at a renamed material.
    func renameMaterialTracks(_ old: String, to name: String) {
        for (key, shot) in cutscenes where shot.tracks?.contains(where: { $0.target == .material(old) }) == true {
            var next = shot
            next.tracks = shot.tracks?.renamingMaterial(old, to: name)
            cutscenes[key] = next
        }
        for (key, loop) in animations where loop.tracks.contains(where: { $0.target == .material(old) }) {
            var next = loop
            next.tracks = loop.tracks.renamingMaterial(old, to: name)
            animations[key] = next
        }
        renameDriverMaterial(old, to: name)
    }

    /// Drop a deleted material's tracks. A loop left without tracks is removed.
    func removeMaterialTracks(_ name: String) {
        for (key, shot) in cutscenes where shot.tracks?.contains(where: { $0.target == .material(name) }) == true {
            var next = shot
            next.tracks = shot.tracks?.removingMaterial(name)
            if next.tracks?.isEmpty == true { next.tracks = nil }
            cutscenes[key] = next
        }
        for (key, loop) in animations where loop.tracks.contains(where: { $0.target == .material(name) }) {
            var next = loop
            next.tracks = loop.tracks.removingMaterial(name)
            animations[key] = next.tracks.isEmpty ? nil : next
        }
        removeDriverMaterial(name)
    }
}
