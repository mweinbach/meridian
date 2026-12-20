import Foundation

public struct USDImportOptions: Sendable, Equatable {
    /// Asset key prefix and the subfolder for written meshes and textures.
    public var name: String
    /// Project-relative folders; files go to `<folder>/<name>/`.
    public var modelFolder = "models"
    public var textureFolder = "textures"
    /// Attach imported roots under this entity, keeping their world placement.
    public var parent: String?
    public var camera = true
    public var lights = true
    /// Every `Camera` prim also becomes a camera entity with its lens.
    public var cameras = false
    /// A `DomeLight` with a lat-long EXR or Radiance texture becomes the sky light.
    public var dome = false
    /// Time-sampled transforms of imported meshes and camera entities become
    /// property tracks of a new sequence with this name.
    public var sequence: String?
    /// Samples read per animated prim before the import is refused.
    public var maxSamples = 100_000
    /// Meshes with n-gons, creases or subdivision become polygon-modelled shapes.
    public var polygons = false
    /// `SkelRoot` prims with `Skeleton` and skinned meshes become Meridian skeletons,
    /// skinned models, and (when `SkelAnimation` is bound) `PoseClip` assets.
    public var skeletons = true
    /// On macOS, automatically convert binary `.usdc` layers (`PXR-USDC`) to temporary
    /// `.usda` via `usdcat` before parsing. Ignored on other platforms.
    public var convertBinary = true

    public static let maximumSamples = 1_000_000

    public init(name: String, modelFolder: String = "models", textureFolder: String = "textures",
                parent: String? = nil, camera: Bool = true, lights: Bool = true) {
        self.name = name
        self.modelFolder = modelFolder
        self.textureFolder = textureFolder
        self.parent = parent
        self.camera = camera
        self.lights = lights
    }
}

public struct USDImportReport: Codable, Sendable, Equatable {
    public var entities: [String] = []
    public var materials: [String] = []
    public var assets: [String] = []
    public var lights = 0
    public var camera = false
    public var sun = false
    public var warnings: [String] = []
    /// Set only by the options that add them.
    public var sky: Bool?
    public var sequence: String?
    public var tracks: Int?
    public var shapes: [String]?
    public var skeletons: [String]?
    public var poseClips: [String]?
}
