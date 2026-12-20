import Foundation
import Meridian

extension Catalog {
    static let previewAsset = Operation("Inspect a texture, HDR panorama, material set, mesh or one model pose without altering the level. Returns an inline image over MCP.", required: ["name"], [
        "name": "asset or material key", "width": "output pixels, default 640", "height": "default 640 or the texture aspect ratio",
        "yaw": "inspection camera heading in radians", "pitch": "camera tilt in radians; negative pitch looks from above, positive from below",
        "target": "model-space point [x,y,z] at the middle of the picture, default the center", "zoom": "0.25...50, default 1. Above 1 looks closer.",
        "exposure": "exposure offset in stops",
        "animation": "optional model clip name", "time": "clip time in seconds", "backend": "software or metal for geometry",
        "samples": "path tracing samples per pixel, integer \(RayRenderer.sampleRange); omit for rasterization",
        "bounces": "indirect segments, integer \(RayRenderer.bounceRange), default 4; requires samples",
        "denoise": "denoise Metal path tracing, default false",
        "clamp": Catalog.clampNote,
        "noiseThreshold": Catalog.noiseThresholdNote,
        "minSamples": Catalog.minSamplesNote,
        "reach": "optional named two-bone reach in model space",
        "material": "a material set to draw a mesh or model with in place of its own, such as a bake or a flattened paint document: <material>/color, /normal and /orm, and /emission when the set has one",
        "png": "optional output path"
    ].merging(modelingPreviewFields) { first, _ in first })
}

extension AgentSession {
    /// The stage a preview puts geometry on: framed by `view`, in front of a plain wall, lit the same for every asset.
    static func previewStage(_ parts: [Model.Part], view: InspectionView, look: ModelingView, backdrop: V3) -> RenderScene {
        let scale = V3(repeating: 1 / view.size), yaw = view.yaw, camera = view.camera
        let offset = -view.target * scale - V3(camera.position)
        var draws = parts.map { Draw(mesh: $0.mesh, material: $0.material, offset: offset, scale: scale) }
        if !look.isScene { for k in draws.indices { draws[k].display = ModelingDisplay(look) } }
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        for draw in draws where draw.mesh.vertexCount > 0 {
            let b = draw.mesh.bounds
            low = pointwiseMin(low, draw.offset + b.low * draw.scale)
            high = pointwiseMax(high, draw.offset + b.high * draw.scale)
        }
        // The wall is a backdrop, not a lamp: it lights nothing it stands behind.
        var wall = Material(color: .zero, roughness: 1, emission: backdrop)
        wall.emissionLight = false
        // Seen from well above or below, a standing wall would cut through the object: lay it flat.
        let wallDistance = max(Float(10), Float(-dot(V3(camera.position), camera.forward)) + 2)
        let wallSpan = 25 * (wallDistance / 10)
        draws.append(Draw(mesh: Mesh.cube(), material: wall, offset: camera.forward * wallDistance,
                          scale: abs(view.pitch) > .pi / 4 ? V3(wallSpan, 0.01, wallSpan) : V3(wallSpan, wallSpan, 0.01), yaw: yaw))
        let fill = PointLight(position: D3(1.7, 1.24, -0.77), color: V3(0.61, 0.77, 1), intensity: 12, radius: 6)
        var stage = RenderScene(camera: camera, draws: draws, sunDirection: normalized(V3(-0.5, 0.72, 0.87)),
                                sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0, lights: [fill])
        let radius = low.x <= high.x ? length((high - low) * 0.5) : 0
        if radius.isFinite, radius > 0 {
            // Fit tightly to the framed asset (excluding the backdrop wall) with a
            // 30% margin so it stays inside the un-faded core of the shadow map.
            stage.shadowRadius = max(0.05, radius * 1.3)
            stage.shadowCenter = (low + high) * 0.5
        } else {
            stage.shadowRadius = 2.8
        }
        return stage
    }

