# Free-surface liquids

Use `Entity.liquid` for a finite body of water in a basin, a channel or a
fountain. Water moves in three dimensions and can separate into droplets.
The landscape ocean uses a wave field and a separate buoyancy model. Both
take gravity and water density from the scene's `WorldPhysics` settings.

Particle impacts and mixing losses drive [water sound](FluidSound.md)
without an audio file. Query `acoustics` for pressure and source power,
or read `LiquidState.dissipation` for the last tick's mechanical work and
metered discharge volume.

## A recirculating trough

The commands below put a 2.4 × 1.44 × 1.2 m simulation domain on the east
side of the harbor pier. A submerged pump launches water along local +X.
The first report previews one second. The stir and step commands then
disturb the actual water and advance it for half a second.

```jsonl
{"op":"put","name":"Trough","position":[1.42,2.38,-79.4],"yaw":1.5707963,"liquid":{"size":[2.4,1.44,1.2],"spacing":0.12,"fillMax":[1,0.35,1],"jet":{"center":[-0.72,-0.43,0],"radius":0.31,"velocity":[1.9,3.9,0]}}}
{"op":"liquidReport","name":"Trough","ticks":60}
{"op":"stirLiquid","name":"Trough","point":[1.42,1.94,-79.0],"velocity":[0,1.6,0],"radius":0.32}
{"op":"step","ticks":30}
{"op":"liquidReport","name":"Trough"}
```

The entity is a stationary, unparented unit cube with optional yaw and no
collider. Its position is the **centre** of the simulation box. The visible
mesh is the reconstructed water. Add separate geometry for the trough or
its rim. The six outer planes always contain particles, so allow headroom
above a jet. For a spill, make the simulation box large enough to include
the landing surface and build the smaller vessel from solid boxes inside it.

With `"liquid":{}` the left half starts full to eight particle layers and
the right side starts dry. Gravity releases this column immediately. Changing
size, spacing, fill bounds or initial velocity reseeds the particles.
Adjusting forces, solver quality, aeration or the pump preserves the water.
Starting, stopping, moving or resizing the jet or changing its velocity
clears only its discharge meter and releases any parcel held in the nozzle.
Changing turbulence alone keeps the fractional discharge and launch sequence.
Use `stirLiquid` to add momentum.

If a fill overlaps solid geometry, place the tank and solids with the jet
off. Run `{"op":"preRoll","ticks":90}`, then use `put` to set the full
`liquid.jet` object on the same entity. This resolves the initial displacement
before filming the first discharge. Pass `"liquid":{"jet":null}` to stop
the pump. Existing drops keep flying. With standalone `LiquidState`, call
`resetNozzle()` when replacing the metered outlet.

## Water pushing a body

Run [LiquidImpact.jsonl](../Examples/LiquidImpact.jsonl) in a fresh session.

```sh
.build/release/meridian run Examples/LiquidImpact.jsonl
```

One litre of water at 1,000 kg/m³ strikes a stationary 1 kg paddle at 2 m/s.
Gravity is disabled for both objects. After their inelastic contact each
moves at 1 m/s. Together they retain 2 kg·m/s of linear momentum and 1 J of
their initial 2 J of kinetic energy. The script checks that previewing the
impact leaves the real paddle stationary, then advances the game one tick
and checks the paddle's speed.

Each parcel has mass `density × spacing³`. The contact solve uses the
relative speed at the point of impact, the two masses and the body's
rotational inertia. An off-centre hit can spin the body. Position correction
separates overlapping geometry without treating the correction itself as a
kick. The body receives the opposite normal impulse, and each subsequent
parcel sees its updated velocity. The rigid solver advances the new motion
on the next world tick. Liquid contact uses a sliding, inelastic boundary.
The world setting `velocityIterations` limits how many passes reconcile
simultaneous contacts. The solve stops early once the relative velocity
corrections are below 0.000001 m/s.
When a dynamic body displaces water, the solver limits how much of the
pressure correction becomes velocity. This prevents the body's prescribed
sweep from injecting energy before the contact impulses do their work.
The particle model resolves pressure at the scale of the spacing. Very thin
or fast solids need smaller spacing and more substeps.

