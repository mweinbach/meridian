# Materials on flowing water

[Rebuild this pump and trough](../Examples/FluidMaterials.jsonl) from native mesh and material commands. The stream leaves a brass nozzle, hits the pool beside a solid baffle and recirculates. The strainer under the surface is a useful check on refraction.

![A brass nozzle throwing a stream across a worn enamel tank toward a steel baffle](../dist/Previews/FluidMaterials.png)

## Run the example

From the repository root, use a fresh output directory. The script writes six procedural material sets, a saved scene at tick 79 and a 1440 × 810 Metal capture. It needs no external assets. To run on a machine without Metal, change the last operation's `backend` to `software`.

```sh
swift build -c release -j 4
workspace="$(mktemp -d)"
.build/release/meridian run Examples/FluidMaterials.jsonl --workspace "$workspace"
echo "$workspace"
```

Open `Rinse.png` and look through the stream at the boards, then through the surface at the grating. The splash should form where the stream lands. `Rinse.scene.json` retains the moving particles and relative paths to the material sets under `Surfaces`. Keep these together.

The scene sets `physics.usesRecordedAudio` to `false`. The pump and impact sounds come from the moving liquid. The example has no recorded sound assets.

At startup the steel baffle occupies part of the initial fill. The script settles the unpowered pool against it for 90 solver ticks, checks that the world clock is still at zero and then switches on the nozzle. That keeps displaced water from erupting beside the baffle before the stream reaches it. The camera and audio start with the pump.

The six-second **First wash** sequence moves from the valve and nozzle to the point of impact. The following capture continues from the saved scene. To film startup instead, move the `save` operation just above the 79-tick `step` in your copy of the script and run it in a fresh directory.

```sh
.build/release/meridian-metal --scene "$workspace/Rinse.scene.json" \
  --sequence "First wash" --movie "$workspace/First-Wash.mp4" \
  --size 1440x810 --fps 60 --duration 6 --scale 1.35 --exposure 0.37
```

The tank holds 2,709 particles at 45 mm spacing, about 247 litres of nominal volume. The pump discharges through a 24 mm radius outlet. A turbulence setting of 0.018 limits lateral speed at launch to 1.8% of axial speed. Changing the world's gravity changes both the stream's trajectory and the finer waves on its surface.

For a gravity check, start a fresh world with `{"op":"reset","terrain":false}`. Copy the single `Water` command from the material example below and omit its `material` key so the test needs no assets. Set the jet's turbulence to zero, choose gravity with `physics`, step 37 ticks and add the tank center height of 0.36 m to `liquidReport.upper[1]`. The table compares the highest particle center with the ballistic peak of a point launched at 2.65 m/s vertically from 0.211 m.

| Gravity in m/s² | Simulated peak in m | Ballistic peak in m |
| ---: | ---: | ---: |
| 8 | 0.6424 | 0.6499 |
| 9.80665 | 0.5616 | 0.5690 |
| 14.7 | 0.4425 | 0.4499 |
| 19.6133 | 0.3827 | 0.3900 |

The shortfall of about 7.4 mm is consistent with the semi-implicit integrator at 180 Hz. Nominal volume remained 246.86 litres in all four runs.

For a lower-cost [live variant](../Examples/FluidMaterialsLive.jsonl), run the second script in the same workspace. It opens the original scene, rebuilds the nozzle and seeds 1,024 particles at 60 mm spacing. The larger outlet maintains a continuous stream at this resolution. It also changes the flow rate from about 6.2 to 10.9 litres per second. The new scene and image use the separate name `Rinse-Live`.

```sh
.build/release/meridian run Examples/FluidMaterialsLive.jsonl --workspace "$workspace"
```

## Measured costs

These offscreen measurements used the release build and Metal 4.1 on an Apple M5 Ultra at 1280 × 720. The `profile` command ran eight warm-up ticks and measured 60 frames with the camera fixed. Both fixtures include the tank, valve, three lights, depth of field and simulated audio. The high-detail setting exceeded the 16.67 ms budget on every measured frame. The live setting met it on every measured frame.

| Fixture | Simulation median | Scene construction median | Rendering median | Total median | Total p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 45 mm, three substeps | 11.13 ms | 5.40 ms | 4.04 ms | 20.32 ms | 22.11 ms |
| 60 mm, two substeps | 1.98 ms | 2.98 ms | 2.61 ms | 7.60 ms | 8.01 ms |

The renderer computes box coordinates and projected current together. It indexes the six possible chart faces directly for each source vertex. In an earlier paired run of the 45 mm setup before settling the pool, median scene construction fell from 9.77 ms with the general UV mapper to 5.42 ms. The time includes reconstructing the moving surface.

## Author a material with MCP or the CLI

For an existing project, create a material and bind it to a volume. With MCP, use each `op` as the tool name and pass the remaining fields as arguments. The first command uses the project's texture folder.

