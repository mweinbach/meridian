# Shallow water in lakes and channels

Use `Entity.basin` for a flood front, a flowing reach or a pool with a changing shoreline. A square grid carries water depth and horizontal momentum. Gravity, the shape of the bed and friction determine where the water moves. A dry channel can fill, a wave can divide around a rock, and rising water can overtop a low wall.

Choose [free-surface liquid](Liquids.md) for a nozzle, detached droplets or an enclosed tank with vertical currents. Choose the [coastal ocean](CoastalWater.md) for offshore swell, breaking waves and cascades.

Foam and [water sound](FluidSound.md) use the same measured fronts. `BasinState.dissipatedEnergy` records the hydraulic loss available after spray launch and viscous heating, in joules. The `acoustics` command reports how much of that work reaches an active source. A resting lake emits no hydraulic sound.

## Wet lines on piers and banks

Opaque solids touching a basin pick up a dark, glossy film. Current
depth and recent high water come from the simulated columns. A timber
post holds a wider damp band than a steel fitting. A moving buoy carries
its wet mark with it. See [basin wetness](BasinWetness.md) for the
physical settings, inspection steps and limits.

## Release a reservoir around a sill

Run this from the repository root with the release CLI built. The command opens a temporary session in memory. It writes no scene or asset files.

```sh
.build/release/meridian serve <<'JSONL'
{"op":"reset","terrain":false}
{"op":"physics","gravity":9.80665,"waterDensity":1000}
{"op":"put","name":"Sill","position":[0,0.5,0],"scale":[0.5,1,2.5],"surface":"stone"}
{"op":"put","name":"Channel","basin":{"columns":64,"rows":32,"cellSize":0.125,"level":0.5,"fillMax":[0.375,1],"highResolution":true}}
{"op":"bakeBasinBed","name":"Channel","sources":["Sill"]}
{"op":"basinReport","name":"Channel"}
{"op":"basinSample","name":"Channel","xz":[-2.5,0]}
{"op":"basinSample","name":"Channel","xz":[1,1.75],"ticks":60}
{"op":"assert","path":"/tick","equals":0}
{"op":"step","ticks":60}
{"op":"adjustBasin","name":"Channel","xz":[-2.5,0],"radius":0.4,"volume":0.05,"velocity":[0.4,0]}
{"op":"adjustBasin","name":"Channel","xz":[-2.5,0],"radius":0.4,"volume":-0.02}
{"op":"basinReport","name":"Channel"}
JSONL
```

The channel measures 8 × 4 m. The reservoir covers the first 3 m at 0.5 m depth. The first report gives **6 m³, 6,000 kg and 768 wet cells**. The upstream probe reads **4,903.325 Pa** of gauge pressure. The sill leaves a 0.75 m passage at each end.

The downstream probe looks one second ahead through the positive Z passage. The assertion checks that the live clock is still at tick zero. After advancing the scene, the last two edits pour 50 litres into the moving water and withdraw 20 litres. Expect about **6.03 m³** in the final report.

For [MCP](AgentProjects.md), call the operation names directly and omit `op` from each argument object. Start in a separate session if you use `reset`. The command clears the running scene. In an existing scene, choose unique entity names and place the two objects relative to the same origin.

## Set the grid and bed

The basin entity uses the unit cube, unit scale, no parent and no collider. It stays stationary and can rotate about Y. Its position sets the center in XZ and the local Y datum. The renderer replaces the cube with the simulated surface. Provide visible shore geometry separately.

| Field | Units and behavior |
| --- | --- |
| `columns`, `rows` | 2–512 each, at most 65,536 cells total. Defaults to 64 × 32. |
| `cellSize` | Square cell width in metres, 0.05–100. Defaults to 0.125. |
| `level` | Initial free-surface elevation in local metres, −1,000 to 1,000. Default 0.5. Initial wet depth cannot exceed 100 m. |
| `fillMin`, `fillMax` | Normalized XZ rectangle from the negative corner. A cell starts filled if its center is at or above the lower bounds and below the upper bounds. Default is the full grid. |
| `initialVelocity` | Local [vx, vz] in m/s, up to 100 m/s. Default zero. |
| `bed` | One local elevation per cell, −1,000 to 1,000 m. The first value belongs to the negative XZ corner. X increases within a row, Z between rows. Omit or clear with `null` for a flat floor at zero. |
| `patches` | Up to 256 rectangles. Each has a local XZ `center`, full XZ `size` and absolute local `height`, all in metres. Later rectangles replace earlier elevations. |
| `friction` | Manning roughness coefficient, 0–1 s/m¹ᐟ³. Default 0.025. Zero disables bed drag. |
| `highResolution` | Set `true` to preserve smaller waves with a second-order transport scheme. Default `false`. |

Changing `friction` or `highResolution` preserves the running water. Changing grid dimensions, initial fill, initial velocity or bed reseeds it. A partial `put` merges the supplied top-level fields, so `{"op":"put","name":"Channel","basin":{"friction":0.04}}` adjusts drag on the existing channel.

