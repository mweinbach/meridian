# Volumetric Smoke, Fire, and Local Fog

Meridian supports deterministic 3D Eulerian smoke and fire domains plus static heterogeneous local fog boxes. All settings live on `Entity` (`smokeVolume` and `smokeEmitter`), so saved scenes, agent commands, and Studio's inspector share the same data model.

When a scene has zero active smoke volumes, simulation does not allocate grids and all five renderers skip volume passes with zero extra GPU textures or cost.

## Concepts

- **Smoke domain (`Entity.smokeVolume`)**: An oriented bounding box spanning `[-0.5, 0.5]^3 * scale` in the owning entity's world space. Entities carrying `smokeVolume` do not draw their backing mesh. Setting `hidden: true` on the entity hides the rendered volume; setting `enabled: false` disables both simulation and rendering. Up to 8 active volumes render per frame (in sorted entity ID order).
- **Smoke emitter (`Entity.smokeEmitter`)**: Injects target density, temperature, fuel, and velocity (rotated by the emitter's orientation) into every overlapping enabled domain. Emitters continue emitting when their backing entity is `hidden: true`.
- **Static local fog**: Setting `ambientDensity` on a `smokeVolume` adds instant heterogeneous fog at tick 0 with no emitters or grid allocation. Combine `ambientDensity` with `noiseAmount` and `noiseScale` for 3D fBM breakup.
- **Obstacles and force fields**: Solid colliders (`box`, `sphere`, `cylinder`, `capsule`, excluding triggers and the domain itself) and active terrain are voxelized into a solid mask each tick so smoke flows around them. Active `ForceField` components (wind, point, vortex, turbulence, drag) accelerate the velocity grid directly via `ForceField.netForce`.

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

## `SmokeVolume` Fields

Optional fields are omitted from saved JSON when `nil`.

| Field | Type | Range / Values | Default | Notes |
| --- | --- | --- | --- | --- |
| `resolution` | `[Int]` | 3 ints in `8...128`, product `<= 1_048_576` | `[32, 32, 32]` | `[nx, ny, nz]` grid cells |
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
| `pressureIterations` | `Int` | `8...120` | `32` | Red-Black Gauss-Seidel SOR iterations |
| `openBounds` | `Bool` | `true` / `false` | `true` | Zero-pressure outflow vs closed walls |
| `closedFloor` | `Bool?` | `true` / `false` / `null` | `false` | Keeps `-Y` closed when `openBounds` is `true` |
| `color` | `[Float]` | 3 floats in `0...1` | `[0.75, 0.75, 0.78]` | Linear RGB scattering albedo |
| `densityScale` | `Float` | `0.01...100` | `4.0` | Extinction multiplier in 1/m |
| `anisotropy` | `Float` | `-0.9...0.9` | `0.35` | Henyey-Greenstein `g` |
| `emissionStrength` | `Float` | `0...500` | `12.0` | Blackbody fire brightness multiplier |
| `blackbodyTint` | `[Float]?` | 3 floats in `0...10` / `null` | `[1, 1, 1]` | Linear RGB tint on fire emission |
| `temperatureRange` | `[Float]?` | `[minK, maxK]` in `100...20000`, `maxK > minK` | `[800, 3200]` | Maps normalized temperature `0...1` to Kelvin |
| `stepSize` | `Float?` | `0.25...4.0` / `null` | `0.75` | Raymarch step in voxels (capped at 256 steps) |
| `ambientDensity` | `Float?` | `0...10` / `null` | `0.0` | Static local fog density |
| `noiseAmount` | `Float?` | `0...1` / `null` | `0.0` | 3D fBM breakup fraction for `ambientDensity` |
| `noiseScale` | `Float?` | `0.05...64` / `null` | `3.0` | Spatial frequency of fog noise (cycles per domain) |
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

- `setSmokeVolume` / `clearSmokeVolume`: attach, update, or remove `smokeVolume` on an entity. Allowed in `WorkDraft` authoring batches.
- `setSmokeEmitter` / `clearSmokeEmitter`: attach, update, or remove `smokeEmitter` on an entity. Allowed in `WorkDraft` authoring batches.
- `smokeReport`: read-only summary (`resolution`, `totalDensity`, `totalMass`, `totalFuel`, `maxDensity`, `maxTemperature`, `maxSpeed`, `activeCellCount`, `solidCellCount`, `stepTick`, `preProjectionRMSDivergence`, `postProjectionRMSDivergence`). Accepts optional `ticks` to preview on a fork.
- `smokeSample`: read-only trilinear query returning `(density, temperature, fuel, velocity)` for `1...1024` world points. Accepts optional `name` (single domain) and optional `ticks` (preview on a fork).

## Studio Controls

- **Outliner Create menu**: add a **Smoke Domain** (4x4x4 box, `cloud.fill` icon) or **Smoke Emitter** (sphere, `flame.fill` icon).
- **Inspector**: **Smoke domain** and **Smoke emitter** panels expose every field grouped into Simulation, Combustion, and Shading, plus a **Reset Simulation** button. All edits route through `Editor.edit` for undo/redo.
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

## Measured Performance (Release)

Measured on Apple Silicon (`swift test -c release --filter SmokeVolumeTests`):

- `48x64x48` 1-tick step (147,456 cells, 32 pressure iterations, no force fields): `15.65 ms` (avg over 80 ticks). With an active `ForceField(kind: .turbulence)` across the domain: `16.45 ms` (avg over 80 ticks).
- `512x384` Metal raster (full frame + 256-cap volume raymarch): `1.41 ms` (no backdrop) / `2.71 ms` (with dusk backdrop, 2 point lights, and bloom).
- `512x384` Software raster (full frame + volume raymarch): `14.99 ms` (no backdrop) / `364.87 ms` (with full-screen dusk backdrop, 2 point lights, and bloom under concurrent host load).

## Limits

- Live voxel grids (`density`, `temperature`, `fuel`, `u`, `v`, `w`) are transient runtime state. `save()` persists `smokeVolume` and `smokeEmitter` configuration only; `load()`, `playAgain()`, stopping Studio playback, changing resolution, or calling `resetSmokeVolume` resets the grid to zero. `Game.fork()` copies live voxel buffers.
- `SimulationCache` and `SimulationBake` do not currently record or play back smoke voxel grids.
- At most 8 active `RenderVolume`s are rendered per frame. Overlapping volumes are marched in front-to-back entry-distance order rather than unified interleaved stepping.
- Single scattering evaluates direct sun (8-step shadow march), sky ambient gradient, and up to 4 nearest local point lights without shadow maps or multiple-scattering GI bounces from fire emission into surrounding geometry (add a warm `PointLight` for fire bounce light).
- Smoke does not cast shadows onto opaque geometry or exert aerodynamic drag forces back onto rigid/deformable bodies.
- `Desktop` OpenGL (`MeridianGL`) compiles cleanly against `Meridian` and ignores `RenderScene.volumes`.
