import Foundation
import Meridian

extension Catalog {
    private static let angles = "Angles are degrees. Azimuth 0 looks along -Z (the default camera forward), 90 along +X; elevation 90 is straight up."
    private static let brightness = "Brightness is scene-linear radiance, the units of environment.sunColor per steradian: a surface facing a uniform sky of radiance L receives πL."

    static let environmentSky = Operation("Sky dome behind every other layer. " + angles, [
        "model": "physical (default): sunlight scattered by a clear atmosphere, reddening near the horizon; engine: the renderer's own procedural sky for the same sun; gradient: zenith, horizon and nadir colours",
        "turbidity": "physical only: haze from 1 (pure air) to 10 (thick haze), default 2.5",
        "groundAlbedo": "reflectance 0...1 of the ground below the horizon when no ground layer is given, default 0.3",
        "intensity": "multiplier on the sky 0...1000, default 1",
        "elevation": "sun elevation for the sky when there is no sun layer, -90...90, default 45. With a sun layer, place the sun there instead.",
        "azimuth": "sun azimuth for the sky when there is no sun layer, default 0",
        "zenith": "gradient only: linear RGB radiance straight up, default [0.12,0.26,0.62]",
        "horizon": "gradient only: linear RGB radiance at the horizon, default [0.7,0.8,0.92]",
        "nadir": "gradient only: linear RGB radiance straight down, default [0.16,0.15,0.14]",
        "exponent": "gradient only: 0.05...8, lower widens the horizon colour, default 0.5"
    ])
    static let environmentBackdrop = Operation("Studio backdrop instead of a sky: a smooth vertical blend from bottom to top. " + angles, [
        "top": "linear RGB radiance above the blend, default [0.6,0.6,0.62]",
        "bottom": "linear RGB radiance below the blend, default [0.08,0.08,0.085]",
        "elevation": "centre of the blend, -90...90, default 10", "spread": "height of the blend 0.1...180, default 40"
    ])
    static let environmentDisc = Operation("The sun or the moon: a limb-darkened disc whose light on the scene is exact at any image size. Give irradiance or radiance, and color or temperature. A disc that would exceed radiance 65504 is widened, keeping its irradiance. " + angles, [
        "elevation": "-90...90, default 45 for the sun and 30 for the moon",
        "azimuth": "default 0",
        "size": "angular diameter 0.05...30, default 0.53 for the sun and 0.52 for the moon",
        "irradiance": "luminance delivered to a surface facing the disc, 0...1e6: the scale of environment.sunColor. Default: sunlight through a physical sky, else 4.6 for the sun and 0.03 for the moon.",
        "radiance": "luminance of the disc's face 0...1e9, instead of irradiance",
        "color": "linear RGB. Alone it is the RGB irradiance, like environment.sunColor; with irradiance or radiance it sets only the hue.",
        "temperature": "colour temperature in kelvin 1667...25000, instead of color",
        "softness": "edge width as a fraction of the radius 0...1, default 0.04 (sun) or 0.03 (moon)",
        "limb": "limb darkening 0...1, default 0.6 (sun) or 0.1 (moon)",
        "inImage": "false leaves the disc out of the picture but reports it, so a raster scene can use it as environment.sunColor, default true"
    ])
    static let environmentClouds = Operation("Seeded procedural clouds above the horizon, lit by the sun and sky. They hide whatever is behind them, including the sun.", [
        "coverage": "0 (none) ... 1 (overcast), default 0.4", "scale": "feature size 0.1...10, default 1",
        "height": "layer height feel 0.25...4: higher layers look flatter and reach the horizon, default 1",
        "density": "opacity 0...1, default 0.85", "color": "linear RGB tint 0...16, default [1,1,1]",
        "seed": "unsigned 32-bit seed, default derived from the recipe seed"
    ])
    static let environmentStars = Operation("Seeded stars over the whole sky, hidden by clouds and ground.", [
        "density": "0...1, 1 is 24,000 stars, default 0.3",
        "brightness": "0...1: the brightest star's irradiance is brightness × 1e-4, default 0.2",
        "spread": "range of magnitudes 0...12; faint stars far outnumber bright ones, default 6",
        "seed": "unsigned 32-bit seed, default derived from the recipe seed"
    ])
    static let environmentGround = Operation("Ground below the horizon, lit by everything above it, so it always matches the sky.", [
        "color": "albedo, linear RGB 0...1, default the sky's groundAlbedo or 0.3",
        "haze": "degrees below the horizon over which the ground fades into the sky colour 0...90, default 3; 0 is a hard horizon",
        "mirror": "0...1: share of the upper hemisphere reflected as by a polished floor, default 0"
    ])
    static let environmentLight = Operation("A studio emitter seen from the centre: a softbox, strip, disc or ring, with straight edges like a real flat light. " + angles + " Width and height are angular sizes across the face.", [
        "shape": "rect (default), strip, disc or ring",
        "azimuth": "default 0", "elevation": "-90...90, default 0",
        "width": "0.1...170; default 30 (rect, ring), 6 (strip), 20 (disc); the diameter of a disc or ring",
        "height": "rect and strip only, 0.1...170; default the width for rect, 45 for strip",
        "rotation": "roll about the light's axis, default 0",
        "radiance": "luminance of the face 0...65504, default 8",
        "color": "linear RGB, default white", "temperature": "kelvin 1667...25000, instead of color",
        "softness": "edge falloff as a fraction of the size 0...1, default 0.15", "inner": "ring only: hole diameter as a fraction of width 0...0.95, default 0.6"
    ])

