# Coastal water

Start with the [current contact study](OceanContacts.md) for pressure-driven sound and spray, the moving floats, the ordinary swell control and the isolated recordings. The older captures below show development of the coastal solver.

[High Water](../dist/Breakwater-High-Water.mp4) follows a swell under the pier, over the rocks and back to the buoy. The [fixed camera](../Examples/Breakwater/Review/Breakers.mp4) stays on the same three rocks for ten seconds. The [moving camera](../Examples/Breakwater/Review/Waterline.mp4) shows the intersections with the pier and the moving float.

![Water running off the ledges in the player](../dist/Previews/Breakwater/Breakers.png)

[See the same instant with 64-sample Metal path tracing](../dist/Previews/Breakwater/Water-Path-Traced.png). The [water verification record](Breakwater-water.json) includes the sampled depths, contact tests and a frame-by-frame comparison with the reference clip.

| Moment | What to look for |
| --- | --- |
| [Timber, tick 276](../dist/Previews/Breakwater/Pier.png) | A crest meets the posts and braces. The contact line rises on the struck face and wets the barnacles. |
| [First approach, tick 475](../dist/Previews/Breakwater/Shallows.png) | The lip curls in from the right while the lower ledge is still visible. The next swell builds over 0.54 seconds. |
| [Main impact, tick 778](../dist/Previews/Breakwater/Wave.png) | Spray detaches from the crest as water reaches the top of the skerry. |
| [Return, tick 878](../dist/Previews/Breakwater/Undertow.png) | The upper slab drains to a lower one. Returning water carries bubbles into the pool. |

## See the same event in a game

Build from the repository root on macOS. The first player command opens the optional sequence. The second writes a single frame without opening a window.

```sh
swift build -c release -j 4
p=Examples/Breakwater
player=.build/release/meridian-metal
"$player" --scene "$p" --sequence "High Water"
"$player" --scene "$p" --sequence "High Water" --ticks 832 --mute \
  --capture .build/Breaker.png --size 1920x1080 --scale 1.5
```

The usual opening remains **Last Light**. The optional sequence runs for 1,200 ticks at 60 Hz and hands back control after 20 seconds. The water follows the world clock. Starting a sequence in a running scene can show a different part of the swell. For exact comparisons start from a fresh level load and advance the world to the same tick.

The [Breakers recipe](../Examples/Breakwater/Scripts/Breakers.jsonl) holds the camera from tick 356 and disables lightning in its local session so the flash cannot skew a brightness comparison. The shot uses 24 fps and a 180° shutter. [Waterline](../Examples/Breakwater/Scripts/Waterline.jsonl) uses 30 fps. Both export the game’s stereo mix. Rerunning either recipe replaces its movie in the project’s Review folder.

```sh
m=.build/release/meridian
p=Examples/Breakwater
"$m" run @scripts/Breakers.jsonl --project "$p"
"$m" run @scripts/Waterline.jsonl --project "$p"
```

A shutter of zero records sharp poses. A nonzero shutter integrates scene-linear light from the actual 60 Hz poses before tone mapping. It closes at a camera cut. Minimum exposures are 144° at 24 fps, 150° at 25 fps, 180° at 30 fps and 360° at 60 fps. Fast drops can still reveal the 60 Hz sampling interval.

## Make a small test first

[CoastalWater.jsonl](../Examples/CoastalWater.jsonl) builds a stone slab, wooden pile and rubber fender. It needs no models, textures or sound files. Its last line uses Metal. Choose the software backend on a machine without Metal.

```sh
mkdir -p .build/coast
.build/release/meridian run Examples/CoastalWater.jsonl --workspace "$PWD/.build/coast"
```

Open `.build/coast/Breaker.png`. The sheet passes over the slab and pours off its edge. The script compares the film on the slab with returning foam just beyond it, then queries wood and rubber. It verifies that taking the samples left the working scene at tick zero.

### Place the wave in Studio

