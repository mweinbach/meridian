# Volumetric Smoke, Fire, and Local Fog

Meridian supports deterministic 3D Eulerian smoke and fire domains plus static heterogeneous local fog boxes. All settings live on `Entity` (`smokeVolume` and `smokeEmitter`), so saved scenes, agent commands, and Studio's inspector share the same data model.

When a scene has zero active smoke volumes, simulation does not allocate grids and all five renderers skip volume passes with zero extra GPU textures or cost.

## Concepts

- **Smoke domain (`Entity.smokeVolume`)**: An oriented bounding box spanning `[-0.5, 0.5]^3 * scale` in the owning entity's world space. Entities carrying `smokeVolume` do not draw their backing mesh. Setting `hidden: true` on the entity hides the rendered volume; setting `enabled: false` disables both simulation and rendering. Up to 8 active volumes render per frame (in sorted entity ID order).
- **Smoke emitter (`Entity.smokeEmitter`)**: Injects target density, temperature, fuel, and velocity (rotated by the emitter's orientation) into every overlapping enabled domain. Emitters continue emitting when their backing entity is `hidden: true`.
- **Static local fog**: Setting `ambientDensity` on a `smokeVolume` adds instant heterogeneous fog at tick 0 with no emitters or grid allocation. Combine `ambientDensity` with `noiseAmount` and `noiseScale` for 3D fBM breakup.
- **Obstacles and force fields**: Solid colliders (`box`, `sphere`, `cylinder`, `capsule`, excluding triggers and the domain itself) and active terrain are voxelized into a solid mask each tick so smoke flows around them. Active `ForceField` components (wind, point, vortex, turbulence, drag) accelerate the velocity grid directly via `ForceField.netForce`.

## Choosing a resolution

Use the default `32x32x32` for layout and timing. For an offline bake, put extra cells along the direction where the plume needs more detail. The solver uses the exact dimensions you enter. It allocates a grid only when a live field exists or an emitter overlaps the domain. Static fog can render from a single empty texel.

- Each axis accepts 8 through 256 cells. A domain can contain up to 4,194,304 cells. Both `128x128x128` and `256x128x128` fit. A `256x256x256` cube does not.
- A domain with an axis above 128 or more than 1,048,576 cells puts the scene under an 8,388,608-cell budget. This counts every configured domain, including disabled domains that can retain live state. Scenes entirely within the original limits retain their behavior.
- The projection budget is 134,217,728 cell updates per domain per tick. Multiply the cell count by `pressureIterations`. The full-size grid allows 32 iterations, and `128x128x128` allows 64. Over-budget edits fail before allocation. The solver never silently reduces the grid or iteration count.
- The Studio inspector shows the estimated solver memory and maximum iteration count before playback. The dense CPU arrays use about 1.7 MiB at `32x32x32` and 213 MiB at `256x128x128`. Each packed render snapshot and each GPU texture add 4 bytes per cell. Cache encoding, resume checkpoints, export and independent forks require additional memory.

Use a simulation bake for long shots. The solver reuses the previous velocity planes after advection for vorticity and force fields. Above 1,048,576 cells the pressure solve skips cells beyond the reach of its current red-black iteration. This saves work on localized plumes. A fully active domain can still require a full sweep each iteration. Ordinary grids keep their original pressure sweeps.

### Sparse scalar transport

Domains with at least 32,768 cells index density, temperature and fuel in
8×8×8 bricks. The two MacCormack passes visit occupied bricks and their
26 neighbors. Fast backtraces can pull donors from outside that halo, so
the work list also includes destinations whose previous face velocities
can cross it. Empty donors contribute zero. When at least half the cells
need work, a dense pass uses the same CPU interpolation and clamping.

The correction scratch is one Float per scheduled cell, shared across all
three fields. The forward pass borrows divergence storage. Carried planes,
MAC faces, solids, diffusion and pressure stay row-major. The scene and
pressure budgets above apply even to a narrow plume. Empty domains retain
their velocity for a restart and shed solver scratch. Checkpoints store no
topology. The next tick rebuilds it directly from the restored values.

After the second active tick, `smokeReport.scalarWork` and the running Studio
inspector show occupancy, transport work including the halo and correction
scratch. The solver memory figure is still a conservative allocation budget.
Metal renderers use a paged RG16F atlas when it fits in less space than the
dense texture. The first slices index 8³ tiles with one filtered border voxel
on each face. Empty pages skip straight to a brick boundary on primary
marchers without ambient fog. Fog noise, dense grids and portable CPU
sampling remain supported. Metal accelerates rendering. Simulation and
cache continuation use the same 60 Hz CPU reference on every platform.

## Solver Pipeline

Each 60 Hz tick runs deterministically on a MAC staggered grid (`u`, `v`, `w` faces; cell-centered `density`, `temperature`, `fuel`, `pressure`, `divergence`, `solid`). Parallel sweeps split across fixed Z-slice blocks with no race conditions, yielding identical bytes on 1 and N threads.

1. Voxelize overlapping solid obstacles and terrain; clear scalars inside solid cells.
2. Advect velocity (semi-Lagrangian trilinear) and scalars (MacCormack clamped to donor 8-cell min/max).
3. Inject enabled overlapping `SmokeEmitter`s in sorted entity ID order with smooth falloff and deterministic 3D value noise.
4. Burn fuel when `kind` is `fire` or `fireAndSmoke` and `temperature > 0.2`, releasing heat (and soot when `fireAndSmoke`).
5. Apply buoyancy (`-smokeWeight * density + buoyancy * temperature` along domain-local `+Y`), vorticity confinement, and active `ForceField` accelerations.
6. Apply optional implicit Jacobi viscosity and scalar diffusion when nonzero.
7. Enforce solid/boundary face velocities and solve pressure via Red-Black Gauss-Seidel SOR, then subtract the pressure gradient.
8. Apply exponential `dissolve` decay to density and `cooling` decay to temperature.

Live `(density, temperature)` fields are packed to IEEE-754 RG16F on a `RenderVolume` and cached as `.type3D` `.rg16Float` Metal textures keyed by entity ID and `revision`.

## Rendering

All five renderers (Software raster, Metal raster, Metal 4 raster, CPU path tracer, and Metal path tracer) share the same Henyey-Greenstein phase function, physical blackbody emission curve (Kelvin to linear Rec.709 RGB with smooth fade to zero below threshold), 3D fBM fog noise, short secondary shadow march toward the sun (8 steps), sky ambient fill with upward self-occlusion, and up to 4 nearest local point lights. Rasterizers clamp each ray to scene depth before compositing with premultiplied alpha over the HDR buffer (so bloom and tone mapping catch bright fire cores).

### Fire light and overlapping domains

Use **Fire lighting** in the Smoke domain inspector or set `fireLighting`
on `setSmokeVolume`. The default `off` retains direct visible emission.
`live` integrates hot voxels into one power-weighted point light per
domain. `offline` splits the local XZ footprint into four bins and emits
up to four lights. Both use the visible flame's temperature curve, tint,
emission strength and voxel volume. These are approximate local lights.
They use the ordinary surface lighting, shadow and linking paths, with
the same limitations on occlusion as other point lights. All 32 authored
slots have priority. If fewer than four slots remain, offline uses one
light when possible. No lights are added to the saved scene.

Rays crossing more than one domain split at their box boundaries and mix
optical depths and source terms over each common interval. This uses a
homogeneous approximation within each interval. The per-domain step cap
is divided by interval length, with at least one sample per interval.
With eight intersecting domains there are at most 15 nonempty intervals.
Receiver shadows include all intersecting smoke along the light segment.

### Volumetric Shadows onto Opaque Geometry

When a scene contains zero active volumes, all five renderers skip volumetric shadow sampling completely (zero extra GPU bindings, zero shader overhead, bit-identical output). When one or more volumes are active, shadow rays march up to 16 deterministic midpoint steps per intersecting volume using Beer-Lambert extinction (`density * densityScale`), exiting early once transmittance drops below `0.005`:

- **Software raster, Metal 3 raster, and Metal 4 raster**: attenuate direct sunlight and local point lights on standard, principled, boxed, forked, faceted, and area-light surface receivers. Metal 3 and Metal 4 compile dedicated volume-shadow surface pipelines lazily on first use and bind `VolumeBatch` at `buffer(6)` and the 8 3D textures at `texture(19..26)`.
- **CPU path tracer and Metal path tracer**: attenuate sun, point, analytic area, mesh emitter, and environment shadow rays (reusing the existing `buffer(16)` and `texture(5..12)` bindings gated by `pathHasVolumes` in Metal).

## Aerodynamic Drag

Setting `dragStrength` (`0...100`) on a `SmokeVolume` couples the plume back onto overlapping dynamic rigid bodies and deformables (cloth, rope, soft bodies). Each tick samples the density-drag-weighted smoke velocity `v_smoke` and applies acceleration proportional to `dragStrength * density * (v_smoke - v_body)`, clamping the combined drag rate to `1 / dt` (matching `ForceField`) so no body or particle can overshoot local smoke velocity in a single step. Sleeping rigid islands and sleeping deformables are woken only when a non-zero plume applies acceleration above `1e-4 m/s^2`. Static fog domains (`ambientDensity > 0`, `v_smoke = 0`) act as isotropic linear damping when `dragStrength > 0`.

## Simulation Cache Persistence

`SimulationCache` and `SimulationBake` record active smoke grids (`density`, `temperature`, `fuel` when active, and staggered `u`, `v`, `w` velocity faces) using portable IEEE-754 binary16 values split into two byte planes for high XOR delta + zlib/RLE compression, and linearly interpolate them during sub-tick `present(at:)` scrubbing. Finalized bakes with active smoke also append one compressed exact Float32 `SMCK` checkpoint right before the index (for the last frame when lossless, or the last key frame when lossy) so resuming or extending a bake matches an uninterrupted run bit-for-bit; interrupted or legacy caches without a valid checkpoint replay exact Float32 smoke from frame 0. Scenes with zero smoke volumes emit no smoke columns or checkpoints and stay bit-identical. See [SimulationCache.md](SimulationCache.md) for format details.

## OpenVDB Export and `UsdVol`

`Game.exportSmokeVDB(entity:to:)` writes a pure-Foundation, uncompressed OpenVDB **file format version 224** `.vdb` file (little-endian, `COMPRESS_NONE`, library version `10.0`, deterministic 36-character ASCII UUID derived from grid contents, valid `gridPos`/`blockPos`/`endPos` stream offsets, and `Tree_float_5_4_3` hierarchy). It exports `density`, `temperature`, and (when combustion is enabled or any voxel is non-zero) `fuel`. Completely empty `8x8x8` leaf nodes are omitted. Standalone `.vdb` exports store a world-space `AffineMap` 4x4 row-vector matrix placing cell-centered voxel `(i, j, k)` at its exact world-space center inside `[-0.5, 0.5]^3 * scale`. If a domain has no live grid yet, static `ambientDensity` is sampled when non-zero; otherwise valid 0-leaf grids are written.

When `USDExportOptions.exportVolumes` is `true` (the default), `Game.exportUSD(_:)` writes a companion `<name>.vdb` beside the `.usda` (or embedded inside `.usdz`) for each enabled domain with active content or ambient density, and emits a `UsdVol` `def Volume` prim with `rel field:*` relationships and `def OpenVDBAsset` children referencing `@./<name>.vdb@`. Companion `UsdVol` `.vdb` files use an entity-local `[-0.5, 0.5]^3` `AffineMap` so the `Volume` prim's `xformOp:transform` places the grid without double-transforming.

### Numbered OpenVDB sequences

Select a domain in Studio, open **Export VDB sequence** and enter first
tick, last tick and interval. Read the open sequence's bake, or uncheck
the bake option to simulate on a copy. Choose a new destination folder.
The agent accepts either a bake or an authored sequence. Run this short
example in a fresh workspace to try both paths with the same emitter.

```jsonl
{"op":"createProject","path":"SmokeTake"}
{"op":"put","name":"fireDomain","mesh":"cube","position":[0,0,0]}
{"op":"setSmokeVolume","name":"fireDomain","resolution":[8,8,8],"kind":"fireAndSmoke"}
{"op":"put","name":"source","mesh":"sphere","position":[0,-0.25,0],"scale":[0.3,0.3,0.3],"hidden":true}
{"op":"setSmokeEmitter","name":"source","shape":"sphere","density":0.8,"temperature":1.8,"fuel":1.6,"rate":18}
{"op":"cutscene","name":"take","timeline":{"duration":6,"cameras":[{"tick":0,"position":[0,0,3]}]}}
{"op":"bakeCache","path":"scene.mcache","frames":5}
{"op":"exportSmokeVDBSequence","name":"fireDomain","path":"shot-fields","cache":"scene.mcache","firstTick":0,"lastTick":4,"every":2}
{"op":"exportSmokeVDBSequence","name":"fireDomain","path":"take-fields","sequence":"take","firstTick":1,"lastTick":4,"every":1}
```

Ticks are inclusive at 60 Hz. Tick zero is the bake start or sequence
start. The first export writes ticks 0, 2 and 4 for 30 fps. A bake must match
the scene and cover the entire requested range. For a direct sequence
export, simulation still advances every intervening tick. The live
playhead and undo history are unchanged. Each frame is written before
encoding the next. Choose a short range first to estimate disk use.

Import `smoke.000000.vdb` as a numbered sequence. Each file includes
`density`, `temperature` and `fuel`, even when empty. `manifest.json`
records the source, optional cache key, 60 Hz timing and each tick's
relative file, byte and voxel counts, resolution and voxel-to-world
matrix. Voxel centers follow the presented domain transform. Camera
movement and changes in the plume's active bounds never recenter it.
An existing directory, stale bake or incomplete write fails the export.

## `SmokeVolume` Fields

Optional fields are omitted from saved JSON when `nil`.

| Field | Type | Range / Values | Default | Notes |
| --- | --- | --- | --- | --- |
| `resolution` | `[Int]` | 3 ints in `8...256`, product `<= 4_194_304` | `[32, 32, 32]` | `[nx, ny, nz]` grid cells. See the scene and projection budgets above. |
| `kind` | `String` | `smoke`, `fire`, `fireAndSmoke` | `smoke` | Combustion mode |
| `buoyancy` | `Float` | `-50...50` | `2.5` | Lift per unit temperature along local `+Y` |
| `smokeWeight` | `Float` | `-50...50` | `0.15` | Downward weight per unit density |
| `vorticity` | `Float` | `0...20` | `1.5` | Vorticity confinement strength |
| `dissolve` | `Float` | `0...20` | `0.25` | Density decay per second (`0` disables) |
| `cooling` | `Float` | `0...20` | `1.8` | Temperature decay per second toward `0` |
| `burnRate` | `Float` | `0...20` | `4.0` | Fuel burned per second |
| `heatRelease` | `Float` | `0...20` | `2.5` | Temperature added per unit burned fuel |
| `sootYield` | `Float` | `0...10` | `1.2` | Density added per unit burned fuel (`fireAndSmoke`) |
| `viscosity` | `Float` | `0...5` | `0.0` | Velocity viscosity |
| `diffusion` | `Float` | `0...5` | `0.0` | Density diffusion |
| `pressureIterations` | `Int` | `8...120`, cells x iterations `<= 134_217_728` | `32` | Red-Black Gauss-Seidel SOR iterations |
| `openBounds` | `Bool` | `true` / `false` | `true` | Zero-pressure outflow vs closed walls |
| `closedFloor` | `Bool?` | `true` / `false` / `null` | `false` | Keeps `-Y` closed when `openBounds` is `true` |
| `color` | `[Float]` | 3 floats in `0...1` | `[0.75, 0.75, 0.78]` | Linear RGB scattering albedo |
| `densityScale` | `Float` | `0.01...100` | `4.0` | Extinction multiplier in 1/m |
| `anisotropy` | `Float` | `-0.9...0.9` | `0.35` | Henyey-Greenstein `g` |
| `emissionStrength` | `Float` | `0...500` | `12.0` | Blackbody fire brightness multiplier |
| `fireLighting` | `String?` | `off`, `live`, `offline` | `off` | Approximate nearby surface lighting with one or up to four points |
| `blackbodyTint` | `[Float]?` | 3 floats in `0...10` / `null` | `[1, 1, 1]` | Linear RGB tint on fire emission |
| `temperatureRange` | `[Float]?` | `[minK, maxK]` in `100...20000`, `maxK > minK` | `[800, 3200]` | Maps normalized temperature `0...1` to Kelvin |
| `stepSize` | `Float?` | `0.25...4.0` / `null` | `0.75` | Raymarch step in voxels. Up to 256 steps for legacy grids and 512 for high-resolution grids. |
| `ambientDensity` | `Float?` | `0...10` / `null` | `0.0` | Static local fog density |
| `noiseAmount` | `Float?` | `0...1` / `null` | `0.0` | 3D fBM breakup fraction for `ambientDensity` |
| `noiseScale` | `Float?` | `0.05...64` / `null` | `3.0` | Spatial frequency of fog noise (cycles per domain) |
| `dragStrength` | `Float?` | `0...100` / `null` | `0.0` | Aerodynamic drag pushing dynamic rigid bodies and deformables toward local smoke velocity |
| `enabled` | `Bool?` | `true` / `false` / `null` | `true` | Enables simulation and rendering |

## `SmokeEmitter` Fields

| Field | Type | Range / Values | Default | Notes |
| --- | --- | --- | --- | --- |
| `shape` | `String` | `sphere`, `box`, `cylinder` | `sphere` | Emitter shape inside entity bounds |
| `density` | `Float` | `0...50` | `1.5` | Target injected smoke density |
| `temperature` | `Float` | `0...20` | `2.0` | Target injected temperature |
| `fuel` | `Float` | `0...20` | `0.0` | Target injected fuel |
| `velocity` | `[Float]` | magnitude `<= 100` | `[0, 1.5, 0]` | Injection velocity in m/s (emitter-local) |
| `noise` | `Float?` | `0...1` / `null` | `0.25` | 3D value-noise breakup fraction |
| `rate` | `Float` | `0...60` | `10.0` | Blend/injection rate per second |
| `enabled` | `Bool?` | `true` / `false` / `null` | `true` | Enables injection |

## Agent Operations

For `smokeReport` and `smokeSample` previews, the sum of cells x pressure iterations across enabled high-resolution domains, multiplied by preview ticks, must fit 134,217,728 updates. A preview advances all domains on a fork even if you query just one. Omit `ticks` for live data, or use a simulation bake for longer runs. Explicit `step` and bake commands have no extra preview limit.

- `setSmokeVolume` / `clearSmokeVolume`: attach, update, or remove `smokeVolume` on an entity. Allowed in `WorkDraft` authoring batches.
- `setSmokeEmitter` / `clearSmokeEmitter`: attach, update, or remove `smokeEmitter` on an entity. Allowed in `WorkDraft` authoring batches.
- `smokeReport`: read-only summary of resolution, mass, fuel, peak values, active and solid cell counts, step tick and divergence. High-resolution domains also return `estimatedSolverBytes` and `maximumPressureIterations`. Omit `ticks` to inspect these budgets without running a preview. With `ticks`, the agent advances a fork.
- `smokeSample`: read-only trilinear query returning `(density, temperature, fuel, velocity)` for `1...1024` world points. Accepts optional `name` (single domain) and optional `ticks` (preview on a fork).
- `exportSmokeVDB`: atomically writes a `smokeVolume` entity's grids to an OpenVDB v224 `.vdb` file (`name` entity ID, `path` workspace-relative or `@folder` `.vdb` path). Returns `path`, `entity`, `resolution`, `grids`, `activeVoxels`, `leafNodes`, and `bytes`. Not allowed inside `editScene` batches.

## Studio Controls

- **Outliner Create menu**: add a **Smoke Domain** (4x4x4 box, `cloud.fill` icon) or **Smoke Emitter** (sphere, `flame.fill` icon).
- **Inspector**: **Smoke domain** and **Smoke emitter** panels expose every field grouped into Simulation (including **Drag strength**), Combustion, and Shading, plus **Reset Simulation** and **Export .vdb...** buttons. All parameter edits route through `Editor.edit` for undo/redo.
- **Viewport overlay**: selecting a smoke domain draws its wireframe bounding box with floor grid-tick marks; selecting an emitter draws its dashed sphere/box/cylinder shape and velocity arrow.

## Worked Examples

### 1. Curling Campfire (`fireAndSmoke`)

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"ground","mesh":"cube","position":[0,-0.25,0],"scale":[12,0.5,12],"solid":true}
{"op":"put","name":"pillar","mesh":"cube","position":[0.9,1.2,0],"scale":[0.7,2.4,0.7],"solid":true}
{"op":"put","name":"fireDomain","mesh":"cube","position":[0,2.0,0],"scale":[3.0,4.0,3.0]}
{"op":"setSmokeVolume","name":"fireDomain","resolution":[24,32,24],"kind":"fireAndSmoke","buoyancy":3.2,"vorticity":2.2,"dissolve":0.3,"cooling":2.0,"burnRate":4.5,"heatRelease":3.0,"sootYield":1.6,"closedFloor":true,"color":[0.28,0.28,0.3],"densityScale":4.5,"emissionStrength":18.0}
{"op":"put","name":"fireSource","mesh":"sphere","position":[0,0.45,0],"scale":[0.8,0.45,0.8],"hidden":true}
{"op":"setSmokeEmitter","name":"fireSource","shape":"sphere","density":0.8,"temperature":1.8,"fuel":1.6,"velocity":[0,1.6,0],"noise":0.4,"rate":18.0}
{"op":"step","ticks":20}
{"op":"smokeReport","name":"fireDomain"}
```

### 2. Wind-Blown Smoke Plume

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"plume","mesh":"cube","position":[0,2.0,0],"scale":[5.0,4.0,3.0]}
{"op":"setSmokeVolume","name":"plume","resolution":[24,20,16],"kind":"smoke","buoyancy":2.2,"vorticity":1.8,"dissolve":0.2,"cooling":1.2,"color":[0.78,0.8,0.84],"densityScale":3.5,"emissionStrength":0.0}
{"op":"put","name":"vent","mesh":"cube","position":[-1.0,0.5,0],"scale":[0.7,0.3,0.7],"hidden":true}
{"op":"setSmokeEmitter","name":"vent","shape":"cylinder","density":2.0,"temperature":2.2,"velocity":[0,1.4,0],"noise":0.3,"rate":14.0}
{"op":"put","name":"wind","mesh":"cube","position":[0,2.0,0],"scale":[2,2,2],"yaw":1.5707963,"hidden":true}
{"op":"setForceField","name":"wind","kind":"wind","strength":4.5,"shape":"infinite","falloff":"none"}
{"op":"step","ticks":20}
{"op":"smokeSample","name":"plume","points":[[-1.0,1.2,0],[0.2,1.6,0],[1.2,2.0,0]]}
```

