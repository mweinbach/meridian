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
            "aspect": "camera aperture width / height, default 1.7778"
        ]),
        "importUSD": Operation("Import a .usda, or a .usdz with a text root layer: Xforms and meshes become entities with OBJ mesh assets, UsdPreviewSurface networks become library materials and textures, cameras and lights become scene content. Binary .usdc is refused.", required: ["source", "name"], [
            "source": "workspace-relative file, or an @folder project path",
            "name": "asset key prefix and subfolder for written files, e.g. Harbor",
            "parent": "optional entity to attach imported roots under",
            "camera": "replace the view camera with the first USD camera, default true",
            "lights": "import lights and the first distant light as the sun, default true"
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
        let options = try USDImportOptions(name: a.string("name"), modelFolder: folder("models"), textureFolder: folder("textures"),
                                           parent: a.optionalString("parent"), camera: a.bool("camera", default: true),
                                           lights: a.bool("lights", default: true))
        do {
            return changed(try game.importUSD(from: url, assetRoot: root, options: options))
        } catch let error as USDError {
            throw Fault(error.description)
        } catch let error as SceneError {
            throw Fault("Import rejected by the scene: \(error)")
        }
    }
}
