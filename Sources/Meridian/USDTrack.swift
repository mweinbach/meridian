import Foundation

/// Geometry of one draw in its entity's local frame, with USD's bottom-left UV origin.
struct USDMeshSample: Equatable {
    var points: [V3] = []
    var normals: [V3] = []
    var uvs: [V2] = []
    var indices: [UInt32] = []
    var material = ""
}

/// Per-entity animation channels. Each channel stores only changes.
struct USDTrack {
    let id: String
    let parent: String?
    let first: Int
    var name = ""
    var matrices: USDCurve
    var visible: [(Int, Bool)] = []
    var parts: [[(Int, USDMeshSample)]] = []
    var deforms = false
    var light: PointLight?
    var areaLight: AreaLight?
    var areaTransform: USDAffine?
    var areaLightCurves: USDAreaLightCurves?
    var visualMaterial: String?
    /// Exports that sample every channel animate the light and material factors.
    var lightCurves: USDLightCurves?
    var camera: USDCameraCurves?
    var looks: [Material] = []
    var lookKey: [Float] = []
    var animatedLooks: [Int]?
    var last = 0
    var polygon: USDPolygonMesh?
    var skeleton: USDSkelTrack?
    var volume: USDVolume?

    static func record<T: Equatable>(_ value: T, at time: Int, in channel: inout [(Int, T)]) {
        if channel.last?.1 != value { channel.append((time, value)) }
    }

    /// The entity fields that feed its draws' constant material factors.
    static func lookKey(_ e: Entity) -> [Float] {
        [e.color.x, e.color.y, e.color.z, e.emission.x, e.emission.y, e.emission.z, e.metallic, e.roughness, e.alphaCutoff ?? 0]
    }
}
