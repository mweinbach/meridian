# Materials, motion and sound

[Watch Sluice No. 4](../Examples/Sluice/Review/Tidal-release.mp4) or open its [project](../Examples/Sluice/Meridian.project.json) in Meridian Studio. One surge travels through a channel, pushes a moored float and swings a clapper into a hollow casting. The camera has six keys. The sequence has no event cues, the project contains no audio clips and the two bodies start at rest.

![A hydraulic jump reaches the float](../Examples/Sluice/Review/Sluice.png)

## Change one thing

Start at the repository root. These commands run in separate processes and leave the remembered project unchanged.

```sh
swift build -c release --product meridian -j 4
m="$PWD/.build/release/meridian"
p=Examples/Sluice
"$m" project info --project "$p"
"$m" run @scripts/Verify.jsonl --project "$p"
"$m" run @scripts/Listen.jsonl --project "$p"
```

Compare [the isolated shell](../Examples/Sluice/Review/Shell.wav), [the same shape at one quarter stiffness](../Examples/Sluice/Review/Quarter-stiffness.wav) and [the complete mix](../Examples/Sluice/Review/Tidal-release.wav) at the same playback level. The [channel](../Examples/Sluice/Review/Channel.wav) contains water sources. The [float](../Examples/Sluice/Review/Float.wav) also includes its attached faces. These are overlapping monitor selections, so adding them together would count some events twice.

- [Verify](../Examples/Sluice/Scripts/Verify.jsonl) loads the control, then the surge. Both use the same camera and hardware. The sole initial change is a local pour of 1.36 m³ and a push toward the float. It checks the first collision at tick 72, verifies that the contact belongs to the moving parent and inspects the same strike with a different Young’s modulus.
- [Listen](../Examples/Sluice/Scripts/Listen.jsonl) renders three five-second stereo WAVs. The calm control produces exactly zero clapper samples. The material edit changes the elastic pulse, the resonant frequencies and the resulting waveform. Because the rigid solver still uses the same mass, friction and coefficient of restitution, this intervention leaves the first collision time unchanged.
- [Render the film](../Examples/SluiceFilm.jsonl) with `"$m" run Examples/SluiceFilm.jsonl --project "$p"` on macOS with Metal. The command regenerates the review files. All sound and image previews leave the source clock at zero.

In Studio, select **Tide race** and start **Test physics**. Click the water or the grid to sample bed height, depth, speed and pressure. Push, drain or pour at the probe. The inspector counts water aloft separately. **Restart** resets the world to the same initial state with the current test settings. **Discard** returns to the original scene. **Apply and stop** commits only world physics. **Water** isolates the simulated liquid layer. **Surface** isolates the vibration of solids hit by particle water. **Solo selected object** narrows the selection to a single source. No monitor changes the saved physics. [Compare four materials](WaterMaterials.md).

![Studio displaying pressure, speed, airborne volume and physical monitoring](Previews/Sluice-Studio.png)

## Reproduce the measurements

Run `node Examples/VerifyPhysics.mjs` with Node 22 or newer and the release engine. The [MCP check](../Examples/VerifyPhysics.mjs) starts a fresh process and loads each checkpoint independently. It measures five trials, checks the body and basin reports every four ticks, and calculates the first spectral peak from the generated PCM. The script prints a JSON report and removes its private captures. It never saves scene edits or changes the default link. No graphics device is required.

## Measured behavior

The 59.01 kg float carries the contact faces. The order 10 vibration calculation uses 4,864 triangles of the fully modeled bronze part, including the inside of the casting. All following results use native engine output. They are examples of the model’s behavior, with no measurements of a manufactured object.

| Five-second trial | Clapper contacts | First contact | First pulse | Strongest frequency after the first strike |
| --- | ---: | ---: | ---: | ---: |
| Calm water | 0 | None | None | Silent |
| Surge, 112 GPa | 8 | 1.200 s | 0.238 ms | 1,187.65 Hz |
| Same surge, 28 GPa | 8 | 1.200 s | 0.414 ms | 593.80 Hz |