Use `bakeBasinBed` with a list of static entity IDs, `"terrain":true` for a scene with terrain, or both. The bake projects the full mesh triangles and keeps the highest surface at each cell center. Uncovered cells fall back to zero. Manual patches apply last. To reopen the middle of a baked sill, for example, use the following local edit.

```json
{"op":"put","name":"Channel","basin":{"patches":[{"center":[0,0],"size":[0.5,0.75],"height":0}]}}
```

A bed stores one height per cell. Leave overhead bridges out of the source list so the bridge deck does not block the current. Select a cell size small enough to resolve narrow openings. Rebuild the bed after moving its source geometry. The patch above changes hydraulics only, so model the opening in the visible sill as well.

## Sample and drive the flow

- `basinSample` reads the cell containing a **world** XZ point. It returns world bed and surface elevations, depth, world XZ velocity, the tick and bed pressure in pascals. Pressure is density × gravity × depth. A dry cell reads zero depth. A point outside the grid returns `null`.
- `basinReport` integrates volume, mass, local XZ momentum and mechanical energy, with potential energy relative to the basin’s Y datum. It includes peak speed, maximum depth, wet cell count and the number of adaptive substeps in the last tick.
- Both probes accept `ticks` from 0 to 216,000. Positive offsets advance an isolated copy. A paused director stays paused in the live game.
- `adjustBasin` uses a **world** XZ center and a positive radius in metres. Supply a signed `volume` in m³ or a world XZ `velocity` change in m/s, or both. Water enters with zero horizontal momentum. A drain removes momentum in proportion to the water it takes. Any velocity change applies afterward. The returned `appliedVolume` reflects the actual change, including insufficient water or a local fill limit of 100 m.

Radial edits taper toward the edge. If a small edit misses every cell center, it affects the containing cell. For a moving source, apply an increment each simulation tick. A 12 L/s source adds `0.0002` m³ per tick at 60 Hz. The external walls reflect water. A source or drain can change total volume.

## Use the Swift solver

```swift
import Meridian

let world = WorldPhysics(gravity: 9.80665, waterDensity: 1000)
var grid = BasinSettings(fillMax: V2(0.375, 1), highResolution: true)
grid.patches = [BasinPatch(center: .zero, size: V2(0.5, 2.5), height: 1)]
var state = BasinState(settings: grid)
for _ in 0..<60 { state.step(settings: grid, physics: world) }
let sample = state.sample(at: V2(1, 1.75), settings: grid)
let report = state.report(settings: grid, physics: world)
```

The standalone API uses local coordinates. Each entry in `state.cells` holds depth, depth × X velocity and depth × Z velocity. The last two quantities are discharges per unit width in m²/s. Save `BasinState` together with its settings and validate decoded data with `valid(for:)`. An unforced level lake can reuse its surface mesh when `step` returns `false`.

## Moving hulls, spray and pressure

Open the [Sluice No. 4 project](../Examples/Sluice/Meridian.project.json). The [recipe](../Examples/Sluice.jsonl) bakes the bed from solid geometry, including a displaced million-triangle slab. The saved control and surge start with the same hardware. `meridian run @scripts/Verify.jsonl --project Examples/Sluice` compares them.

Use `displacement` for the sealed fraction of a dynamic collider, `waterDrag` for its drag coefficient and `ballast` to lower the effective center of mass. The solver integrates the volume and first moment of the submerged portion. It samples oriented box columns or a spherical cap and, over nonuniform water, individual sphere chords. Buoyancy acts at the wet centroid. Relative velocity determines the horizontal reaction on the water. A vertical plunge can drive a radial wave. The solver removes its net horizontal impulse and limits the work to what the body transferred. A basin takes precedence over the landscape sea when both overlap the same body.

Set `spray` from 0 to 1 to cap the fraction of lost flow energy that can lift drops. It defaults to 0. A value around 0.002 is a starting point for a close breaking front. Launch removes the actual volume and momentum from the source cell, paying for lift, surface area and kinetic energy. The engine holds up to 3,072 airborne drops per basin and emits up to 128 in a tick. Gravity and air drag move the spray relative to the wind. On landing, the solver deposits water into the receiving column. A swept collision with a higher bank deposits on the incident side. Turning off new spray lets existing drops finish their flight. Save and restore preserve that flight.

`basinReport.volume` includes `airborneVolume`. Both are in cubic metres. The separate `airVolume` counts entrained gas, which travels with the advective water flux and decays according to `foamHalfLife`. It contributes optical coverage and [acoustic excitation](FluidSound.md) without adding liquid mass. [Material-dependent films](BasinWetness.md) remember the highest recent waterline on banks, pilings and moving hulls.

## How the water advances

Each 60 Hz tick uses a Courant limit based on the fastest flow and gravity wave in the basin. Each face transfers the same volume and advective momentum out of one cell and into its neighbor. The HLL flux uses a faster rarefaction speed at a dry front. Hydrostatic reconstruction accounts for the pressure against uneven bed steps, keeping a lake level even while another part of the grid is in motion. The solver retains films at or below 10 µm as stored volume and suppresses their velocity.

