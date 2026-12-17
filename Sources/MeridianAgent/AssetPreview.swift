import Foundation
import Meridian

extension Catalog {
    static let previewAsset = Operation("Inspect a texture, HDR panorama, material set, mesh or one model pose without altering the level. Returns an inline image over MCP.", required: ["name"], [
        "name": "asset or material key", "width": "output pixels, default 640", "height": "default 640 or the texture aspect ratio",
        "yaw": "inspection camera heading in radians", "pitch": "camera tilt in radians",
        "target": "model-space point [x,y,z] at the middle of the picture, default the center", "zoom": "0.25...50, default 1. Above 1 looks closer.",
        "exposure": "exposure offset in stops",
        "animation": "optional model clip name", "time": "clip time in seconds", "backend": "software or metal for geometry",
        "reach": "optional named two-bone reach in model space",
        "png": "optional output path"
    ])
}

extension AgentSession {
    func previewAsset(_ a: Arguments, renderer: AgentRenderer) throws -> FrameMetrics {
        let key = try a.string("name")
        let width = try a.integer("width", default: 640)
        let chart = game.environmentProbe(key)?.panorama ?? game.texture(key)
        let ratio = chart.map { Float($0.levels[0].height) / Float($0.levels[0].width) } ?? 1
        guard (1...4096).contains(width) else { throw Fault("Preview width must be in 1...4096") }
        let height = try a.integer("height", default: max(1, min(4096, Int((Float(width) * ratio).rounded()))))
        guard (1...4096).contains(height) else { throw Fault("Preview height must be in 1...4096") }
        let settings = try RenderSettings(width: width, height: height, exposure: a.float("exposure", default: 0))
        let image: HDRFrame, label: String, scene: RenderScene
        if let chart {
            let scale = max(Float(chart.levels[0].width) / Float(width), Float(chart.levels[0].height) / Float(height))
            let level = max(0, log2f(scale))
            var rgb: [V3] = []
            rgb.reserveCapacity(width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let xy = (V2(Float(x), Float(y)) + 0.5) / V2(Float(width), Float(height))
                    let texel = chart.sample(xy, lod: level)
                    let grey: Float = ((x / 12) + (y / 12)).isMultiple(of: 2) ? 0.045 : 0.13
                    rgb.append(mix(V3(repeating: grey), V3(texel.x, texel.y, texel.z), texel.w))
                }
            }
            image = HDRFrame(width: width, height: height, pixels: rgb)
            label = "Meridian texture"
            scene = RenderScene(camera: Camera(), draws: [])
        } else {
            let parts: [Model.Part]
            if let model = game.model(key) {
                if let reach = try a.reach() {
                    parts = try model.parts(animation: a.optionalString("animation"), time: a.float("time", default: 0), reaching: reach)
                } else if let clip = try a.optionalString("animation") {
                    let time = try a.float("time", default: 0)
                    guard model.animations.contains(clip), time >= 0 else { throw Fault("Choose a model clip and nonnegative time") }
                    parts = model.parts(animation: clip, time: time)
                } else { parts = model.parts }
            } else if let mesh = game.mesh(key) {
                let kind: SurfaceKind = game.groom(key) == nil && game.shapes[key]?.kind != "hair" ? .standard : .hair
                let pigment = kind == .hair ? V3(0.058, 0.022, 0.009) : V3(repeating: 0.52)
                parts = [Model.Part(mesh: mesh, material: Material(color: pigment, kind: kind))]
            } else if let base = game.texture(key + "/color"), let normal = game.texture(key + "/normal"),
                      let orm = game.texture(key + "/orm") {
                let ball = try ShapeRecipe(kind: "sphere", segments: 96).build()
                let material = Material(metallic: 1, roughness: 1, albedo: base, normalMap: normal, orm: orm)
                parts = [Model.Part(mesh: ball, material: material)]
            } else { throw Fault("No visual asset named \(key)", code: "notFound") }
            var lo = V3(repeating: Float.infinity), hi = -lo
            for part in parts {
                for v in part.mesh.vertices {
                    for k in 0..<3 {
                        lo[k] = min(lo[k], v.position[k])
                        hi[k] = max(hi[k], v.position[k])
                    }
                }
            }
            let size = (hi - lo).max()
            guard size.isFinite, size > 0 else { throw Fault("Asset has no visible extent") }
            var view = InspectionView(framing: lo, hi, yaw: try a.float("yaw", default: 0.26), pitch: try a.float("pitch", default: -0.065),
                                      zoom: try a.float("zoom", default: 1), width: width, height: height)
            view.target = try a.vector("target", default: view.target)
            try view.validate()
            let scale = V3(repeating: 1 / size), yaw = view.yaw, camera = view.camera
            let offset = -view.target * scale - V3(camera.position)
            var draws = parts.map { Draw(mesh: $0.mesh, material: $0.material, offset: offset, scale: scale) }
            // The wall is a backdrop, not a lamp: it lights nothing it stands behind.
            var wall = Material(color: .zero, roughness: 1, emission: V3(0.034, 0.043, 0.06))
            wall.emissionLight = false
            draws.append(Draw(mesh: Mesh.cube(), material: wall, offset: camera.forward * 10,
                              scale: V3(25, 25, 0.01), yaw: yaw))
            let fill = PointLight(position: D3(1.7, 1.24, -0.77), color: V3(0.61, 0.77, 1), intensity: 12, radius: 6)
            var stage = RenderScene(camera: camera, draws: draws, sunDirection: normalized(V3(-0.5, 0.72, 0.87)),
                                    sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0, lights: [fill])
            stage.shadowRadius = 2.8
            scene = stage
            (image, label) = try renderer.render(stage, settings: settings, backend: a.string("backend", default: "software"),
                                                samples: nil, bounces: 0, denoise: false)
        }
        if let output = try a.optionalString("png") {
            try image.png(settings: settings).write(to: file(output, suffix: ".png"), options: .atomic)
        }
        try onRender?(image, settings, nil)
        return try FrameMetrics(image, settings: settings, scene: scene, tick: 0, samples: nil, bounces: nil,
                                renderer: label, textureResidency: chart == nil ? renderer.lastTextureResidency : nil)
    }
}