### 3. Static Heterogeneous Local Fog Box

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"column","mesh":"cube","position":[0,1.5,0],"scale":[0.6,3.0,0.6],"solid":true}
{"op":"put","name":"fogBox","mesh":"cube","position":[0,1.5,0],"scale":[4.5,3.0,4.5]}
{"op":"setSmokeVolume","name":"fogBox","resolution":[16,16,16],"kind":"smoke","ambientDensity":0.9,"noiseAmount":0.65,"noiseScale":3.5,"densityScale":1.8,"color":[0.8,0.84,0.9],"emissionStrength":0.0}
{"op":"smokeSample","name":"fogBox","points":[[0,1.5,0],[1.0,1.0,0.5]]}
{"op":"clearSmokeVolume","name":"fogBox"}
```

### 4. Aerodynamic Drag and OpenVDB Export

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"jet","mesh":"cube","position":[0,2.0,0],"scale":[4.0,4.0,4.0]}
{"op":"setSmokeVolume","name":"jet","resolution":[16,16,16],"kind":"fireAndSmoke","buoyancy":4.0,"dragStrength":12.0,"densityScale":4.5}
{"op":"put","name":"nozzle","mesh":"sphere","position":[0,0.6,0],"scale":[0.8,0.6,0.8],"hidden":true}
{"op":"setSmokeEmitter","name":"nozzle","shape":"sphere","density":2.5,"temperature":2.8,"fuel":1.6,"velocity":[4.0,3.0,0],"rate":24.0}
{"op":"put","name":"crate","mesh":"cube","position":[0.4,1.2,0],"scale":[0.4,0.4,0.4],"body":"dynamic","mass":1.0}
{"op":"step","ticks":12}
{"op":"exportSmokeVDB","name":"jet","path":"jet.vdb"}
```

