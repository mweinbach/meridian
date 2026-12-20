import Meridian

struct FrameMetrics: Encodable {
    let renderer: String
    let tick: Int
    let width: Int
    let height: Int
    let renderWidth: Int
    let renderHeight: Int
    let samples: Int?
    let bounces: Int?
    let visibleDraws: Int
    let triangles: Int
    let textureResidency: TextureResidency?
    /// Lights a rasterised frame took from emitting surfaces. Absent when path traced or when nothing emits.
    let emitters: EmitterReport?
    let center: V3
    let meanLuminance: Double
    let peakLuminance: Double
    let fingerprint: String
    /// Mean samples traced per pixel when adaptive sampling is active; omitted otherwise.
    var averageSamples: Double?
    /// Fraction of pixels (`0...1`) halted by `noiseThreshold` before `samples`; omitted otherwise.
    var convergedFraction: Double?
    /// For a preview of geometry: each picture in the image, the view it was drawn with and where it lies.
    var pictures: [PreviewPicture]?

    init(_ image: HDRFrame, settings: RenderSettings, scene: RenderScene, tick: Int, samples: Int?, bounces: Int?,
         renderer: String, textureResidency: TextureResidency? = nil, emitters: EmitterReport? = nil) throws {
        self.renderer = renderer
        self.emitters = emitters.flatMap { $0.found > 0 ? $0 : nil }
        self.textureResidency = textureResidency
        self.samples = samples
        self.bounces = bounces
        self.tick = tick
        width = settings.width
        height = settings.height
        renderWidth = image.width
        renderHeight = image.height
        let draws = scene.visibleDraws(aspect: Float(image.width) / Float(image.height),
                                       height: samples == nil ? image.height : nil)
        visibleDraws = draws.count
        triangles = draws.reduce(0) { $0 + $1.mesh.indexCount / 3 }
        center = image.pixels[(image.height / 2) * image.width + image.width / 2]

        // Fold IEEE 754 words rather than raw SIMD storage (which has padding) or process-seeded Hasher.
        let prime: UInt64 = 1_099_511_628_211
        var hash = (14_695_981_039_346_656_037 ^ UInt64(image.width)) &* prime
        hash = (hash ^ UInt64(image.height)) &* prime
        var total = 0.0, peak = 0.0
        for rgb in image.pixels {
            let luminance = 0.2126 * Double(rgb.x) + 0.7152 * Double(rgb.y) + 0.0722 * Double(rgb.z)
            peak = max(peak, luminance)
            total += luminance
            hash = (hash ^ UInt64(rgb.x.bitPattern)) &* prime
            hash = (hash ^ UInt64(rgb.y.bitPattern)) &* prime
            hash = (hash ^ UInt64(rgb.z.bitPattern)) &* prime
        }
        guard total.isFinite else { throw Fault("Non-finite radiance in frame", code: "invalidFrame") }
        meanLuminance = total / Double(image.pixels.count)
        peakLuminance = peak
        fingerprint = String(hash, radix: 16)
    }
}