The simulation box confines water only. Build physical walls or a floor
with colliders if loose bodies also need to stay inside. Kinematic solids
can displace water without being moved by it. Triggers pass through. During
`preRoll` the game holds every rigid pose and velocity fixed while the fluid
settles. An ocean buoyancy coefficient applies independently, so avoid adding
an ocean in the same volume if it would push a floating prop twice.

A moving paddle can be a kinematic root or a collider attached to that
root. The tank consumes the displacement accepted by `slide` on every tick,
including the final motion before the collider stops. The velocity visible
on the stopped entity remains zero.

### Adjusting a running tank

When you edit an existing tank with `put`, supply only the liquid fields
you want to change. A vector overrides the world's downward acceleration in
the tank's local coordinates. An explicit zero vector makes a weightless
volume. Clear either override with `null` to resume following the scene.
Existing files that specify a gravity vector keep their original acceleration.

```jsonl
{"op":"put","name":"Trough","liquid":{"density":1025,"gravity":[0,-1.625,0],"twoWay":true}}
{"op":"liquidReport","name":"Trough","ticks":20}
{"op":"put","name":"Trough","liquid":{"gravity":null,"density":null}}
```

### Openings and curved contacts

With `collisions` enabled, use the entity's [rigid collider](Colliders.md).
Capsules and cylinders follow `colliderAxis`. A `hull` fills concavities.
Choose `decomposed` for a movable concave object or `mesh` for a kinematic
triangle surface. Each convex part or triangle uses the rigid shape built
at the entity's scale. A one-sided sheet stops water approaching its front.
Set `twoSided:true` on a thin screen that must hold water from either side.
Fluid contacts use the triangle tree, including the empty space between
triangles. Leave room for a sphere of diameter `spacing` through an opening.
Check the collider after decomposition, since reducing the number of convex
parts can bridge a narrow passage. Mesh contact treats faces as a surface,
so start the fill on the intended side.

Relative sweeps include translation. Orientation stays at the supplied
pose during a tick. For rapid rotation, check the result at a higher
simulation rate. A hull uses the rigid particle query's most restrictive
face plane. This is conservative around sharp edges. Dynamic contacts
use the owner's mass centre, principal axes and inertia, including for an
off-centre hull or several convex pieces welded to the same body.

## Physical viscosity

