import Foundation
import Meridian

/// What generateEnvironment and captureEnvironment return.
struct EnvironmentResult: Encodable {
    struct Sunlight: Encodable {
        let sunDirection, sunColor: V3
    }
    let name, path: String
    let width, height, fileBytes: Int
    let seconds: Double
    let report: EnvironmentReport
    /// Ready to merge into the environment operation.
    let skyLight: [String: String]
    /// The sun as environment.sunDirection and sunColor, for raster renders.
    let sunlight: Sunlight?
}

/// What generateEnvironment returns with previewOnly.
struct EnvironmentEstimate: Encodable {
    let name, path: String
    let previewOnly = true
    let width, height: Int
    /// Upper bound on the file before compression.
    let fileBytes: Int
    /// CPU memory for the loaded panorama and its mip chain.
    let residentBytes: Int
    let estimatedSeconds: Double
    /// Measured on the 256-wide trial; brightness does not depend on size.
    let preview: EnvironmentReport
}

extension AgentSession {
    func environmentCommand(_ op: String, _ a: Arguments) throws -> any Encodable {
        op == "generateEnvironment" ? try generateEnvironment(a) : try captureEnvironment(a)
    }

    private func environmentFile(_ a: Arguments, name: String) throws -> (path: String, exr: Bool, type: EXRPixelType?) {
        try checkKey(name, kind: "environment")
        let path = try expanded(a.string("path", default: "@environments/" + name + ".hdr"))
        let lower = path.lowercased()
        guard lower.hasSuffix(".hdr") || lower.hasSuffix(".exr") else { throw Fault("Use a .hdr or .exr path") }
        let type = try a.fields["pixelType"].map { _ in
            guard let type = EXRPixelType(rawValue: try a.string("pixelType")), lower.hasSuffix(".exr") else {
                throw Fault("pixelType is half or float, for an .exr path")
            }
            return type
        }
        _ = try SceneAsset.resolve(path, root: root)
        if let owner = game.meridianAssets.first(where: { $0.key != name && $0.value.path.caseInsensitiveCompare(path) == .orderedSame }) {
            throw Fault("Choose a different path. \(path) is already registered as \(owner.key).")
        }
        return (path, lower.hasSuffix(".exr"), type)
    }

    private func environmentRecipe(_ a: Arguments) throws -> EnvironmentRecipe {
        var recipe = EnvironmentRecipe()
        if let source = try a.optionalString("from") {
            guard let stored = game.meridianAssets[source]?.recipe else {
                throw Fault("\(source) is not an environment made by generateEnvironment", code: "notFound")
            }
            recipe = stored
        }
        func layer<T: Decodable>(_ key: String, _ definition: Operation) throws -> T?? {
            guard let value = a.fields[key] else { return .none }
            if value == .null { return .some(nil) }
            return .some(try definition.decode(value, at: key) { args in
                try JSONDecoder().decode(T.self, from: JSONEncoder().encode(args.fields))
            })
        }
        if a.fields["width"] != nil { recipe.width = try a.integer("width", default: 2048) }
        if a.fields["seed"] != nil {
            guard let seed = try UInt32(exactly: a.integer("seed", default: 1)) else { throw Fault("seed must be an unsigned 32-bit integer") }
            recipe.seed = seed
        }
        if let sky: EnvironmentRecipe.Sky? = try layer("sky", Catalog.environmentSky) { recipe.sky = sky }
        if let backdrop: EnvironmentRecipe.Backdrop? = try layer("backdrop", Catalog.environmentBackdrop) { recipe.backdrop = backdrop }
        if let sun: EnvironmentRecipe.Disc? = try layer("sun", Catalog.environmentDisc) { recipe.sun = sun }
        if let moon: EnvironmentRecipe.Disc? = try layer("moon", Catalog.environmentDisc) { recipe.moon = moon }
        if let clouds: EnvironmentRecipe.Clouds? = try layer("clouds", Catalog.environmentClouds) { recipe.clouds = clouds }
        if let stars: EnvironmentRecipe.Stars? = try layer("stars", Catalog.environmentStars) { recipe.stars = stars }
        if let ground: EnvironmentRecipe.Ground? = try layer("ground", Catalog.environmentGround) { recipe.ground = ground }
        if let value = a.fields["lights"] {
            if value == .null { recipe.lights = nil } else {
                recipe.lights = try Catalog.environmentLight.decode(a.array("lights"), at: "lights") { args in
                    try JSONDecoder().decode(EnvironmentRecipe.StudioLight.self, from: JSONEncoder().encode(args.fields))
                }
            }
        }
        do { try recipe.validate() } catch { throw Fault(error.localizedDescription) }
        return recipe
    }

