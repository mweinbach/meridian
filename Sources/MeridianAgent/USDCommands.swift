import Foundation
import Meridian

extension Catalog {
    static let usdCommands: [String: Operation] = [
        "exportUSD": Operation("Write the scene or an entity subtree to .usda (textures beside it) or .usdz. With ticks or a sequence, a private copy is simulated and transforms, camera and sun are time-sampled at 60 codes per second; the live scene is unchanged.", required: ["path"], [
            "path": "project-relative .usda or .usdz, e.g. @builds/shot.usdz",
            "root": "optional entity whose subtree is exported",
            "ticks": "optional simulated ticks after the current state, 0...\(USDExportOptions.maximumTicks); a sequence defaults to its full length",
            "sequence": "optional cutscene to play from its first tick",
            "stride": "ticks between samples, 1...600, default 1",
            "deforming": "time-sample points of cloth, hair, liquid, skinned and fractured meshes, default false",
            "camera": "write the view camera, default true",
            "lights": "write sun, scene lights and sky dome, default true",
            "aspect": "camera aperture width / height, default 1.7778",
            "shot": "optional shot of sequence: its range, camera and look, pinned for the whole export",
            "loop": "optional world-clock loop, sampled over one cycle that closes on its first sample; not with sequence or ticks",
            "start": "optional first tick of the range on the sequence, shot or loop clock, or after the current state",
            "end": "optional tick after the last; with a shot, start and end add handles",
            "fps": "optional frame rate 1...60: sample frame f at tick f·60/fps and write time codes in frames; not with stride",
            "tolerance": "optional 0...1 error bound for dropping samples, relative above 1, default \(USDExportOptions.defaultTolerance) when any range option is given; samples lights, material inputs, sun and sky too",
            "cameras": "camera entities become UsdGeomCamera prims and lenses use tenths of a stage unit, default false",
            "skeletons": "rigged models become UsdSkel skeletons, skinned meshes and blend shapes with a sampled SkelAnimation, default false",
            "polygons": "polygon-modelled shapes keep n-gon faces, creases and corner sharpness, default false",
            "subdivision": "with polygons, a stack ending in subdivide exports its cage as catmullClark, default false",
            "bakeBlend": "unwrap parts whose box projection blends and bake their maps as the renderers blend them, default true; false keeps the charted coordinates"
        ]),
        "importUSD": Operation("Import a .usda, .usdc (auto-converted via usdcat on macOS), or .usdz: Xforms and meshes become entities with OBJ mesh assets, SkelRoot/Skeleton/SkelAnimation become skeletons, skinned GLB models and PoseClips, UsdPreviewSurface networks become library materials and textures, cameras and lights (including animated area lights and DomeLight EXR/HDR skies) become scene content.", required: ["source", "name"], [
            "source": "workspace-relative file, or an @folder project path",
            "name": "asset key prefix and subfolder for written files, e.g. Harbor",
            "parent": "optional entity to attach imported roots under",
            "camera": "replace the view camera with the first USD camera, default true",
            "lights": "import lights and the first distant light as the sun, default true",
            "cameras": "every Camera prim also becomes a camera entity with its focal length, gate, f-stop, focus and clipping, default false",
            "dome": "with lights, the first lat-long DomeLight with an .exr or .hdr map becomes the sky light, default false",
            "sequence": "new sequence name: time-sampled transforms, visibility, area lights and lenses of imported entities become its property tracks at 60 ticks a second from startTimeCode",
            "maxSamples": "refuse an import with more distinct time samples than this, 1...\(USDImportOptions.maximumSamples), default 100000",
            "polygons": "meshes with creases or an authored catmullClark scheme become modelled shapes with crease and subdivide edits, default false",
            "skeletons": "import SkelRoot, Skeleton, skinned meshes and SkelAnimation into Skeleton, skinned model and PoseClip assets, default true",
            "convertBinary": "on macOS, automatically convert binary .usdc layers (PXR-USDC) to temporary .usda via usdcat before parsing, default true"
        ])
    ]
}

private struct USDExportResult: Encodable {
    let path: String
    let samples: Int
    let files: [String]
}