```jsonl
{"op":"generateMaterial","name":"Clearwater","pattern":"waterRipple","size":512,"seed":932,"roughness":0.094,"wear":0.16,"relief":0.71}
{"op":"put","name":"Water","position":[0,0.36,0],"material":"Clearwater","color":[0.057,0.232,0.249],"uv":{"projection":"box","scale":[1.22,1.22],"rotation":0.22},"liquid":{"size":[1.95,0.72,0.96],"spacing":0.045,"fillMax":[1,0.19,1],"substeps":3,"viscosity":0.025,"surfaceTension":0.073,"aeration":0.95,"jet":{"center":[-0.575,-0.149,-0.044],"radius":0.285,"velocity":[2.18,2.65,0.15],"nozzleRadius":0.024,"turbulence":0.018}}}
{"op":"step","ticks":79}
{"op":"liquidReport","name":"Water"}
```

The `waterRipple` recipe produces a seeded, tileable height field, a tangent-space normal map, a subtly tinted color layer and a linear ORM map. `relief` scales the slopes. `wear` varies suspended tint and finish. To also write a separate 16-bit displacement image, pass `"heightMap":true`. The reconstructed fluid surface already supplies its own displacement, so that image is optional.

| Entity input | Effect on the liquid |
| --- | --- |
| `texture` | sRGB pigment multiplies the liquid's linear tint. The resulting color affects scattering and absorption over the distance travelled in water. |
| `normalMap` | A linear tangent-space normal changes the reflection and refraction directions. Unresolved slopes broaden the highlight. |
| `orm` | Red attenuates indirect illumination and reflected light. Green multiplies the roughness. Water stays dielectric even with a metallic blue channel. |
| `uv` | Controls the chart, repeat scale, rotation in radians and offset in repeats. Editing it preserves particle state. |
| `liquid.aeration` | Controls scattering from local shear and plunging flow. The maps contain no baked whitecaps. |

Use `"projection":"original"` for local XZ metres, `"planar"` for the same plane centered at (0.5, 0.5), and `"box"` for a jet with steep sides. `"cylindrical"` wraps around the tank's local Y axis. The box chart projects the current onto each face's axes. Cylindrical charts use the local UV gradients. Both can have seams where the chart changes.

On horizontal and box projections, the particle centroid carries the texture through horizontal translation. For local shear the renderer backtraces two short overlapping intervals and hides each reset while its weight is zero. This bounds stretching in a churning flow. The projected rate is limited to 32 repeats per second on each axis. The same material maps also work on [shallow basins](Basins.md).

## Optical checks and limits

The normal detail uses gravity-capillary dispersion, `ω² = gk + σk³/ρ`, for four wave numbers. A volume inherits gravity and density unless it supplies an override. Its optical surface tension defaults to 0.073 N/m. An explicit `surfaceTension` also enables the corresponding particle force. Setting both gravity and surface tension to zero stops intrinsic ripple propagation. Moving water can still transport texture detail.

With `dynamicViscosity` enabled, the surface also uses the [weak-viscosity wave decay rate](https://labo.msc.u-paris.fr/~berhanu/papers/fluids-07-00137-v3.pdf#page=12), `2νk²`. The amplitude is evaluated over one local period, because the flow continuously renews the short waves. The CPU prepares four gains per draw and the software, Metal, Metal ray and GL renderers use the same values. The wind-sea Fourier spectrum applies the attenuation to its individual slopes. Short ripples disappear first. The weak-damping expression is an optical approximation at high viscosities. It does not predict a complete overdamped free surface.

Compare the [seawater](../Examples/Sluice/Review/Tidal-release.mp4) and [10 Pa·s](../Examples/Sluice/Review/High-viscosity.mp4) shots. The fluid’s color maps and the illumination stay fixed throughout both runs.

Metal and GL rasterization first measure the nearest exit or opaque intersection. Only a thin closed volume with a measured exit before the opaque surface receives the second refraction used for a jet. A basin has one free surface and retains its aeration even in fast flow.

For a refracted ray that overshoots the bed, up to three refinement steps locate the crossing. This prevents a submerged object from separating into two images at common oblique angles. Screen-space refraction can only recover visible geometry. The software rasterizer measures the nearest water chord and samples the bed along the viewing ray. CPU and Metal path tracers can follow additional submerged interfaces at higher cost.

The live mesh stores speed, entrained air and UV drift separately from a mapped UV chart. The extra four signed normalized values fit in the existing 48-byte vertex stride. A static GLB retains the projected chart and maps. Simulation, time-varying refraction and flow remain in the editable scene.

Run `swift test -j 4 --filter 'LiquidMaterialTests|LiquidPumpControlTests'` to check material transport, the position of a submerged stripe against Snell's law, absorption at thin exits, both Metal renderers, ray tracing and save/load continuity. See [Free-surface liquids](Liquids.md) for the solver and [Coastal water](CoastalWater.md) for ocean contacts.