Set `liquid.dynamicViscosity` in Pa·s. The
[reference value for water at 20 °C](https://srd.nist.gov/jpcrdreprint/1.5036625.pdf#page=5)
is 0.0010016. Omit the field or set it to `null` to inherit the scene
coefficient. Zero disables physical diffusion. The older `viscosity`
control adds numerical smoothing independently. Set it to zero to measure
the physical effect alone.

```jsonl
{"op":"put","name":"Trough","liquid":{"dynamicViscosity":0.0010016,"viscosity":0}}
{"op":"liquidReport","name":"Trough","ticks":20}
```

The solver divides dynamic viscosity by the tank's effective density to
get `kinematicViscosity` in m²/s. For spacing `h` and kernel weight `W`,
the exchange rate is `ν W / (h² M)`. Here `M` is half the rest lattice's
second moment along one axis, `W(1) + 4 W(√2) + 4 W(√3)`. Opposite
impulses conserve momentum. Each pair exchanges velocity in forward and
reverse half steps before forces and contact. A solid crossing the line
between two parcels blocks that exchange, even across a thin divider.
Up to eight passes per
substep keep the cost bounded. Large `ν Δt / h²` stays stable but can
underestimate spreading across many parcels. Increase `substeps` to check
convergence. The optional `viscousHeat` report gives joules lost to physical
diffusion in the last tick. This heat cannot also drive splashes or sound.

## A metered rinse stream

For a narrow outlet, specify `jet.nozzleRadius`. The following settings
drive a recirculating stream across a shallow pool. Its nominal depth is
0.12 m, with 1,368 particles holding about 295.5 litres. Place the tank
centre 0.40 m above the intended simulation floor.

```json
{
  "size": [2.3, 0.8, 1.13],
  "spacing": 0.06,
  "fillMax": [1, 0.1582, 1],
  "iterations": 2,
  "viscosity": 0.03,
  "aeration": 0.85,
  "jet": {
    "center": [-0.68, -0.2638, -0.045],
    "radius": 0.32,
    "velocity": [2.18, 2.65, 0.15],
    "nozzleRadius": 0.0318
  }
}
```

The outlet is at `center`, facing along `velocity`. Put it close to the
free surface. The pump draws water from within `radius` behind that plane.
It drives the next parcel through the inlet, then releases it into the
same pressure, gravity and contact solve as the pool. A dry intake skips
discharges. When water returns, the pump resumes at its normal rate.

The flow rate is `π × nozzleRadius² × speed`, using the speed after the
substep travel limit. This example transfers about 10.9 litres per second.
For a continuous stream, start near half a spacing in outlet radius. A
smaller outlet produces more widely spaced drops. The radius must be
positive, no larger than the intake radius and at most 0.6 spacings.
Omit `nozzleRadius` to drive all water in the pump sphere instead.

To break up a smooth stream, add `"turbulence": 0.08` to the metered jet.
Each departing parcel can acquire a transverse velocity up to 8% of its
axial speed. Four successive discharges sample one smoothly changing eddy.
The outlet spends only the remaining speed budget on lateral motion, so a
jet already at the travel limit stays straight. Metered volume is unchanged.
Choose a value from 0 to 0.25. Omitting it leaves the stream undisturbed.
When editing the jet through `put`, supply its complete definition.

## Surface tension

Set `"surfaceTension": 0.073` on the liquid to enable cohesion and use
the same coefficient for the capillary ripples. This approximates the
[IAPWS value for water at 20 °C](https://iapws.org/public/documents/CH-L9/Surf-H2O-2014.pdf#page=4)
of 0.07274 N/m. An explicit zero disables both capillary effects. Omit the
field to keep the original particle motion and water-like optical ripples.
Use `null` to restore that behavior on an existing tank.

The solver attracts nearby parcels, resists clumping below one spacing
and applies equal and opposite forces along their centres. For background
on this class of particle models, see
[Akinci, Akinci and Teschner](https://cg.informatik.uni-freiburg.de/publications/2013_SIGGRAPHASIA_surfaceTensionAdhesion.pdf).
Meridian uses its own compact potential. For separation `q` measured in
spacings, the bond weight is `(2 − q)² (2q − 1)` up to two spacings, then
zero. Cutting one square cell across a flat rest lattice severs one axial,
four edge and four corner bonds. Their combined energy equals the work to
form the two exposed faces. This calibrates the model on that lattice.
Curvature and breakup below the particle spacing remain unresolved.

An extra neighbour pass runs only for positive tension. At small spacing
or low density, a capillary force may need a shorter time step. The solver
bounds the contribution to 0.1 spacings per substep and the remaining travel
budget, using the same force on both ends of each bond. Raise `substeps`
when comparing capillary motion at fine resolutions.

## Aeration and surface detail

For a breaking sheet, raise **Foam and spray** in Studio's **Simulation
quality** and turn on **Refine free surface**. A fresh session can use

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"Sheet","liquid":{"size":[1.5,1,1.5],"spacing":0.0625,"fillMin":[0.25,0.25,0.25],"fillMax":[0.75,0.3125,0.75],"initialVelocity":[0,-3,0],"spray":0.8,"refineSurface":true,"backend":"metal"}}
{"op":"step","ticks":6}
{"op":"liquidReport","name":"Sheet"}
```

`spray` uses exposed wall and solid impacts plus the net kinetic loss from
mixing. Physical viscosity heat is excluded. Foam rides the original
parcels and fades with a 0.55 s half-life. Drops require enough speed to
overcome gravity, interface creation and viscous damping. They fly under
local acceleration, stop at swept solids or walls and leave foam on return.
Each tank admits 128 births per tick and 2,048 simultaneous tracers. They
sample the existing water optically, adding no independent mass, impulse,
sound or discharge. Zero clears history on the next step.

`refineSurface` bisects shared long edges where the contour bends or air
coverage changes sharply. A cubic curve fitted to the endpoint normals
sets the midpoint. Both incident triangles must stay outward facing. Live,
detail and bake allow 16,384, 32,768 and 65,536 additional vertices. The
selected quality still controls the starting grid. Refinement leaves the
simulation lattice unchanged and cannot recover a sheet that grid missed.

Set `liquid.aeration` from 0 to 1, or adjust **Aeration** in Studio's
free-surface liquid panel. The default is 0. The renderer measures local
velocity variance and downward motion to estimate entrained air, with
a smaller contribution from shear in a fast stream. A pool at rest stays
clear. The estimate controls light scattering and roughness without adding
particles or changing the discharge rate.

Live views choose surface resolution from the camera's projected particle
spacing. For a close-up export, `game.scene(liquidQuality: .bake)` requests
up to four grid intervals per particle spacing. A fixed grid budget bounds
the cost of large domains. Static GLB exports retain texture coordinates.

## Units and resolution

| Field | Meaning |
| --- | --- |
| `size` | Full local width, height and depth in metres. Positive Y is up. |
| `spacing` | Rest centre spacing in metres, from 0.002 to 4. A particle centre stays half a spacing from each wall. |
| `budget` | Per-tank allocation limits, `realTime` (default) or `offline`. The setting alone preserves the current fill. |
| `backend` | Pressure on `cpu` (default) or `metal`, independent of particle budget and integration quality. |
| `refineSurface` | Local contour refinement, default false. |
| `spray` | Impact foam and airborne optical tracer strength from 0 to 1, default 0. |
| `fillMin`, `fillMax` | Fractions of each axis from the negative corner. Each axis must fit at least one particle. |
| `initialVelocity`, `gravity` | Local m/s and m/s², each with magnitude at most 100. Gravity follows the world unless a vector is supplied. |
| `density` | Mass density in kg/m³ from 1 to 20,000. Follows the world by default, initially 1,000. |
| `surfaceTension` | Optional cohesion and capillary dispersion coefficient from 0 to 1 N/m. |
| `dynamicViscosity` | Physical viscosity from 0 to 1,000 Pa·s. Unset in both tank and scene skips the diffusion pass. |
| `viscosity` | Numerical smoothing per tick, dimensionless from 0 to 1, default 0.04. |
| `aeration` | Optical strength of entrained air from 0 to 1, default 0. |
| `iterations`, `substeps` | One to eight pressure passes per substep, one to six substeps per 60 Hz tick. Defaults are three and two. |
| `collisions` | Enables contacts with scene solids, default true. The tank walls remain active either way. |
| `twoWay` | Lets the water push dynamic bodies when collisions are enabled. Defaults to true. Set false for prescribed obstacle motion. |
| `jet` | Local centre, intake radius and optional nozzle radius in metres, target velocity in m/s. |

Each axis seeds the integer part of
`size × (fillMax − fillMin) / spacing` particles. The example starts with
20 × 4 × 10 = 800 particles. The conserved nominal volume is
`particleCount × spacing³`, or 1.3824 m³ here. A mesh contour through the
smoothed particle field only approximates that volume. Reports give the
centre in world metres, local bounds on particle centres, and speeds in m/s.
They also give effective `gravity` in world m/s², `density` in kg/m³, `mass`
in kg, world `momentum` in kg·m/s and `angularMomentum` in kg·m²/s. Both
`kineticEnergy` and `potentialEnergy` use joules. The tank centre defines
the angular momentum origin and zero potential. These totals cover the
liquid alone. Walls, gravity, pumps, rigid contacts and the speed limit can
change them. A density edit changes the mass of every parcel immediately.
For a combined budget, inspect `bodyReport` at the same `tick`. Its angular
momentum describes spin about the object's centre. Add
`(body.position − tank.position) × body.momentum` to express it about the
tank. The body's potential energy uses world Y = 0. At a stationary tank
the difference in the two energy origins is a constant.
The `stirLiquid` command accepts a world-space point and velocity change.

### Choosing a particle budget

| Authored budget | Particles per tank | Longest axis in spacings | Domain volume in spacing cubes |
| --- | ---: | ---: | ---: |
| `realTime` | 8,192 | 128 | 131,072 |
| `offline` | 98,304 | 256 | 1,048,576 |

The particle limit applies to the fill. The other limits apply to the
whole tank, including air. They bound the neighbour grid and the optical
flow lattice even for a nearly empty tank. The surface extractor can fall
back to one grid interval per spacing for widely spread particles with at
most 2,097,152 samples. Fine isolated drops may lose detail at this scale.

Choose **Simulation quality → Particle budget** in Studio, or set
`liquid.budget` in `put`. Old scenes use `realTime`. Neither mode thins
the authored fill on playback. For a large bake, select `offline` before
reducing spacing, then use a [simulation cache](SimulationCache.md) for
review. Bake quality can increase temporal resolution and pressure passes
independently. `liquidReport` includes `particles`, `particleLimit` and
`budget`. To switch back, fit the lower limits first. Invalid edits are
rejected before seeding.

Run [LiquidGate.jsonl](../Examples/LiquidGate.jsonl) in a fresh session
for a 14,336-particle offline sheet falling onto a ring of triangles. The
two ticks exercise the centre opening and the raised rim.

Halving spacing in three dimensions costs roughly eight times the
particles. Start with the coarsest spacing that resolves the narrowest
channel and the pump. Use
more substeps for a fast jet and more pressure passes for a deep column.
For stability, travel from velocity is limited to 0.48 spacings per substep,
up to 100 m/s. The example's velocity ceiling is about 6.91 m/s.

## Metal pressure, fallback and playback

Select **Pressure → Metal** in the tank inspector, or patch a running tank
with `{"op":"put","name":"Pool","liquid":{"backend":"metal"}}`. Switching
preserves the live fill, nozzle phase and launch sequence. The portable CPU
solver remains the default. Both use the same 60 Hz prediction, pumps,
surface tension, physical diffusion, swept contacts and rigid-body impulses.
Metal bins the predicted water, sorts occupied cells by parcel ID and
evaluates density, unilateral pressure and position correction on each
iteration. Tanks without solid contacts also smooth velocities on Metal
and wait once per substep. Solids require CPU projection between GPU
iterations and CPU smoothing after the last contact projection.

Every parcel visits a 27-cell stencil. A cell holds 32 IDs and a parcel
stores 96 neighbours. Overflow, a failed command or invalid output discards
the batch. CPU pressure finishes the tick from the last accepted positions.
The next tick can try Metal again. A missing device or a failed pipeline
also selects CPU. Pipelines are initialized once per process. One locked
scratch arena grows to the largest requested buffers. A batch uploads
canonical input and clears bin counts. Only occupied cells are sorted and
cleared between iterations.

In `liquidReport`, `backend` is the request. Read `performance.metalPasses`
and `cpuPasses` for accepted pressure iterations and `fallback` for the
reason for any retry. `metalBatches`, `metalGrids`, `cpuGrids`, `peakActiveCells`,
`bufferAllocations` and `metalBufferBytes` measure batches, grid work and
retained memory. `metalMilliseconds` measures completed device commands
when the driver supplies timestamps. Use wall time for the whole tick.
`foamParcels` and `sprayTracers` count live effects. `surfaceVertices` and
`surfaceTriangles` describe the largest shell already requested this tick.
A report never forces extraction.

The authored backend participates in the simulation-cache key. Frames
store the solved arrays, foam, tracer lifetimes and emission sequence.
They play on CPU-only machines. Device buffers and performance counters
are absent after load. Resuming uses the available backend. Floating-point
accumulation order, device differences and fallback can change later motion.
Use CPU for reproducible continuation and a lossless bake to distribute a
specific take.

[LiquidScale.jsonl](../Examples/LiquidScale.jsonl) steps increasing fills
through 98,304 parcels including the triangle grate. To time both backends
on a Metal device, run the opt-in release fixture. It measures three ticks
after warmup, excluding meshing and drawing.

```sh
MERIDIAN_LIQUID_SCALE=1 swift test -c release -j 2 --filter LiquidBackendTests.testIncreasingScale
```

## CPU cost

For a short local comparison on macOS, the focused
`LiquidResolutionTests.testBoundedTickCosts` fixture times one warm-up and
three measured ticks for 800, 6,144 and 12,288 particles. It prints wall and
CPU milliseconds per tick and the test process peak RSS, which includes the
test runner. Use a release build to compare machines. The particle limit
alone does not guarantee a 60 Hz frame, especially with multiple tanks,
mesh contacts or extra pressure passes.

The following measurements predate the larger budgets and new grid.
On an Apple M5 Ultra, a Swift release build measured the following wall times
for `LiquidState.step` alone on December 8, 2026. After 12 warm-up ticks,
the timer sampled 240 ticks per case, or 80 for the largest stress case.
Each used two substeps. The rinse stream used two pressure passes and the
other fixtures used three. The timings exclude scene queries, mesh
extraction, shading and presentation.

| Fixture | Particles | Median | 95th percentile |
| --- | ---: | ---: | ---: |
| Default dam break | 800 | 1.30 ms | 1.55 ms |
| Recirculating trough | 800 | 1.33 ms | 1.61 ms |
| Metered rinse stream | 1,368 | 1.38 ms | 1.70 ms |
| Same trough at 0.096 m spacing | 1,500 | 3.44 ms | 3.70 ms |
| 3.84 × 2.4 × 1.92 m dam, `fillMax` [0.5, 0.8, 1] | 4,096 | 8.73 ms | 15.26 ms |

The largest case reached 18.70 ms for a single tick. A 60 Hz frame has
16.67 ms for the entire game. Profile the full scene on the target device
before increasing resolution or adding more independent volumes.

## Swift API and replay

```swift
import Meridian

    let settings = LiquidSettings()
var state = LiquidState(settings: settings)
let paddle = LiquidObstacle(center: V3(0.3, -0.4, 0), size: V3(0.06, 0.5, 0.6), yaw: 0.4)
for _ in 0..<60 {
    state.step(settings: settings, obstacles: [paddle])
}
let mesh = LiquidSurface.mesh(positions: state.positions, spacing: settings.spacing,
                              quality: .live, tankSize: settings.size)
```

Standalone state, velocity changes and obstacle transforms use tank-local
coordinates. Each moving obstacle supplies its **end-of-tick** centre and
linear velocity. The solver sweeps translation through the tick. Box
orientation is sampled at the supplied pose. Standalone `LiquidObstacle`
values prescribe motion. Use dynamic bodies in a `Game` for two-way response.
Standalone `LiquidState` uses 9.80665 m/s² downward when gravity is omitted.
Set `settings.gravityOverride = nil` and `settings.density = nil` to inherit
both world properties on a scene entity.

The solver predicts motion under gravity and pump acceleration, counts
particles into contiguous grid bins, then projects compression constraints
using a compact Wendland C2 kernel. Equal and opposite velocity corrections
smooth neighbouring motion. The free surface can split and rejoin because
pressure acts only under compression. Particle count and order stay fixed.
The CPU grid caches pairs out to 2.2 spacings for a two-spacing kernel. Stable
index order fixes accumulation order across rebuilds. For extreme
compression, each parcel scans at most 96 earlier entries in each
neighbouring bin and stores at most 96 pairs with earlier parcels. The cap
can reduce accuracy in a crushed fill. CPU scratch is local to one tick.

Save the settings and `LiquidState` together. Validate decoded standalone
state with `valid(for:)`. Game snapshots do this on load. Positions,
velocities, the fraction of the next discharge, the particle inside the
nozzle and the turbulent discharge count determine CPU continuation for
identical inputs on the same build. The optional spray state carries the
optical history. Neighbours, pressure values and render meshes are rebuilt.
Run `swift test -j 2 --filter 'Liquid.*Tests'`
for the numerical and snapshot checks.