### 5. High-resolution fire in a long domain

[Examples/HighResolutionFire.jsonl](../Examples/HighResolutionFire.jsonl) simulates one tick on a `192x80x69` grid (1,059,840 cells), samples the source and exports three fields to `plume.vdb`. The example uses eight pressure iterations to keep the check short. Increase this toward the default 32 for longer shots and check the divergence in `smokeReport`. To try it in a temporary workspace, use the repository's built CLI with `meridian run Examples/HighResolutionFire.jsonl --workspace <directory>`.

## Measured Performance (Release)

Measured on Apple Silicon (`swift test -c release --filter SmokeVolumeTests`):

- `48x64x48` 1-tick step (147,456 cells, 32 pressure iterations, no force fields): `15.65 ms` (avg over 80 ticks). With an active `ForceField(kind: .turbulence)` across the domain: `16.45 ms` (avg over 80 ticks).
- `512x384` Metal raster (full frame + 256-cap volume raymarch): `1.41 ms` (no backdrop) / `2.71 ms` (with dusk backdrop, 2 point lights, and bloom).
- `512x384` Metal 3 raster (full frame + volume raymarch + 16-step volumetric shadows onto sunlit floor, `36x32x36` simulated plume): `1.43 ms`.
- `512x384` Metal 4 raster (`DirectMetalRenderer`, same scene): `1.33 ms`.
- `512x384` Software raster (full frame + volume raymarch): `14.99 ms` (no backdrop) / `397.36 ms` (with full-screen dusk backdrop, 2 point lights, bloom, and volumetric shadows; Metal 3 on the same scene: `1.85 ms`).
- `SimulationCache` bake of `16x16x16` `fireAndSmoke` (16 frames, `density` + `temperature` + `fuel` + `u`/`v`/`w` in binary16 byte planes plus one trailing exact Float32 `SMCK` checkpoint): `33.66 ms` (`2.1 ms/frame`), `351,327` bytes (`4.48x` smaller than uncompressed Float32). `32x24x16` `fireAndSmoke` (26 frames, frame data): `55.5 KB/frame` (`3.25 MB/s` at 60 Hz).
- OpenVDB v224 export (`16x8x12` `fireAndSmoke`, 3 grids, 4 non-empty leaves): `0.53 ms`.

