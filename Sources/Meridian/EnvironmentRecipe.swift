import Foundation

/// A recipe for a generated 2:1 equirectangular environment. Every layer is
/// optional and composed in a fixed order: sky or backdrop, stars, moon, sun,
/// clouds, studio lights, then the ground below the horizon. Angles are in
/// degrees; colours are linear RGB; brightness is scene-linear radiance, the
/// unit of environment.sunColor per steradian. Unset fields keep the defaults
/// documented in Docs/Environments.md and stay out of the saved recipe.
public struct EnvironmentRecipe: Codable, Sendable, Equatable {
    public static let widths = 256...16384

    /// Image width in pixels. The height is always half the width.
    public var width: Int
    public var seed: UInt32?
    public var sky: Sky?
    public var backdrop: Backdrop?
    public var sun: Disc?
    public var moon: Disc?
    public var clouds: Clouds?
    public var stars: Stars?
    public var ground: Ground?
    public var lights: [StudioLight]?

    public init(width: Int = 2048, seed: UInt32? = nil, sky: Sky? = nil, backdrop: Backdrop? = nil, sun: Disc? = nil,
                moon: Disc? = nil, clouds: Clouds? = nil, stars: Stars? = nil, ground: Ground? = nil,
                lights: [StudioLight]? = nil) {
        self.width = width
        self.seed = seed
        self.sky = sky
        self.backdrop = backdrop
        self.sun = sun
        self.moon = moon
        self.clouds = clouds
        self.stars = stars
        self.ground = ground
        self.lights = lights
    }

    public var height: Int { width / 2 }

    /// The sky dome. `physical` scatters sunlight through a clear atmosphere,
    /// `engine` reproduces the renderer's own procedural sky for the same sun,
    /// and `gradient` blends three colours from the zenith to the nadir.
    public struct Sky: Codable, Sendable, Equatable {
        public enum Model: String, Codable, Sendable, CaseIterable { case physical, engine, gradient }
        public var model: Model?
        /// Haze from 1 (pure air) to 10 (thick haze), physical model only. Default 2.5.
        public var turbidity: Float?
        /// Reflectance of the ground under the sky, 0...1. Default 0.3.
        public var groundAlbedo: Float?
        /// Multiplier on the whole sky, 0...1000. Default 1.
        public var intensity: Float?
        /// Sun direction for the sky when there is no sun layer, in degrees.
        public var elevation, azimuth: Float?
        public var zenith, horizon, nadir: V3?
        /// Gradient shape: lower values widen the horizon colour band. Default 0.5.
        public var exponent: Float?

        public init(model: Model? = nil, turbidity: Float? = nil, groundAlbedo: Float? = nil, intensity: Float? = nil,
                    elevation: Float? = nil, azimuth: Float? = nil, zenith: V3? = nil, horizon: V3? = nil,
                    nadir: V3? = nil, exponent: Float? = nil) {
            self.model = model
            self.turbidity = turbidity
            self.groundAlbedo = groundAlbedo
            self.intensity = intensity
            self.elevation = elevation
            self.azimuth = azimuth
            self.zenith = zenith
            self.horizon = horizon
            self.nadir = nadir
            self.exponent = exponent
        }
    }

    /// A studio backdrop: a vertical blend from `bottom` to `top` centred on
    /// `elevation` and `spread` degrees tall. It replaces the sky.
    public struct Backdrop: Codable, Sendable, Equatable {
        public var top, bottom: V3?
        public var elevation, spread: Float?

        public init(top: V3? = nil, bottom: V3? = nil, elevation: Float? = nil, spread: Float? = nil) {
            self.top = top
            self.bottom = bottom
            self.elevation = elevation
            self.spread = spread
        }
    }

