import Foundation

/// Captured `UsdVol` `OpenVDBAsset` payload referenced by a `def Volume` prim.
struct USDVolume {
    let file: String
    let grids: [String]
    let data: Data

    /// Capture an active `SmokeVolume` grid in entity-local `[-0.5, 0.5]^3` space so the
    /// enclosing `def Volume` prim's `xformOp:transform` places it without double-transforming.
    static func capture(_ entity: Entity, in game: Game, fileName: String) throws -> USDVolume? {
        guard let settings = entity.smokeVolume, settings.isEnabled else { return nil }
        guard game.smokeStates[entity.id]?.hasActiveContent == true || settings.resolvedAmbientDensity > 0 else {
            return nil
        }
        let (encoded, _) = try game.encodeSmokeVDB(entity: entity.id, localSpace: true)
        return USDVolume(file: fileName, grids: encoded.grids, data: encoded.data)
    }

    func writeRelationships(primPath: String, out: inout USDText) {
        for grid in grids {
            out.line("rel field:\(grid) = <\(primPath)/\(grid)>")
        }
    }

    func writeAssets(out: inout USDText) {
        for grid in grids {
            out.open("def OpenVDBAsset \(USDNumber.quoted(grid))")
            out.line("token fieldDataType = \"float\"")
            out.line("token fieldName = \(USDNumber.quoted(grid))")
            out.line("asset filePath = @./\(file)@")
            out.close()
        }
    }
}