## Limits

- Live voxel grids (`density`, `temperature`, `fuel`, `u`, `v`, `w`) are transient in plain scene JSON (`save()` persists `smokeVolume` and `smokeEmitter` configuration only; `load()`, `playAgain()`, stopping Studio playback, changing resolution, or calling `resetSmokeVolume` resets the grid to zero). `Game.fork()` copies live voxel buffers, and `SimulationCache` persists per-frame grids as IEEE-754 binary16 planes plus a single trailing exact Float32 `SMCK` checkpoint for bit-identical bake resume/extend.
- At most 8 active `RenderVolume`s are rendered per frame. Overlapping volumes are marched in front-to-back entry-distance order rather than unified interleaved stepping.
- Single scattering evaluates direct sun (8-step shadow march), sky ambient gradient, and up to 4 nearest local point lights without shadow maps or multiple-scattering GI bounces from fire emission into surrounding geometry (add a warm `PointLight` for fire bounce light).
- Volumetric shadows onto opaque geometry use 16 deterministic midpoint steps per volume and attenuate sun and point lights in the rasterizers (analytic area lights and emissive meshes are attenuated by volumes in CPU and Metal path tracers only).
- Aerodynamic drag applies a single clamped velocity impulse per 60 Hz tick without two-way reaction forces back onto the smoke velocity field (rigid bodies still act as voxelized solid obstacles).
- OpenVDB export writes uncompressed (`COMPRESS_NONE`) format version 224 grids; `UsdVol` export writes one `.vdb` per active domain (the latest captured state) rather than per-frame `.vdb` sequences.
- `Desktop` OpenGL (`MeridianGL`) compiles cleanly against `Meridian` and ignores `RenderScene.volumes`.
