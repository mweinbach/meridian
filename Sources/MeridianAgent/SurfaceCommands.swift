import Meridian

extension Catalog {
    static let basin = Operation("Conservative shallow water in a stationary, yawable domain. Center the unit cube at the local bed datum and leave collisions off.", [
        "columns": "2...512 along X. At most 65536 cells in the grid.",
        "rows": "2...512 along Z", "cellSize": "square cell edge length 0.05...100 m",
        "level": "initial free surface Y relative to basin origin, ±1000 m, maximum initial depth 100 m",
        "fillMin": "normalized low [x,z] fill corner, default [0,0]", "fillMax": "normalized high [x,z] corner, default [1,1]",
        "initialVelocity": "initial local [vx,vz] m/s, speed ≤ 100",
        "bed": "row-major local Y values ±1000 m, X fastest, null for a flat base",
        "patches": "up to 256 rectangular bed edits applied in order",
        "highResolution": "second-order reconstruction and time integration for lower dissipation, default false",
        "aeration": "share of turbulent work that can form entrained bubbles, 0...1, default 0.003",
        "foamHalfLife": "seconds to halve residual gas volume, 0.01...60, default 0.65",
        "spray": "maximum share of lost flow energy used to eject water, 0...1, default 0. Try 0.002 for a breaking front.",
        "friction": "Manning roughness 0...1, default 0.025"
    ])
    static let basinPatch = Operation("A rectangular bed or barrier in basin coordinates.", required: ["center", "size", "height"], [
        "center": "local [x,z] center in m", "size": "positive full [width,depth] in m", "height": "local top Y in m, ±1000"
    ])
    static let surfaceZone = Operation("A smooth control in atlas coordinates.", required: ["center", "spread", "weight"], [
        "center": "normalized [u,v]", "spread": "one standard deviation [u,v]", "weight": "signed coverage change -1...1"
    ])
    static let liquid = Operation("A stationary, yawable liquid volume. Use the unit cube without a rigid collider. Dimensions are full extents in meters.", [
        "size": "[width, height, depth] in local meters", "spacing": "rest particle spacing in meters, 0.002...4",
        "budget": "realTime (default, \(LiquidBudget.realTime.particles) particles) or offline (\(LiquidBudget.offline.particles) particles, for baking). Controls the allocation limit without reseeding.",
        "backend": "cpu (default) or metal for pressure. Inspect liquidReport.performance for completed work and fallback.",
        "refineSurface": "locally subdivide thin and curved free surfaces within a fixed vertex budget, default false",
        "spray": "impact foam and airborne optical tracers, 0...1, default 0",
        "fillMin": "initial normalized corner measured from the domain minimum", "fillMax": "opposite normalized corner",
        "initialVelocity": "local m/s", "gravity": "local acceleration vector in m/s² or null to inherit world gravity",
        "density": "kg/m³, 1...20000, or null to inherit world water density",
        "dynamicViscosity": "optional tank override for physical shear viscosity in Pa·s, 0...1000. Null inherits world physics",
        "surfaceTension": "surface tension in N/m, 0...1. Null uses the original uncoupled capillary appearance.",
        "twoWay": "transfer momentum to dynamic colliders, default true",
        "viscosity": "legacy numerical velocity smoothing per tick, 0...1, independent of physical viscosity",
        "aeration": "entrained air from turbulent breaking flow, 0...1, default 0",
        "iterations": "pressure iterations per substep", "substeps": "integration substeps",
        "collisions": "use scene boxes, spheres, capsules, cylinders, hulls, decomposed parts and mesh triangles. Triggers pass through",
        "jet": "optional recirculating pump, null to remove"
    ])
    static let liquidJet = Operation("A local pump acting on existing water.", required: ["center", "radius", "velocity"], [
        "center": "position relative to the tank center", "radius": "pickup radius in meters", "velocity": "outlet velocity in m/s",
        "nozzleRadius": "optional metered circular outlet in meters, up to the smaller of radius and 0.6 times spacing",
        "turbulence": "metered turbulence as a fraction of outlet speed, 0...0.25"
    ])
    static let skin = Operation("Cosmetic surface film independent of rain. Coverage approaches equilibrium on the game clock.", [
        "initialOil": "starting coverage 0...1", "oil": "equilibrium coverage 0...1",
        "halfTime": "seconds to halve the distance to equilibrium", "oilMap": "read local coverage from ORM blue on nonmetal skin"
    ])
    static let fabric = Operation("Physical fabric preset with optional material overrides. Warp follows V, weft follows U.", [
        "preset": "cotton, canvas, wool, silk or nylon", "substeps": "1...4 solver substeps, default 2",
        "selfCollision": "reduce intersections between nonadjacent portions", "arealDensity": "dry kg/m²",
        "warpCompliance": "meters per newton in the warp", "weftCompliance": "meters per newton in the weft",
        "shearCompliance": "skew compliance between warp and weft, lower is stiffer", "bendCompliance": "fold compliance",
        "foldProfile": "1...4 signed rest turns in radians (−π...π) across equal bands of the pinned edge. Omit for flat cloth.",
        "dropProfile": "1...4 signed rest turns in radians (−π...π) along the drop from the seam to the free end.",
        "drag": "air and water drag coefficient 0...3", "absorbency": "absorbed water mass per unit dry mass 0...3",
        "fiberDensity": "fiber density in kg/m³ for buoyancy, 100...20000, default from preset",
        "friction": "contact friction 0...2", "thickness": "contact thickness in meters"
    ])
    static let contactResponse = Operation("Opt in to swept moving contacts and bounded dynamic prop response.", [
        "clearance": "extra separation in world metres, 0...0.02, default 0.002",
        "friction": "moving-frame friction multiplier, 0...2, default 1",
        "impulseLimit": "total dynamic prop impulse per wearer per tick in N·s, 0...0.25, default 0.04. Zero disables feedback"
    ])
    static let garment = Operation("A fitted cage over animated model parts. The first part drives the hem and attached trims.", required: ["parts", "pinY", "hemY"], [
        "parts": "indices of cloth and trim parts", "pinY": "top of the simulated region in rest meters",
        "hemY": "bottom of the simulated region", "center": "XZ center", "radius": "XZ fit radius",
        "maxDisplacement": "maximum offset from the animated surface", "stiffness": "recovery 0...1",
        "damping": "velocity damping 0...1", "windResponse": "multiplier 0...4", "capsules": "bone-relative body contacts",
        "fabric": "material preset name", "collisions": "project against terrain and solid scene props, default false",
        "selfCollision": "separate nonadjacent folds, default false", "contactLayer": "0...15, outer bands yield to lower layers",
        "openSeam": "cut at an angle in radians from +Z toward +X, -pi...pi, omit for a closed wrap",
        "rigidParts": "distinct non-driver entries from parts to move as rigid hardware",
        "contactResponse": "optional moving contact settings for body capsules, lower layers and enabled world collisions"
    ])
    static let garmentCapsule = Operation("A joint-driven capsule in character bind coordinates.", required: ["joint", "start", "end", "radius"], [
        "joint": "joint name on this model", "start": "first end in bind space", "end": "last end in bind space",
        "radius": "capsule radius in meters"
    ])
}