    static let environmentCommands: [String: Operation] = [
        "generateEnvironment": Operation("Make a 2:1 equirectangular HDR environment from a recipe and register it as an environment asset for environment.skyLight {map: name}. Layers, all optional, compose in order: sky or backdrop, stars, moon, sun, clouds, studio lights, then ground below the horizon. Returns mean and peak radiance, upward irradiance, the dominant light direction and, for a sun, a sunColor to use in raster renders. For path-traced lighting by the image's own sun, set environment.sunColor [0,0,0]. " + angles + " " + brightness, required: ["name"], [
            "name": "environment asset key",
            "path": "output .hdr (Radiance, default @environments/<name>.hdr) or .exr (OpenEXR)",
            "pixelType": "exr only: half (default) or float",
            "width": "even 256...16384, default 2048; the height is half the width. Files wider than 8192 load at half size.",
            "seed": "unsigned 32-bit seed for clouds and stars, default 1",
            "sky": "sky layer, or null with from", "backdrop": "studio backdrop instead of a sky, or null with from",
            "sun": "sun disc, or null with from", "moon": "moon disc, or null with from",
            "clouds": "cloud layer, or null with from", "stars": "star layer, or null with from",
            "ground": "ground layer, or null with from", "lights": "up to 64 studio lights; null with from removes them",
            "from": "an environment made by generateEnvironment: start from its recipe, then apply the fields given here, e.g. only width to remake it at another size",
            "previewOnly": "check the recipe and path and report file bytes, memory and an estimated time from a 256-wide trial, without writing",
            "overwrite": "replace a differing file at path, default false"
        ]),
        "captureEnvironment": Operation("Render the current scene in every direction from one point into a 2:1 equirectangular HDR image in world axes and register it as an environment asset. Use it to light other scenes or an object placed at that point with environment.skyLight {map: name}. Path traced by default; the image wraps seamlessly and has no pinch at the poles.", required: ["name"], [
            "name": "environment asset key",
            "path": "output .hdr (default @environments/<name>.hdr) or .exr",
            "pixelType": "exr only: half (default) or float",
            "position": "[x,y,z] world point to capture from, default the current camera position",
            "width": "even 64...16384, default 1024",
            "mode": "trace (default, CPU path tracing) or raster (six software views, faster but without path-traced light)",
            "samples": "trace only: samples per pixel 1...4096, default 64",
            "bounces": "trace only: 1...16, default 3",
            "seed": "unsigned 32-bit sampling seed, default 0",
            "exclude": "entity IDs to leave out, with their descendants: usually the object that will sit at position",
            "overwrite": "replace a differing file at path, default false"
        ])
    ]
}