1. Stop preview and aim the center of the viewport at a low ledge. In **Environment**, enable the ocean and expand **Breaking waves**.
2. Hover over the placement controls to see the center marker. Choose **Probe** to check the intended surface. The nearest mesh, terrain or mean sea plane wins. A ray through clear sky falls back to a point six metres ahead, within the camera’s clipping range.
3. Choose **Add at center**. The initial wave is 3 m across, 1.2 m high and scheduled two seconds ahead. Its direction starts at the current ocean heading. Set **Travel** toward the front of the ledge. **First tick** uses the world clock. **Repeat** uses seconds and zero gives a single impact.
4. For a dry wall, check the wave direction, solid height and the space in front of it. For an exposed ledge, follow the film into a channel. The instrument distinguishes the visible object from the film owner below an overhang. It also reports how fast returning foam is moving.

### Inspect a moving shot

In **Sequences**, select **High Water**. Drag to tick 814 (13 seconds and 34 ticks). The camera responds immediately. While **Simulating…** is visible, Studio is advancing an isolated copy of the scene. Once it finishes, click the wet rock to inspect a film or the sea to check the returning foam. A new seek clears the old reading. Stop restores the pre-play document, including its world clock and mission state.

![A paused Studio preview measuring the water on the middle rock](../dist/Previews/Breakwater/Water-Probe.png)

The following command saves Studio’s own viewport and inspector without activating a window or playing sound. The probe takes normalized image coordinates from the top left. Use a matching viewport aspect ratio to compare off-center points with another renderer.

```sh
.build/release/meridian-studio --project Examples/Breakwater \
  --sequence "High Water" --ticks 814 --probe 0.478,0.346 --smoke .build/Water-Probe.png
.build/release/meridian-studio --project Examples/Breakwater \
  --sequence "High Water" --ticks 846 --probe 0.44,0.93 --smoke .build/Foam-Probe.png
```

The [second reading](../dist/Previews/Breakwater/Foam-Probe.png) measures returning foam. Studio reports the size and triangle count of the frame used for that capture. Look at the drift speed separately from the velocity of the sea below it.

### Set the material

Set `surface` on the entity when its contact material is known. Otherwise the engine tries the registered texture’s surface tag, then an unmapped metallic value above 0.75, then stone. A packed ORM multiplier alone cannot identify a metal. Mesh hits can resolve a model part. Hull probes use the owner of the buoyant collider.

| Surface | Response |
| --- | --- |
| Stone | Strong breakage, broad reflected pressure, retained moisture |
| Wood | Softer foam, narrower splash, long-lived wet film |
| Metal | Sharp pressure response with faster drainage |
| Rubber | Less spray and a short, soft contact band |
| Sand, gravel, grass and snow | Distinct spread and retention for granular or soft banks |
| Water | Excluded as a solid waterline obstacle |

Ordinary opaque meshes participate when visible. For an imported multi-part character or prop, opt in with a surface tag, a collider or a waterline audio source. Transparent, cutout, hair, fabric simulation, trigger and liquid geometry are excluded from the solid shoreline survey. A boot entering water and a rigid body plunging into it have separate entry paths. Use `waterline: true` on a spatial audio source to move the wash sound to the struck part of that mesh. [TideLine](../Examples/Breakwater/Scripts/TideLine.jsonl) and [Littoral](../Examples/Breakwater/Scripts/Littoral.jsonl) show the actual bindings.

### Listen to the ledge

The first pressure pulse comes from the crest. The fraction that overtops the rock spreads its sound across the arriving sheet and the returning water. Move the wave sideways, raise a shelf, or change its `surface` to hear the difference. The strongest part of the wash follows the center of the turbulent flow. Distance, direction, occlusion and submersion affect what reaches the listener. Lowering `physics.gravity` slows the return. Zero gravity removes the breaking surf.