extension AgentSession {
    func exportUSD(_ a: Arguments) throws -> any Encodable {
        let path = try a.string("path")
        let suffix = path.lowercased().hasSuffix(".usdz") ? ".usdz" : ".usda"
        let url = try file(path, suffix: suffix)
        var options = USDExportOptions()
        options.root = try a.optionalString("root")
        options.sequence = try a.optionalString("sequence")
        if a.fields["ticks"] != nil { options.ticks = try a.integer("ticks", default: 0) }
        options.stride = try a.integer("stride", default: 1)
        options.deforming = try a.bool("deforming", default: false)
        options.camera = try a.bool("camera", default: true)
        options.lights = try a.bool("lights", default: true)
        options.aspect = try a.float("aspect", default: 16.0 / 9.0)
        options.shot = try a.optionalString("shot")
        options.loop = try a.optionalString("loop")
        if a.fields["start"] != nil { options.start = try a.integer("start", default: 0) }
        if a.fields["end"] != nil { options.end = try a.integer("end", default: 0) }
        if a.fields["fps"] != nil { options.frameRate = try a.integer("fps", default: 24) }
        if a.fields["tolerance"] != nil { options.tolerance = try a.double("tolerance", default: 0, in: 0...1) }
        options.cameras = try a.bool("cameras", default: false)
        options.skeletons = try a.bool("skeletons", default: false)
        options.polygons = try a.bool("polygons", default: false)
        options.subdivision = try a.bool("subdivision", default: false)
        options.bakeBlend = try a.bool("bakeBlend", default: true)
        let folder = url.deletingPathExtension().lastPathComponent + "_textures"
        let package: USDPackage
        do {
            package = try game.exportUSD(options, textureFolder: suffix == ".usdz" ? "textures" : folder)
        } catch let error as ModelingError {
            throw Fault("\(error)")
        }
        try package.write(to: url)
        return USDExportResult(path: path, samples: package.samples, files: package.files.map(\.path))
    }

    func importUSD(_ a: Arguments) throws -> any Encodable {
        let source = try a.string("source")
        let url = source.hasPrefix("@") ? try SceneAsset.resolve(expanded(source), root: root) : try workspaceURL(source)
        func folder(_ role: String) throws -> String {
            let path = try expanded("@" + role)
            return path.hasPrefix("@") ? role : path
        }
        var options = try USDImportOptions(name: a.string("name"), modelFolder: folder("models"), textureFolder: folder("textures"),
                                           parent: a.optionalString("parent"), camera: a.bool("camera", default: true),
                                           lights: a.bool("lights", default: true))
        options.cameras = try a.bool("cameras", default: false)
        options.dome = try a.bool("dome", default: false)
        options.sequence = try a.optionalString("sequence")
        options.maxSamples = try a.integer("maxSamples", default: 100_000)
        options.polygons = try a.bool("polygons", default: false)
        options.skeletons = try a.bool("skeletons", default: true)
        options.convertBinary = try a.bool("convertBinary", default: true)
        do {
            return changed(try game.importUSD(from: url, assetRoot: root, options: options))
        } catch let error as USDError {
            throw Fault(error.description)
        } catch let error as SceneError {
            throw Fault("Import rejected by the scene: \(error)")
        } catch let error as TrackError {
            throw Fault("Imported animation rejected: \(error.message)")
        } catch let error as ModelingError {
            throw Fault("Imported model rejected: \(error)")
        }
    }
}

extension MCPServer {
    /// Schemas for the USD options added after the material lane's shapes.
    func usdParameter(_ name: String, operation: String) -> [String: JSON]? {
        guard operation == "exportUSD" || operation == "importUSD" else { return nil }
        func integer(_ low: Int, _ high: Int) -> [String: JSON] {
            ["type": .string("integer"), "minimum": .integer(low), "maximum": .integer(high)]
        }
        switch (operation, name) {
        case ("exportUSD", "shot"), ("exportUSD", "loop"), ("importUSD", "sequence"): return ["type": .string("string"), "pattern": .string(#"\S"#)]
        case ("exportUSD", "start"): return integer(0, USDExportOptions.maximumTicks)
        case ("exportUSD", "end"): return integer(1, USDExportOptions.maximumTicks + 1)
        case ("exportUSD", "fps"): return integer(1, 60)
        case ("exportUSD", "tolerance"): return ["type": .string("number"), "minimum": .real(0), "maximum": .real(1)]
        case ("exportUSD", "cameras"), ("exportUSD", "skeletons"), ("exportUSD", "polygons"), ("exportUSD", "subdivision"),
             ("importUSD", "cameras"), ("importUSD", "dome"), ("importUSD", "polygons"),
             ("importUSD", "skeletons"), ("importUSD", "convertBinary"):
            return ["type": .string("boolean")]
        case ("importUSD", "maxSamples"): return integer(1, USDImportOptions.maximumSamples)
        default: return nil
        }
    }
}
