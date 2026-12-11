import Foundation

/// A passive volume tracer. It shares the hydraulic face fluxes, so a
/// foam patch cannot cross a dry ridge just because its UVs point across it.
enum BasinFoam {
    // Optical coverage from the projected areas of bubbles in a column.
    // A 0.9 mm representative radius keeps the map resolution independent.
    static let radius: Float = 0.0009
    static func coverage(_ depth: Float) -> Float {
        depth > 0 ? 1 - expf(-0.75 * depth / radius) : 0
    }

    static func decaying(_ air: [Float], halfLife: Float) -> [Float]? {
        let decay = exp2f(-Float(Game.timeStep) / halfLife)
        let result = air.map { $0 * decay }
        return (result.max() ?? 0) > 1e-8 ? result : nil
    }

    @discardableResult
    static func produce(in air: inout [Float], cells: [V3], bed: [Float], energy: Double,
                        settings: BasinSettings, physics: WorldPhysics,
                        landings: [BasinSpray.Landing]? = nil) -> BasinExcitation? {
        let decay = exp2f(-Float(Game.timeStep) / settings.foamHalfLife)
        var peak: Float = 0
        for i in air.indices {
            air[i] = cells[i].x > BasinState.dryDepth ? min(cells[i].x, max(0, air[i] * decay)) : 0
            peak = max(peak, air[i])
        }
        var excitation: BasinExcitation?
        if energy > 0 && settings.aeration > 0 {
            var model = BasinExcitation(settings: settings, physics: physics)
            model.receive(landings, physics: physics)
            let flowLoss = max(0, energy - model.landingEnergy)
            let area = settings.cellSize * settings.cellSize
            let rhoG = Float(physics.waterDensity * physics.gravity)
            let surfaceWork = 3 * Float(physics.interfaceTension) / radius
            if flowLoss > 0 {
                var sources = [Float](repeating: 0, count: cells.count)
                for i in cells.indices {
                    let q = model.accumulate(i, grid: settings, cells: cells, bed: bed)
                    guard q.power > 0 else { continue }
                    // For gas volume V at radius r, new surface area is 3V/r.
                    // Work per cubic metre also includes hydrostatic pressure.
                    let cost = surfaceWork + rhoG * q.head
                    if cost > 0 { sources[i] = q.power * q.airFraction / (area * cost) }
                }
                if model.work.energy > 0 {
                    if air.isEmpty { air = [Float](repeating: 0, count: cells.count) }
                    let sourceTime = settings.aeration * Float(min(Game.timeStep, flowLoss / model.work.energy))
                    for i in cells.indices where sources[i] > 0 {
                        air[i] = min(0.25 * cells[i].x, air[i] + sources[i] * sourceTime)
                        peak = max(peak, air[i])
                    }
                }
            }
            for hit in landings ?? [] where hit.head > 0 {
                let i = hit.cell, cost = surfaceWork + rhoG * hit.head
                guard cells[i].x > BasinState.dryDepth, cost > 0 else { continue }
                if air.isEmpty { air = [Float](repeating: 0, count: cells.count) }
                let work = Float(hit.energy * hit.airFraction(physics)) * settings.aeration
                air[i] = min(0.25 * cells[i].x, air[i] + work / (area * cost))
                peak = max(peak, air[i])
            }
            excitation = model
        }
        if peak <= 1e-8 { air = [] }
        return excitation
    }
}