The comparison measures the first 230 ms of nonzero mono samples with a Hann window. The camera receives the sound at 1.2067 s. The free-body values of 1,188.32 and 594.16 Hz shift slightly when surface water loads the shell. All 75 sampled movement and basin reports matched across the two stiffness trials. The peak force estimate for the first collision changed from 1.61 kN to 0.92 kN. The frequency ratio is a useful internal check. The [convergence study](MeshModes.md#measured-accuracy-and-preparation-cost) shows why the absolute pitch is still approximate.

## Rebuild the project

The [336-command recipe](../Examples/Sluice.jsonl) creates the geometry, physical materials, maps, joints, bed, shots and both checkpoints. Start in an empty project. The input HDR comes from the existing Breakwater workspace. All generated asset destinations use project folder aliases.

```sh
m="$PWD/.build/release/meridian"
project=.build/Sluice-study
"$m" project create "$project" --name "Sluice No. 4" --no-remember \
  --folder models=Art/Geometry --folder textures=Art/Surface \
  --folder renders=Review --folder scenes=Levels
"$m" run Examples/Sluice.jsonl --project "$project"
"$m" run Examples/SluiceFilm.jsonl --project "$project"
```

The same operations run over [MCP](AgentProjects.md). Use `createProject` with `terrain:false`, `remember:false` and the folder dictionary above. Omit each command’s `op` field from the tool arguments. Give separate [workers](ParallelAuthoring.md) a shared project directory and separate stdio sessions. Use `generateMaterial.previewOnly`, `generateMesh.previewOnly` and `triangleBudget` to check expensive work before allocating it. The channel uses a [4K displacement source](HighResolutionTextures.md), a [1,048,576-triangle bed](DenseModels.md), a 160 × 72 finite-volume grid and a 256 MiB [Metal mip budget](TextureResidency.md). [Screen-space detail selection](GeometryDetail.md) leaves original geometry available to the bed baker and picking.

## One set of scene properties

The simulation uses metres, seconds and kilograms, with positive Y upward. It advances 60 times a second. Calling `physics` without arguments reads the active values, derived air density, interface tension and sound speed. A partial edit preserves unspecified settings and the current fluid states. Passing `reset:true` first restores world defaults. Loading a different sky or moving the director does not replace world gravity.

| Property | Default | What consumes it |
| --- | ---: | --- |
| `gravity` | 9.80665 m/s² downward | Free fall, buoyancy, surface waves, drag-driven interactions, rain, spray, cloth, hair and gait loading |
| `characterGravityScale` | 22 / 9.80665 | Physical control fall speed at 1. Existing characters retain their authored response by default |
| `waterDensity` | 1,000 kg/m³ | Pressure, displacement, particle mass, wet loading and air entrainment |
| `dynamicViscosity` | Unset | Optional Newtonian shear in Pa·s. The same value controls mixing, heat loss, fine ripple attenuation and the decay of entrained bubbles |
| `airTemperature` | 20 °C | Gas density, propagation delay, Doppler and interaural timing |
| `airPressure` | 101,325 Pa | Absolute bubble pressure, sound radiation and air drag |
| `surfaceTension` | Unset | 0.073 N/m for normal water interfaces. Unset tanks retain their authored cohesion. An explicit zero is valid |
| `substeps` | 4 | Rigid integration within a tick, independent of the audio and gameplay clocks |
| `velocityIterations`, `positionIterations` | 24, 10 | Joint and contact convergence |
| `reflectionPaths` | 2 | Up to four first-order paths from finite collision faces. Zero disables this pass |
| `usesRecordedAudio` | True for compatibility | False suppresses recordings, sound banks and recorded cues. The interface bus remains separately controllable |

A tank can have its own acceleration vector, density, dynamic viscosity or surface tension. A null override restores inheritance. Explicit per-body gravity multipliers and existing ratio-based buoyancy still work. Use [ocean physics](OceanPhysics.md) for offshore waves, [basins](Basins.md) for variable depth and flow around a baked obstruction, and [particle tanks](Liquids.md) for free jets or moving bodies inside a bounded volume. [Fluid materials](FluidMaterials.md) and [wet surfaces](BasinWetness.md) use the evolving state. [Fabric](Garments.md) samples all three domains.

## Viscosity, energy and sound

The [seawater shot](../Examples/Sluice/Review/Tidal-release.mp4) uses 0.001077 Pa·s, the reference value at 20 °C and 35 g/kg salinity in the [MIT seawater tables, page 5](https://web.mit.edu/seawater/2017_MIT_Seawater_Property_Tables_r2b_2023c.pdf#page=5). Density is rounded to 1,025 kg/m³. The [second shot](../Examples/Sluice/Review/High-viscosity.mp4) changes only dynamic viscosity to 10 Pa·s. It deliberately retains the same optical color, density and lighting. Run `meridian run @scripts/Viscosity.jsonl --project Examples/Sluice` to repeat the comparison.

| Five seconds, sampled every four ticks | Seawater | 10 Pa·s |
| --- | ---: | ---: |
| Largest observed volume aloft | 120.64 mL | 2.44 mL |
| Largest observed number of drops | 1,133 | 9 |
| Clapper strikes | 8 | 6 |
| Last strike | 4.72 s | 2.63 s |

Dynamic viscosity divided by mass density gives kinematic viscosity in m²/s. The particle solver uses symmetric pair exchanges. The basin uses implicit diffusion across the shared depth of adjacent cells. Each reports `viscousHeat` in joules for the last tick. The budget excludes that loss from hydraulic pressure and spray. The original `liquid.viscosity` field controls numerical smoothing independently. Omitted physical viscosity preserves legacy transport, while an explicit zero overrides a nonzero world value.

An immersed sphere uses [linear Stokes resistance](https://web.mae.ufl.edu/uhk/STOKESDRAG.pdf) alongside pressure drag. Its rotation loses energy under [viscous torque](https://diposit.ub.edu/bitstreams/ca3f8e16-76e9-4666-b6cf-6cdbbb4a9ea2/download#page=25). A box uses an equivalent radius for this low-speed term. The thermal ledger tracks mechanical loss only. It does not simulate heat transfer or feed a temperature equation. Thin barriers block the physical shear exchange between particles on opposite sides.

## Author a substance once

[Ocean contacts](OceanContacts.md) use the same materials for pressure, wetting and vibration. For buoyant bodies, `waveDamping` sets resistance relative to vertical water motion and `radiusOfGyration` sets the principal moments. Rod joints accept `swingDamping` in N·m·s/rad. Inspect `bodyReport.principalInertia`, `hydraulicWork`, `viscousHeat` and `waveWork` separately.

```jsonl
{"op":"reset","terrain":false}
{"op":"physics","gravity":9.80665,"characterGravityScale":1,"waterDensity":1025,"usesRecordedAudio":false}
{"op":"physicalMaterial","name":"Alloy","base":"metal","density":7800,"youngModulus":190000000000,"lossFactor":0.007,"porosity":0.01}
{"op":"put","name":"Plate","scale":[1.2,0.02,0.7],"position":[0,-0.01,0],"physicalMaterial":"Alloy","solid":true,"vibration":{}}
{"op":"put","name":"Striker","position":[0.3,0.451,-0.1],"scale":[0.08,0.08,0.08],"mesh":"sphere","body":"dynamic","collider":"sphere","physicalMaterial":"metal","solidFraction":1}
{"op":"vibrationReport","name":"Plate","point":[0.3,0,-0.1],"direction":[0,-1,0]}
{"op":"bodyReport","name":"Striker"}
{"op":"sound","simulate":true,"solo":"Plate","seconds":1.5,"path":"Impact.wav"}
```

A direct entity binding takes precedence over the color map’s `physicalMaterial`. Unbound entities use a physical preset from the support or surface tag. The material supplies density, Young’s modulus, Poisson’s ratio, internal loss, friction, restitution, RMS relief in metres and porosity. It may also set `rolling` and `spin`, each from 0 to 1 and saved only when set: the resistance to a ball, a capsule or a cylinder rolling on it and spinning in place, as a fraction of the load times the radius it rolls on. A ball rolling at `v` stops in `7 v² / (10 · rolling · g)` and stands on a slope whose tangent is under `rolling`. Unset, both are derived from relief, stiffness, loss, friction and the load the pair bears, so a heavy ball on something soft stops sooner than a light one, and `"spin":null` clears one. A capsule or a cylinder on its side rolls only across its line. `bodyReport.turning` gives the two in force against each collider a round body touches, with the load and the half-width of the patch. [Settling.md](Settling.md) has the model, the defaults and the measurements. Physical relief and optical roughness have distinct units. Use `solidFraction` to derive mass from the collider volume, the shell gauge if present and material density. Use manual mass when a real assembly has ballast or internal hardware. Sealed displacement is separately configurable, since an empty closed hull can displace a large mass of water.

[Attached collision faces](CompoundBodies.md) transfer momentum and torque to a single dynamic root. The solver snapshots incident velocity, wetness, normal impulse, rolling work, shear work and local contact points. [Contact vibration](ContactAcoustics.md) and [flow radiation](FluidSound.md) consume these data. The same equations apply to every object.

## Check cause and effect

The [Node client](../Examples/MeridianMCP.mjs) opens a dedicated stdio process for each worker. Both the physics check and parallel example use it. The native MCP server publishes 101 tools and five resources. Restart a previously connected stdio client to refresh its tool list. You can test a complete five-worker run with `node Examples/ParallelPhysics.mjs`. The [parallel authoring guide](ParallelAuthoring.md) covers the revision checks and private drafts.

| Probe | Use it to inspect |
| --- | --- |
| `bodyReport`, `fluidContact` | Motion, mass and energy, displaced mass, local pressure, current and immersion |
| `basinReport`, `basinSample`, `liquidReport` | Conserved water volume including airborne drops, momentum, local depth and jet state |
| `vibrationReport` | [Free modes of a mesh](MeshModes.md), integrated mass, area, geometric error and coupling at a specified strike |
| `acoustics` | Mechanical input, pressure sources, energy split, pulse width, force estimate and modes at impact |
| `acousticPath` | Delay, liquid distance, interface crossings, transmission in two frequency bands and visible reflected paths |
| `sound` | Stereo 48 kHz PCM, peak and RMS levels, clipping, correlation and loudest quarter second |

Use the [contact](../Examples/ContactAudio.jsonl), [partial immersion](../Examples/ContactPatch.jsonl), [liquid](../Examples/FluidAudio.jsonl) and [immersed microphone](../Examples/ImmersedAudio.jsonl) studies for small, isolated trials. The [verification record](Physics-verification.json) contains the native checks and measurements for this build.

## Performance on the test Mac

The live Metal path ran offscreen on an Apple M5 Ultra. Each completed frame included a fixed simulation tick, scene preparation, 800 stereo audio frames at 48 kHz and GPU completion. The runs kept the entry camera, active water, meshes and materials. They used full internal resolution, SDR, no display pacing and no pixel readback. The clock advances 60 simulation steps per second of game time regardless of measured throughput.

| Run | Frames after warm-up | Completed frames/s | CPU frame p95 |
| --- | ---: | ---: | ---: |
| Sluice, 1920 × 1080 | 3 × 288 | 73.8–74.3 | 14.49–14.64 ms |
| Sluice, 2560 × 1440 | 288 | 74.1 | 14.63 ms |
| Sluice, 3840 × 2160 | 288 | 73.8 | 14.66 ms |
| Breakwater pump replay, 1920 × 1080 | 3 × 180 | 75.1–76.1 | 14.80–16.78 ms |

The separate synchronous Sluice 1080p test includes the cost of reading the framebuffer back to the CPU. The median full frame was 20.71 ms. The audio stage, including scene snapshot and synthesis, took 0.81 ms median and 0.93 ms p95. Peak counts were seven fluid voices, three impact voices and 1,352,442 visible triangles. These are short measurements on one Mac. Profile representative scenes on the shipping device.

In the pump replay at tick 1,676 the indicator lamp becomes visible and the camera cuts to Mara. Keeping shoreline history when the changed geometry cannot reach a breaker bed removed an unnecessary rebuild. With the finished character, the same synchronous frame went from 74.08 to 34.17 ms after [camera lookahead](TextureResidency.md), [vertex buffer reuse](GeometryDetail.md#animated-control-meshes) and the strand filter update. The cut needed 2.36 MB of new texture uploads, down from 149.68 MB.

The live profiler reports CPU p99 and the five slowest ticks with submission time and texture transfers. At the same cut the CPU took 20.45–21.63 ms in the three live runs. This exceeds the 16.67 ms target for a locked 60 fps. CPU timing excludes waiting for a previous submission slot. The completed throughput includes GPU completion.

```sh
player=.build/release/meridian-metal
"$player" --scene Examples/Sluice/Levels/main.scene.json --benchmark-live 288 --warmup 12 --size 1920x1080 --scale 1
"$player" --scene Examples/Sluice/Levels/main.scene.json --benchmark 288 --warmup 12 --size 1920x1080 --scale 1
"$player" --scene Examples/Breakwater/Levels/LastLight.scene.json --replay Examples/Breakwater/Scripts/Walkthrough.json --ticks 1624 --benchmark-live 180 --warmup 12 --size 1920x1080 --scale 1
```

## Limits

The rigid solver represents contact with analytic collision shapes and approximates assembly inertia at the root. Elastic modes estimate small vibrations after a contact. They do not feed structural deformation back into that solve. A depth-averaged basin has one free surface per horizontal location. Droplets use a bounded separate phase. Cloth receives water forces and absorbed mass without removing liquid from the domain. Large-scale ocean motion, local particles and finite-volume cells have different resolution and boundaries. Sound uses modal and statistical models, first-order geometric reflections and optional late room response. Digital levels are uncalibrated for a real speaker. Physical fidelity should be tested against measurements for the intended scene.