    /// `dressing` puts a material on the geometry as `material` does, on
    /// every part or on `dressedPart` alone: a paint document shown as it is.
    func previewAsset(_ a: Arguments, renderer: AgentRenderer, dressing: Material? = nil,
                      dressedPart: Int? = nil) throws -> FrameMetrics {
        let key = try a.string("name")
        let width = try a.integer("width", default: 640)
        let chart = game.environmentProbe(key)?.panorama ?? game.texture(key)
        let ratio = chart.map { Float($0.levels[0].height) / Float($0.levels[0].width) } ?? 1
        guard (1...4096).contains(width) else { throw Fault("Preview width must be in 1...4096") }
        let height = try a.integer("height", default: max(1, min(4096, Int((Float(width) * ratio).rounded()))))
        guard (1...4096).contains(height) else { throw Fault("Preview height must be in 1...4096") }
        let settings = try RenderSettings(width: width, height: height, exposure: a.float("exposure", default: 0))
        let image: HDRFrame, label: String, scene: RenderScene
        let look = try a.modelingView(), sides = try a.sides(), grid = try a.bool("grid", default: false)
        let trace = a.fields["samples"] != nil
        let samples = trace ? try a.integer("samples", default: 1) : nil
        let bounces = try a.integer("bounces", default: 4)
        let denoise = try a.bool("denoise", default: false)
        let clamp: Float? = a.fields["clamp"] == nil ? nil : try a.float("clamp", default: 0)
        let noiseThreshold: Float? = a.fields["noiseThreshold"] == nil ? nil : try a.float("noiseThreshold", default: 0)
        let minSamples: Int? = a.fields["minSamples"] == nil ? nil : try a.integer("minSamples", default: 0)
        guard trace || a.fields["bounces"] == nil else { throw Fault("bounces requires samples") }
        guard trace || (noiseThreshold == nil && minSamples == nil) else {
            throw Fault("noiseThreshold and minSamples require samples")
        }
        if let samples {
            guard RayRenderer.sampleRange.contains(samples), RayRenderer.bounceRange.contains(bounces) else {
                throw Fault("Expected samples in \(RayRenderer.sampleRange) and bounces in \(RayRenderer.bounceRange)")
            }
        }
        var pictures: [PreviewPicture]?
        var adaptiveStats: AdaptiveStats?
        if let chart {
            guard look.isScene, sides == nil else {
                throw Fault("shading, matcap, cavity, wireframe, flat and views draw geometry; \(key) is a texture")
            }
            guard samples == nil, a.fields["bounces"] == nil, !denoise, clamp == nil,
                  noiseThreshold == nil, minSamples == nil else {
                throw Fault("samples, bounces, denoise, clamp, noiseThreshold and minSamples trace geometry; \(key) is a texture")
            }
            guard a.fields["material"] == nil else { throw Fault("material dresses a mesh or model; \(key) is a texture") }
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
            let flat = HDRFrame(width: width, height: height, pixels: rgb)
            let whole = [PreviewSheet.Cell(x: 0, y: 0, width: width, height: height)]
            image = grid ? PreviewSheet.marked(flat, cells: whole, labels: [nil], grid: true, exposure: settings.exposure) : flat
            label = "Meridian texture"
            scene = RenderScene(camera: Camera(), draws: [])
        } else {
            var parts: [Model.Part]
            // A set named to dress the geometry: the maps alone decide the look, as `put.material` has it.
            let dress: Material? = try dressing ?? a.optionalString("material").map { set in
                guard let base = game.texture(set + "/color"), let normal = game.texture(set + "/normal"),
                      let orm = game.texture(set + "/orm") else {
                    throw Fault("No material set named \(set): it needs \(set)/color, \(set)/normal and \(set)/orm", code: "notFound")
                }
                let glow = game.texture(set + "/emission")
                return Material(metallic: 1, roughness: 1, emission: glow == nil ? .zero : V3(repeating: 1), albedo: base,
                                normalMap: normal, orm: orm, emissionMap: glow)
            }
            if let model = game.model(key) {
                if let reach = try a.reach() {
                    parts = try model.parts(animation: a.optionalString("animation"), time: a.float("time", default: 0), reaching: reach)
                } else if let clip = try a.optionalString("animation") {
                    let time = try a.float("time", default: 0)
                    guard model.animations.contains(clip), time >= 0 else { throw Fault("Choose a model clip and nonnegative time") }
                    parts = model.parts(animation: clip, time: time)
                } else { parts = model.parts }
            } else if let carried = game.sculptBackedParts(key) {
                parts = carried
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
            if let dress {
                guard game.model(key) != nil || game.mesh(key) != nil else {
                    throw Fault("material dresses a mesh or model; \(key) is a material set")
                }
                parts = parts.enumerated().map { i, part in
                    dressedPart == nil || dressedPart == i ? Model.Part(mesh: part.mesh, material: dress, materialName: part.materialName) : part
                }
            }
            var lo = V3(repeating: Float.infinity), hi = -lo
            for part in parts {
                let vertices = part.mesh.vertices, indices = part.mesh.indices
                if indices.isEmpty {
                    for v in vertices { lo = pointwiseMin(lo, v.position); hi = pointwiseMax(hi, v.position) }
                } else {
                    for index in indices {
                        let p = vertices[Int(index)].position
                        lo = pointwiseMin(lo, p)
                        hi = pointwiseMax(hi, p)
                    }
                }
            }
            let size = (hi - lo).max()
            guard size.isFinite, size > 0 else { throw Fault("Asset has no visible extent") }
            let backdrop = V3(0.034, 0.043, 0.06)
            func staged(_ view: InspectionView) -> RenderScene { Self.previewStage(parts, view: view, look: look, backdrop: backdrop) }
            let backend = try a.string("backend", default: "software")
            var view = InspectionView(framing: lo, hi, yaw: try a.float("yaw", default: 0.26), pitch: try a.float("pitch", default: -0.065),
                                      zoom: try a.float("zoom", default: 1), width: width, height: height)
            view.target = try a.vector("target", default: view.target)
            try view.validate()
            if let sides {
                let cells: [PreviewSheet.Cell]
                do { cells = try PreviewSheet.cells(sides.count, width: width, height: height) }
                catch let error as ModelingError { throw Fault(error.description) }
                var tiles: [HDRFrame] = [], first: RenderScene?, drawn = ""
                var totalPixels: Double = 0, weightedSamples: Double = 0, weightedConverged: Double = 0
                pictures = []
                for (side, cell) in zip(sides, cells) {
                    var turned = view
                    // The longest diagonal fits from every side, and leaves the outline clear of the edges.
                    turned.size = length(hi - lo)
                    (turned.yaw, turned.pitch) = side.angles
                    (turned.width, turned.height) = (cell.width, cell.height)
                    try turned.validate()
                    let stage = staged(turned)
                    let tile = try RenderSettings(width: cell.width, height: cell.height, exposure: settings.exposure)
                    let (picture, name) = try renderer.render(stage, settings: tile, backend: backend,
                                                              samples: samples, bounces: bounces, denoise: denoise,
                                                              clamp: clamp, noiseThreshold: noiseThreshold,
                                                              minSamples: minSamples)
                    if let s = renderer.lastAdaptiveStats {
                        let px = Double(cell.width * cell.height)
                        totalPixels += px
                        weightedSamples += s.averageSamples * px
                        weightedConverged += s.convergedFraction * px
                    }
                    tiles.append(picture)
                    pictures?.append(PreviewPicture(name: side.rawValue, view: turned, rect: cell.rect))
                    if first == nil { (first, drawn) = (stage, name) }
                }
                if totalPixels > 0, let samples {
                    adaptiveStats = AdaptiveStats(
                        averageSamples: weightedSamples / totalPixels,
                        convergedFraction: weightedConverged / totalPixels,
                        minSamples: minSamples ?? min(samples, AdaptiveSampling.defaultMinSamples),
                        maxSamples: samples
                    )
                }
                let sheet = PreviewSheet.assemble(tiles, in: cells, width: width, height: height, backdrop: backdrop * 0.35)
                image = PreviewSheet.marked(sheet, cells: cells, labels: sides.map(\.label), grid: grid, exposure: settings.exposure)
                (scene, label) = (first!, drawn)
            } else {
                let stage = staged(view)
                scene = stage
                let drawn: HDRFrame
                (drawn, label) = try renderer.render(stage, settings: settings, backend: backend,
                                                     samples: samples, bounces: bounces, denoise: denoise,
                                                     clamp: clamp, noiseThreshold: noiseThreshold,
                                                     minSamples: minSamples)
                adaptiveStats = renderer.lastAdaptiveStats
                let whole = [PreviewSheet.Cell(x: 0, y: 0, width: width, height: height)]
                image = grid ? PreviewSheet.marked(drawn, cells: whole, labels: [nil], grid: true, exposure: settings.exposure) : drawn
                pictures = [PreviewPicture(name: "view", view: view, rect: whole[0].rect)]
            }
        }
        if let output = try a.optionalString("png") {
            try image.png(settings: settings).write(to: file(output, suffix: ".png"), options: .atomic)
        }
        try onRender?(image, settings, nil)
        var metrics = try FrameMetrics(image, settings: settings, scene: scene, tick: 0,
                                       samples: samples, bounces: trace ? bounces : nil,
                                       renderer: label, textureResidency: chart == nil ? renderer.lastTextureResidency : nil)
        metrics.pictures = pictures
        if let adaptiveStats {
            metrics.averageSamples = adaptiveStats.averageSamples
            metrics.convergedFraction = adaptiveStats.convergedFraction
        }
        return metrics
    }
}