    private func publishEnvironment(_ image: HDRFrame, name: String, file: (path: String, exr: Bool, type: EXRPixelType?),
                                    recipe: EnvironmentRecipe?, overwrite: Bool) throws -> Int {
        let data = try EnvironmentRecipe.encode(image, exr: file.exr, pixelType: file.type)
        try writeOutputs([file.path: data], overwrite: overwrite)
        try game.register(SceneAsset(kind: "environment", path: file.path, recipe: recipe), as: name, assetRoot: root)
        return data.count
    }

    private func result(_ name: String, _ path: String, _ image: HDRFrame, bytes: Int, seconds: Double,
                        report: EnvironmentReport) -> EnvironmentResult {
        let sun = report.sun.map { EnvironmentResult.Sunlight(sunDirection: $0.direction, sunColor: $0.irradiance) }
        return EnvironmentResult(name: name, path: path, width: image.width, height: image.height, fileBytes: bytes,
                                 seconds: (seconds * 1000).rounded() / 1000, report: report, skyLight: ["map": name], sunlight: sun)
    }

    func generateEnvironment(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        let file = try environmentFile(a, name: name)
        let recipe = try environmentRecipe(a)
        let clock = ContinuousClock()
        if try a.bool("previewOnly", default: false) {
            var trial = recipe
            trial.width = 256
            let start = clock.now
            let sample = try trial.generate()
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
            let pixels = recipe.width * recipe.height
            let perPixel = file.exr ? (file.type == .float ? 12 : 6) : 4
            var resident = 0, w = recipe.width, h = recipe.height
            if w > 8192 { w /= 2; h /= 2 }
            while true {
                resident += w * h * 16
                if w == 1 && h == 1 { break }
                w = max(1, w / 2); h = max(1, h / 2)
            }
            return EnvironmentEstimate(name: name, path: file.path, width: recipe.width, height: recipe.height,
                                       fileBytes: pixels * perPixel + 128, residentBytes: resident,
                                       estimatedSeconds: (seconds * Double(pixels) / Double(256 * 128) * 1000).rounded() / 1000,
                                       preview: sample.report)
        }
        let start = clock.now
        let generated: GeneratedEnvironment
        do { generated = try recipe.generate() } catch let error as ModelingError { throw Fault(error.description) }
        let bytes = try publishEnvironment(generated.image, name: name, file: file, recipe: recipe,
                                           overwrite: a.bool("overwrite", default: false))
        let elapsed = clock.now - start
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        return changed(result(name, file.path, generated.image, bytes: bytes, seconds: seconds, report: generated.report))
    }

    func captureEnvironment(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        let file = try environmentFile(a, name: name)
        let mode = try a.string("mode", default: "trace")
        guard mode == "trace" || mode == "raster" else { throw Fault("mode is trace or raster") }
        guard mode == "trace" || (a.fields["samples"] == nil && a.fields["bounces"] == nil) else {
            throw Fault("samples and bounces apply to trace mode")
        }
        guard let seed = try UInt32(exactly: a.integer("seed", default: 0)) else { throw Fault("seed must be an unsigned 32-bit integer") }
        let exclude = try a.fields["exclude"] == nil ? [] : a.array("exclude").map { value -> String in
            guard case .string(let id) = value else { throw Fault("exclude lists entity IDs") }
            return id
        }
        let capture = try EnvironmentCapture(position: a.vector("position", default: game.viewCamera.position),
                                             width: a.integer("width", default: 1024),
                                             samples: mode == "trace" ? a.integer("samples", default: 64) : nil,
                                             bounces: a.integer("bounces", default: 3), seed: seed, exclude: exclude)
        let clock = ContinuousClock(), start = clock.now
        let image: HDRFrame
        do { image = try game.captureEnvironment(capture) }
        catch let error as ModelingError { throw Fault(error.description) }
        catch let error as RayRenderError { throw Fault(error.localizedDescription) }
        let report = EnvironmentReport(image)
        let bytes = try publishEnvironment(image, name: name, file: file, recipe: nil, overwrite: a.bool("overwrite", default: false))
        let elapsed = clock.now - start
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        return changed(result(name, file.path, image, bytes: bytes, seconds: seconds, report: report))
    }
}
