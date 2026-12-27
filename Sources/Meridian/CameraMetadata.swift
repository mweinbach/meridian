import Foundation

/// Projection at the output gate, after staging, animation and shot trims.
/// Units are millimetres and radians for perspective, metres for parallel views.
public struct CameraMetadata: Codable, Equatable, Sendable {
    public let aspect: Double
    public let sensorHeightMM, focalLengthMM, fovY, fStop, focusDistance: Float?
    public let sensorWidthMM, fovX: Float?
    public let orthographicHeight: Float?
    public let roll, near, far: Float

    init(_ eye: Camera, aspect: Double) {
        self.aspect = aspect
        roll = eye.roll ?? 0
        near = eye.near
        far = eye.far
        orthographicHeight = eye.orthographicHeight
        sensorHeightMM = eye.isOrthographic ? nil : eye.gateHeightMM
        focalLengthMM = eye.isOrthographic ? nil : eye.gateHeightMM / (2 * eye.verticalExtent)
        sensorWidthMM = eye.isOrthographic ? nil : eye.gateHeightMM * Float(aspect)
        fovX = eye.isOrthographic ? nil : 2 * atanf(eye.verticalExtent * Float(aspect))
        fovY = eye.isOrthographic ? nil : eye.fovY
        fStop = eye.isOrthographic ? nil : eye.lens?.fStop
        focusDistance = eye.isOrthographic ? nil : eye.lens.map { $0.focusDistance ?? 5 }
    }
}

extension Camera {
    public var gateHeightMM: Float {
        lens?.sensorHeightMM ?? pinholeSensorHeightMM ?? CameraRig.defaultSensorHeightMM
    }

    public func metadata(aspect: Double) -> CameraMetadata { CameraMetadata(self, aspect: aspect) }
}