extension MCPServer {
    /// Typed schema for the environment operations and their layer objects.
    func environmentParameter(_ name: String, operation: String) -> [String: JSON]? {
        let layers = ["environmentSky", "environmentBackdrop", "environmentDisc", "environmentClouds",
                      "environmentStars", "environmentGround", "environmentLight"]
        guard operation == "generateEnvironment" || operation == "captureEnvironment" || layers.contains(operation) else { return nil }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func choices(_ values: [String]) -> [String: JSON] { ["type": .string("string"), "enum": .array(values.map(JSON.string))] }
        func colour(_ limit: Double = 65504) -> [String: JSON] {
            ["type": .string("array"), "items": .object(number(0, limit)), "minItems": .integer(3), "maxItems": .integer(3)]
        }
        func layer(_ definition: Operation, _ label: String) -> [String: JSON] {
            guard case .object(var shape) = filmSchema(definition, name: label) else { return [:] }
            shape["type"] = .array([.string("object"), .string("null")])
            return shape
        }
        switch (operation, name) {
        case (_, "seed"): return number(0, 4294967295, integer: true)
        case (_, "overwrite"), (_, "previewOnly"), (_, "inImage"): return ["type": .string("boolean")]
        case (_, "pixelType"): return choices(EXRPixelType.allCases.map(\.rawValue))
        case ("generateEnvironment", "width"): return number(256, 16384, integer: true)
        case ("captureEnvironment", "width"): return number(64, 16384, integer: true)
        case ("generateEnvironment", "sky"): return layer(Catalog.environmentSky, "environmentSky")
        case ("generateEnvironment", "backdrop"): return layer(Catalog.environmentBackdrop, "environmentBackdrop")
        case ("generateEnvironment", "sun"), ("generateEnvironment", "moon"): return layer(Catalog.environmentDisc, "environmentDisc")
        case ("generateEnvironment", "clouds"): return layer(Catalog.environmentClouds, "environmentClouds")
        case ("generateEnvironment", "stars"): return layer(Catalog.environmentStars, "environmentStars")
        case ("generateEnvironment", "ground"): return layer(Catalog.environmentGround, "environmentGround")
        case ("generateEnvironment", "lights"):
            return ["type": .array([.string("array"), .string("null")]), "maxItems": .integer(EnvironmentRecipe.maximumLights),
                    "items": filmSchema(Catalog.environmentLight, name: "environmentLight")]
        case ("captureEnvironment", "position"):
            return ["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(3), "maxItems": .integer(3)]
        case ("captureEnvironment", "mode"): return choices(["trace", "raster"])
        case ("captureEnvironment", "samples"): return number(1, 4096, integer: true)
        case ("captureEnvironment", "bounces"): return number(1, 16, integer: true)
        case ("captureEnvironment", "exclude"):
            return ["type": .string("array"), "items": .object(["type": .string("string")]), "maxItems": .integer(4096)]
        case ("environmentSky", "model"): return choices(EnvironmentRecipe.Sky.Model.allCases.map(\.rawValue))
        case ("environmentSky", "turbidity"): return number(1, 10)
        case ("environmentSky", "groundAlbedo"), ("environmentGround", "mirror"), ("environmentClouds", "coverage"),
             ("environmentClouds", "density"), ("environmentStars", "density"), ("environmentStars", "brightness"),
             ("environmentDisc", "softness"), ("environmentDisc", "limb"), ("environmentLight", "softness"):
            return number(0, 1)
        case ("environmentSky", "intensity"): return number(0, 1000)
        case (_, "elevation"): return number(-90, 90)
        case (_, "azimuth"), ("environmentLight", "rotation"): return number(-1e6, 1e6)
        case ("environmentSky", "exponent"): return number(0.05, 8)
        case ("environmentBackdrop", "spread"): return number(0.1, 180)
        case ("environmentDisc", "size"): return number(0.05, 30)
        case ("environmentDisc", "irradiance"): return number(0, 1e6)
        case ("environmentDisc", "radiance"): return number(0, 1e9)
        case (_, "temperature"): return number(1667, 25000)
        case ("environmentClouds", "scale"): return number(0.1, 10)
        case ("environmentClouds", "height"): return number(0.25, 4)
        case ("environmentClouds", "color"): return colour(16)
        case ("environmentGround", "color"): return colour(1)
        case (_, "color"), (_, "zenith"), (_, "horizon"), (_, "nadir"), (_, "top"), (_, "bottom"): return colour()
        case ("environmentStars", "spread"): return number(0, 12)
        case ("environmentGround", "haze"): return number(0, 90)
        case ("environmentLight", "shape"): return choices(EnvironmentRecipe.StudioLight.Shape.allCases.map(\.rawValue))
        case ("environmentLight", "width"), ("environmentLight", "height"): return number(0.1, 170)
        case ("environmentLight", "radiance"): return number(0, 65504)
        case ("environmentLight", "inner"): return number(0, 0.95)
        default: return ["type": .string("string")]
        }
    }
}