    /// The sun or the moon: a limb-darkened disc with a soft edge.
    /// Give either `irradiance` (what it delivers to a surface facing it)
    /// or `radiance` (the brightness of its face), and either `color` or
    /// `temperature`.
    public struct Disc: Codable, Sendable, Equatable {
        public var elevation, azimuth: Float?
        /// Angular diameter in degrees.
        public var size: Float?
        public var color: V3?
        public var temperature: Float?
        public var irradiance, radiance: Float?
        /// Edge width as a fraction of the radius, 0...1.
        public var softness: Float?
        /// Limb darkening, 0 (flat) ... 1 (dark rim).
        public var limb: Float?
        /// False keeps the disc out of the picture but still reports it, so
        /// the same light can drive environment.sunColor in a raster render.
        public var inImage: Bool?

        public init(elevation: Float? = nil, azimuth: Float? = nil, size: Float? = nil, color: V3? = nil,
                    temperature: Float? = nil, irradiance: Float? = nil, radiance: Float? = nil,
                    softness: Float? = nil, limb: Float? = nil, inImage: Bool? = nil) {
            self.elevation = elevation
            self.azimuth = azimuth
            self.size = size
            self.color = color
            self.temperature = temperature
            self.irradiance = irradiance
            self.radiance = radiance
            self.softness = softness
            self.limb = limb
            self.inImage = inImage
        }
    }

    /// Seeded procedural cloud cover on a layer above the camera.
    public struct Clouds: Codable, Sendable, Equatable {
        public var coverage, scale, height, density: Float?
        public var color: V3?
        public var seed: UInt32?

        public init(coverage: Float? = nil, scale: Float? = nil, height: Float? = nil, density: Float? = nil,
                    color: V3? = nil, seed: UInt32? = nil) {
            self.coverage = coverage
            self.scale = scale
            self.height = height
            self.density = density
            self.color = color
            self.seed = seed
        }
    }

    /// Seeded stars over the whole sphere. Their brightness follows the
    /// count of real stars per magnitude over `spread` magnitudes.
    public struct Stars: Codable, Sendable, Equatable {
        public var density, brightness, spread: Float?
        public var seed: UInt32?

        public init(density: Float? = nil, brightness: Float? = nil, spread: Float? = nil, seed: UInt32? = nil) {
            self.density = density
            self.brightness = brightness
            self.spread = spread
            self.seed = seed
        }
    }

    /// The ground below the horizon, lit by everything above it. `haze`
    /// blends it into the sky over that many degrees below the horizon;
    /// `mirror` reflects the upper hemisphere like a polished floor.
    public struct Ground: Codable, Sendable, Equatable {
        public var color: V3?
        public var haze, mirror: Float?

        public init(color: V3? = nil, haze: Float? = nil, mirror: Float? = nil) {
            self.color = color
            self.haze = haze
            self.mirror = mirror
        }
    }

    /// A flat emitter seen from the centre: a softbox, strip, disc or ring.
    /// Width and height are angular sizes in degrees across the light's face.
    public struct StudioLight: Codable, Sendable, Equatable {
        public enum Shape: String, Codable, Sendable, CaseIterable { case rect, strip, disc, ring }
        public var shape: Shape?
        public var azimuth, elevation: Float?
        public var width, height, rotation: Float?
        public var color: V3?
        public var temperature: Float?
        public var radiance, softness: Float?
        /// Hole diameter as a fraction of the ring's width.
        public var inner: Float?

        public init(shape: Shape? = nil, azimuth: Float? = nil, elevation: Float? = nil, width: Float? = nil,
                    height: Float? = nil, rotation: Float? = nil, color: V3? = nil, temperature: Float? = nil,
                    radiance: Float? = nil, softness: Float? = nil, inner: Float? = nil) {
            self.shape = shape
            self.azimuth = azimuth
            self.elevation = elevation
            self.width = width
            self.height = height
            self.rotation = rotation
            self.color = color
            self.temperature = temperature
            self.radiance = radiance
            self.softness = softness
            self.inner = inner
        }
    }
}