Bind a physical material or a vibrating member to a ledge to hear its measured [waterline and sheet work](OceanContacts.md#how-the-coupling-works). The mixer uses the actual wet friction, falling water, return and structural modes. On unbound beds the ambient model still estimates the first downstream drop from per-cell inlet rate, transit time and fall height. Both paths provide pressure and a [bubble spectrum](FluidSound.md#how-work-becomes-a-pressure-signal) independently of rendering.

From the fixed camera at tick 356, call `{"op":"acoustics","ticks":435}` to sample the main return. Omit the name filter to include `breakers`, keyed by the zero-based wave group. At tick 791 the third group reported 1.344 m³/s of effective discharge and 5.22 kW of hydraulic power. These measurements precede listener attenuation and include the travel time from shore.

In rain, a nearby roof colors the patter and attenuates the outdoor sound. In the open, the nearest solid within 5 m below the listener supplies the material, provided it is above the waterline. Metal gives a brighter attack than rubber. A wet film reduces the difference. The filter preserves average power as the listener moves between surfaces.

The [listening recipe](../Examples/Breakwater/Scripts/WaterAudio.jsonl) exports the pump and the breakers in isolation, plus a shore mix with weather and local effects. It mutes the mission beacon in both shore takes, matching the [recording-free movie](../Examples/Breakwater/Review/Breakers-physical.mp4). To include the normal gameplay cues, copy the [Breakers recipe](../Examples/Breakwater/Scripts/Breakers.jsonl) and replace its `renderMovie` line with the command below. Choose a fresh output name. The simulation advances on a copy, leaving the camera at tick 356.

```jsonl
{"op":"sound","path":"@renders/Breakers.wav","seconds":10,"simulate":true}
```

The CLI and MCP return a `levels` object alongside the file path. Set `includeMedia` to `false` on MCP for a text-only result. The meter reads the exact 16-bit output, including the final limiter and quantization. It leaves the live audio thread untouched.

- Compare `leftRMSdBFS` and `rightRMSdBFS` to check panning and distance. `correlation` is the normalized stereo dot product. Opposite channels can cancel when folded to mono, even when `silent` is false.
- `samplePeakdBFS` gives the largest absolute sample. `fullScaleSamples` counts samples at either integer limit. These measurements do not estimate peaks between samples.
- `monoRMSdBFS` measures the average of the two channels. `loudestWindow` reports `startSeconds`, `durationSeconds` and `monoRMSdBFS` for the loudest complete 250 ms window on a 50 ms grid. A shorter clip uses its entire duration. The first window wins a tie. Silent channels omit decibel fields, and a silent mono fold has no peak window.

The comparison below uses the first 10 seconds of each capture.

| Capture | Overall RMS | Loudest window starts |
| --- | ---: | ---: |
| Earlier engine mix, offline PCM | −28.44 dBFS | 6.05 s |
| Material and flow response, offline PCM | −28.44 dBFS | 7.25 s |
| Shared bubble response and atmospheric propagation, offline PCM | −28.20 dBFS | 7.25 s |
| Same response with recorded audio disabled | −28.43 dBFS | 7.25 s |
| Transmission and body drag, recorded audio disabled | −28.42 dBFS | 7.25 s |
| Retuned surface and return, recorded audio disabled | −28.50 dBFS | 7.35 s |
| Retuned ocean only | −29.01 dBFS | 7.30 s |
| [Shorter bubble decay with weather, no interface cues](../Examples/Breakwater/Review/Shore-mix.wav) | −28.69 dBFS | 7.35 s |
| [Shorter bubble decay, ocean only](../Examples/Breakwater/Review/Breakers-water.wav) | −29.11 dBFS | 7.35 s |
| Supplied reference, Video Tool mono preview at 24 kHz | −28.22 dBFS | 7.40 s |

The earlier exported movie measured −28.54 dBFS in the Video Tool preview. Resampling and AAC encoding can affect the measured level. The camera, wave schedule and playback speed were identical in both engine runs.

## Inspect an intersection from an agent

```sh
.build/release/meridian run @scripts/ProbeWater.jsonl --project Examples/Breakwater
```

[ProbeWater.jsonl](../Examples/Breakwater/Scripts/ProbeWater.jsonl) starts High Water, advances to tick 401 and identifies a stone triangle in view. The batch checks three ledges, a pile, a hull, a fender and open water. Its last assertion checks that the live clock is still at 401.

Use the same commands over [MCP](AgentProjects.md) by sending each operation name as the tool name and omitting `op` from its arguments. For example, start at a newly loaded level with the following requests.

```jsonl
{"op":"load","path":"@scenes/LastLight.scene.json","details":false}
{"op":"director","action":"play","name":"High Water"}
{"op":"step","ticks":401}
{"op":"surfaceHit","uv":[0.2757,0.6349],"aspect":1.77777777778}
{"op":"oceanSurvey","probes":[{"xz":[5.24,-15.22],"ticks":413},{"xz":[6.4,-15],"ticks":413},{"xz":[5.2,-14.12],"ticks":445}]}
```

- `surfaceHit` uses normalized top-left screen coordinates. It reports the posed entity, material, part, triangle, surface normal, UV and world position. It picks meshes through the procedural sea. Pass X and Z from the world position to a gauge.
- `oceanHit` tests the visible mesh, terrain and displaced sea triangles against the same ray. It returns the nearest target and a contact sample at that world XZ, or null for the sky. It ignores suspended spray and optical refraction. Use `{"sequence":"High Water","ticks":814,"uv":[0.478,0.346],"aspect":1.3958333333}` on a fresh level. In this view the ray reaches Sea Skerry 108. The water film is about 61.7 mm deep. The analytic water sample can differ slightly from the rendered triangle height between vertices.
- `oceanSample` returns open-water elevation, normal, orbital velocity and crest. Add `includeContact: true` for the scene’s obstacles, their wave shadows, local run-up and the overland flow. A point with no contact can still have an active film or return.
- `oceanSurvey` takes 1–256 probes. Each `ticks` value is an offset from the same live tick, from 0 through 216,000. The engine advances one private simulation in time order and returns results in request order. A positive lookahead resumes only the private copy of a paused sequence. Each row has `tick`, `xz` and, where there is an ocean, `sample`. Call the tool directly for readings. The project-level `runScript` wrapper returns a project overview.
- Each `runoff` entry identifies its breaker. `rise` is local surface displacement in metres. `foam` is the fractional coverage of the return, `foamVelocity` its XZ drift in m/s and `impact` the fresher, shorter-lived response. A `film` gives its owner, surface, sampled point, depth, velocity, aeration and last wet tick. Multiply depth by 1,000 for millimetres. Terrain uses `isTerrain: true` and an empty entity ID.

For parallel comparisons, start each worker on the same level and world tick. Give each its own MCP connection and output paths. Use [the project work board](ParallelAuthoring.md) for edits that need review and a revision-checked merge.

## Set scale and cost

| Ocean setting | Units and bounds |
| --- | --- |
| `level`, `height`, `wavelength` | Mean sea level in metres within ±10¹², approximate peak displacement 0–16 m, dominant wavelength 1–200 m |
| `direction`, `chop`, `color` | Nonzero XZ travel vector, sharpness 0–1, linear RGB channels 0–1 |
| `windSpeed` | Sustained 10 m wind speed from 0 to 40 m/s. Weather gusts separately drive the airborne droplets, rain, hair and cloth. |
| `foam`, `spray`, `reflections` | Foam response and spray amount 0–1. Planar reflections default on. Turning spray off leaves the moving sheet and its drainage. |
| `shoals` | Up to 64 circular foam zones with a world XZ center and a radius of 0.1–5,000 m. Use solid geometry for a blocking wall. |
| `breakers` | Up to eight groups. A group or a positive sea wind speed activates coastal contact. |

A group requires `center`, `direction`, `width` (0.4–8 m), `height` (0.1–3.5 m) and `firstTick` (0–5,184,000). Its optional `duration` is 0.25–1.8 s and defaults to 0.92 s. `interval` is zero for a single impact or 480–5,184,000 ticks between strikes. `shelter` damps ambient swell locally from 0 to 1. A 32-bit unsigned `seed` controls shape variation.

Set **Formation · s** to make a wave rise locally. A value of 0.75 starts the packet 45 ticks before impact and brings it smoothly to full height at the strike. The `formation` property accepts 0.25–2.25 seconds. Omit it in JSON or enter zero in Studio to use the usual offshore approach. **Surge · s** controls the pulse of water delivered across the ledge. These two times can be edited independently.

### What the engine solves

The wave field combines gravity waves with two 128 × 128 frequency bands for short surface detail. The near water grid carries height, normal and foam. A 288 × 288 contact map covers 36 m square around the camera. The engine intersects transformed triangles with the waves, redirects pressure from struck faces and cuts interpolation paths at intervening surfaces. Moving carriers include slide motion, rigid rotation and posed actor tracks.

Each active shore event uses a local 128 × 128 height field. Two steps per world tick move water and entrained air across the sampled rock or terrain. Exposed outlets launch falling parcels. The solver checks intervening cells in flight order. A lower ledge can catch a stream and the receiving material controls how much air the impact entrains. Sheets and retained drips need a connected edge to move between cells. Submerged outlets drain without throwing a new sheet.

An 80 × 80 return grid carries pressure, suspended bubbles and floating foam. The visible pattern follows the same local currents that move the foam between cells. When the renderer draws a splash it projects the base onto the final displaced ocean triangles and clips its spread at the nearest waterline crossing. The world simulation uses the underlying water field so moving the camera does not change the collision.

These are bounded surface solvers. A fixed bed stores one reachable height per column. Moving objects contribute live contacts, displacement and spray. They do not rebuild the entire seabed each tick. A stack of caves, a fully flooded interior or a breaking wave enclosing a large air volume needs a different volume representation. Use the [finite liquid solver](Liquids.md) for a nozzle or tank.

Screen-space refraction loses access to geometry outside the image. The GPU contact filter suppresses a local contribution if its 25 cm bin needs more than 64 crossings. The CPU retains the complete mask. GL uses normal hardware depth testing without the extra soft transition when the longer render dimension exceeds 2,048 pixels.

## Repeat the visual comparison

With Node.js and FFmpeg available, run the [comparison script](../Examples/Breakwater/Scripts/CompareWater.mjs) against a local copy of the ten-second reference. The optional second argument selects a replacement capture. The script only reads the clips and prints JSON.

```sh
node Examples/Breakwater/Scripts/CompareWater.mjs /path/to/reference.mp4
```

Both videos are sampled at 24 fps and reduced to 320 × 180. The script decodes each clip to RGB with its own color matrix and uses the same Rec. 709 luma weights on both. Four fixed rectangles track the percentage of pixels above 148 on the 8-bit scale. A positive frame offset means the rendered peak arrived later.

| Area during the main surge | Reference peak | Rendered peak | Difference | Reference bright area | Rendered bright area |
| --- | ---: | ---: | ---: | ---: | ---: |
| Crest | 7.083 s | 7.167 s | +2 frames | 28.3% | 28.0% |
| Upper rock | 7.542 s | 7.542 s | 0 frames | 51.3% | 48.9% |
| Lower ledge | 7.958 s | 7.917 s | −1 frame | 54.4% | 53.1% |
| Pool | 9.125 s | 8.958 s | −4 frames | 59.8% | 56.4% |

The smaller first wash peaked at 1.958 seconds in the pool in both clips. It reached its brightest point on the lower ledge seven frames late, with 28.5% coverage against 28.8% in the reference. Some falling streams are still straighter than the reference in the main surge. Highlights, exposure and framing all affect these comparisons.

For a physical check, the flight replay sampled 319,322 cell transitions on the three waves. Endpoint-only collision missed 5,506 solid crossings on this fixture. The revised traversal missed zero above the 0.1 mm measurement threshold. A second check compared 11,520 emitted splash centers with vertical rays through displaced ocean triangles. The maximum height difference was below 0.002 mm on this scene.

At [full 4K resolution](../dist/Previews/Breakwater/Breakers-4K.png), the camera uses the 32-bit depth surface for occlusion. The Metal renderer saves a single-channel 32-bit guide only when both a coastal ocean and whitewater are visible. It reuses this guide on both sides of a window. At 4K the guide occupies about 32 MiB. The GL path uses the captured depth texture up to its resolution limit. The sloping-stone test compares a 6 mm foam gap to its analytically expected opacity.