The faster mode takes a constant state in each cell. The higher-resolution mode reconstructs limited slopes of free-surface height and velocity, then uses a two-stage Runge–Kutta step. Both integrate quadratic Manning drag in a way that cannot reverse a current. Gravity and water density come from the scene’s `physics` settings. Density scales pressure, mass, momentum and energy. With uniform density, changing it alone leaves the free gravity-wave speed unchanged.

The time step shrinks for faster currents, deeper water, stronger gravity and finer grids. If a probe repeatedly reports 512 substeps, the solver has reached its work limit and the fluid can fall behind world time. Increase cell width or reduce extreme velocities. The solver limits pathological front velocities to 1,024 m/s. Ordinary gameplay should stay well below both limits.

A depth-averaged solver assumes a single free surface and hydrostatic vertical pressure. It cannot represent an overturning crest, an underwater tunnel or stacked sheets of water at the same XZ point.

## Viscosity between water columns

Set `physics.dynamicViscosity` in Pa·s to diffuse a fast current into neighboring water. Bed friction still controls drag against the floor. For example, this command uses Meridian’s reference dynamic viscosity for water with a density of 1,000 kg/m³.

```json
{"op":"physics","waterDensity":1000,"dynamicViscosity":0.0010016}
```

The horizontal diffusion rate is dynamic viscosity divided by density, in m²/s. Each accepted substep solves both momentum components implicitly along X and Z. Only the submerged overlap between adjacent cells conducts momentum. Dry banks and perched water stay separate. Higher viscosity damps shear without adding gravity-wave substeps. Zero or `null` disables the extra solve.

`basinReport.viscousHeat` gives the mechanical energy converted to heat in the last tick, in joules. The field is omitted when no heat was produced. This energy cannot also lift spray, form bubbles or excite water sounds. The solver tracks the loss without simulating a temperature field. Use `swift test -c release -j 4 --filter BasinViscosityTests` to check diffusion against a decaying cosine profile and test extreme viscosity over uneven depths.

## Rendering the water surface

The surface ends at the wet boundary. When a film on a ledge sits above a pool, the renderer keeps their surfaces and currents separate. At high detail it fits their common edge using nearby bed heights. A mapped surface carries the local current in texture repeats per second. Flow convergence, shear, steep drops and transported bubbles affect the visible foam.

For close shots, `highResolution` also rounds the rendered surface between cells. Each connected pair contributes equal and opposite height corrections, limited by the shared depth and cell width. Steep edges receive a shared midpoint whose elevation stays between its endpoints. Flat areas keep their original triangle count. These rendering steps leave the solver state, reported volume and gameplay samples unchanged. Use `basinSample` for the actual cell average near a sharp front.

On the M5 Ultra, reconstructing a mapped 160 × 72 test surface took **1.56 ms** at standard detail and **2.43 ms** at high detail (median of 60 release runs, with 1.64 and 2.48 ms at p95). Both used the same water state. The test produced 23,506 and 29,162 triangles respectively. These times exclude simulation and drawing. Repeat with `MERIDIAN_MEASURE_BASINS=1 swift test -c release -j 4 --filter BasinSurfaceTests/testRefinementBudget`.

## Reproduce the checks

```sh
MERIDIAN_MEASURE_BASINS=1 swift test -c release -j 4 --filter BasinSolverTests
```

The suite checks a dry-bed dam release against Ritter’s expansion fan, switches gravity and transport order, compares flow around and over barriers, verifies drag and impulse balance, and resumes an energetic moving front from a saved state. The timing fixture measures 120 active ticks after 12 warm-up ticks over a varying bed. All cells start wet with a current of [1.25, 0.15] m/s. These are solver-only costs, excluding mesh generation, drawing and scene interaction.

An Apple M5 Ultra running the Swift release build on December 10, 2026 UTC recorded the following times per tick, in milliseconds. Each grid used two adaptive substeps per tick. Relative volume drift across all eight runs stayed below 6.2 × 10⁻⁹.

| Grid | First order median | First order p95 | Second order median | Second order p95 |
| --- | ---: | ---: | ---: | ---: |
| 64 × 32 | 0.126 | 0.130 | 0.343 | 0.368 |
| 128 × 64 | 0.521 | 0.553 | 1.391 | 1.469 |
| 256 × 128 | 2.140 | 2.196 | 5.582 | 5.816 |
| 256 × 256 | 4.273 | 4.354 | 11.235 | 11.477 |

In a separate 1 m deep channel, a standing wave with 1 cm amplitude and 6 m wavelength retained **52.1% of its amplitude** after one period at first order and **94.6%** at second order. Both used 24 cells per wavelength with bed drag disabled. Start with the higher order for a close view of reflected ripples. For a 60 Hz game, include the mesh and the rest of the frame in the 16.67 ms budget before choosing the largest grid.
