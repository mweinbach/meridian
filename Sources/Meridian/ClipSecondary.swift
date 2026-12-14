import Foundation

extension Game {
    func secondaryClip(scene: GLTFScene, model: String, rig: inout ClipRig, recipe: ClipRecipe, tolerance: PoseTolerance) throws -> PoseClip {
        throw TrackError("todo")
    }
    func transitionClip(scene: GLTFScene, model: String, rig: ClipRig, limbs: ClipLimbs, recipe: ClipRecipe,
                        tolerance: PoseTolerance) throws -> (PoseClip, Double) {
        throw TrackError("todo")
    }
}
