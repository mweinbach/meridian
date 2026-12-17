import Foundation

/// A 360° picture of the scene from one point, for use as an environment.
public struct EnvironmentCapture: Sendable, Equatable {
    public var position: D3
    public var width: Int
    /// Path tracing samples per pixel. Nil rasterises six cube faces instead.
    public var samples: Int?
    public var bounces: Int
    public var seed: UInt32
    /// Entities left out of the picture, with their descendants: usually the
    /// object that will later sit at `position` and be lit by the result.
    public var exclude: [String]

    public init(position: D3, width: Int = 1024, samples: Int? = 64, bounces: Int = 3, seed: UInt32 = 0,
                exclude: [String] = []) {
        self.position = position
        self.width = width
        self.samples = samples
        self.bounces = bounces
        self.seed = seed
        self.exclude = exclude
    }

    public static let widths = 64...16384
}

extension Game {
    /// Render every direction from `capture.position` into a 2:1
    /// equirectangular image in world axes. The live scene is not changed.
    public func captureEnvironment(_ capture: EnvironmentCapture) throws -> HDRFrame {
        guard EnvironmentCapture.widths.contains(capture.width), capture.width.isMultiple(of: 2) else {
            throw ModelingError("Capture width must be an even number in \(EnvironmentCapture.widths)")
        }
        guard capture.position.inWorld else { throw ModelingError("Capture position is outside the world") }
        for id in capture.exclude where entities[id] == nil {
            throw SceneError.invalidEntity(id, reason: "does not exist, so the capture cannot exclude it")
        }
        let copy = try fork(suspendingGameplay: true)
        var hidden = Set(capture.exclude)
        var grew = true
        while grew {
            grew = false
            for (id, entity) in copy.entities where !hidden.contains(id) {
                if let parent = entity.parent, hidden.contains(parent) {
                    hidden.insert(id)
                    grew = true
                }
            }
        }
        for id in hidden.sorted() { copy.setVisibility(id, hidden: true) }
        let near = min(viewCamera.near, 0.02)
        if let samples = capture.samples {
            let camera = Camera(position: capture.position, fovY: .pi / 2, near: near, far: viewCamera.far)
            let scene = copy.scene(indirect: false, from: camera, aspect: 2)
            return try RayRenderer().renderPanorama(scene, width: capture.width, samples: samples,
                                                    bounces: capture.bounces, seed: capture.seed)
        }
        return try copy.rasterPanorama(at: capture.position, width: capture.width, near: near)
    }

    /// Six 90° views resampled into the panorama. Screen-space effects are
    /// turned off so the faces meet without a visible join.
    private func rasterPanorama(at position: D3, width: Int, near: Float) throws -> HDRFrame {
        let side = max(16, Int((Float(width) / .pi).rounded(.up)))
        let settings = try RenderSettings(width: side, height: side)
        let renderer = SoftwareRenderer()
        let turns: [(yaw: Float, pitch: Float)] = [(0, 0), (.pi / 2, 0), (.pi, 0), (-.pi / 2, 0), (0, .pi / 2), (0, -.pi / 2)]
        var faces: [(camera: Camera, image: HDRFrame)] = []
        for turn in turns {
            let camera = Camera(position: position, yaw: turn.yaw, pitch: turn.pitch, fovY: .pi / 2, near: near, far: viewCamera.far)
            var scene = self.scene(indirect: true, from: camera, aspect: 1)
            var effects = scene.effects ?? SceneEffects()
            effects.vignette = 0
            effects.bloom = false
            scene.effects = effects
            faces.append((camera, renderer.render(scene, settings: settings)))
        }
        let height = width / 2
        var pixels = [V3](repeating: .zero, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var sum = V3.zero
                for (a, b) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] as [(Float, Float)] {
                    let d = EnvironmentColor.panorama(u: (Float(x) + a) / Float(width), v: (Float(y) + b) / Float(height))
                    var best = 0, largest = -Float.infinity
                    for (i, face) in faces.enumerated() {
                        let k = dot(d, face.camera.forward)
                        if k > largest { largest = k; best = i }
                    }
                    let face = faces[best]
                    let u = dot(d, face.camera.right) / largest, v = dot(d, face.camera.up) / largest
                    sum += Self.bilinear(face.image, (u + 1) / 2 * Float(side) - 0.5, (1 - v) / 2 * Float(side) - 0.5)
                }
                pixels[y * width + x] = sum / 4
            }
        }
        return HDRFrame(width: width, height: height, pixels: pixels)
    }

    private static func bilinear(_ image: HDRFrame, _ x: Float, _ y: Float) -> V3 {
        let n = image.width
        let cx = min(Float(n - 1), max(0, x)), cy = min(Float(n - 1), max(0, y))
        let x0 = min(n - 2, Int(cx)), y0 = min(n - 2, Int(cy))
        let fx = cx - Float(x0), fy = cy - Float(y0)
        let p = image.pixels
        let top = mix(p[y0 * n + x0], p[y0 * n + x0 + 1], fx), bottom = mix(p[(y0 + 1) * n + x0], p[(y0 + 1) * n + x0 + 1], fx)
        return mix(top, bottom, fy)
    }
}
