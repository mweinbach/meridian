# Breakwater

The [ocean contact study](OceanContacts.md) follows the actual pressure on the piles, the skerry and the steel float in both shipped levels. [Watch all three at once](../Examples/Breakwater/Review/Ocean-Uncut.mp4), [move in for detail](../Examples/Breakwater/Review/Ocean-Contacts.mp4) or [remove the incoming breakers](../Examples/Breakwater/Review/Ocean-Swell.mp4). Earlier films below preserve the previous version of the game.

Mara takes the evening watch at a lighthouse station. The opening, the player controller and all three interactions share the same pier, moving water, character rig, weather and sound sources. The packaged player exported the [opening film](../dist/Breakwater.mp4) and [controller walkthrough](../dist/Breakwater-Walkthrough.mp4) with its stereo mix.

[High Water](../dist/Breakwater-High-Water.mp4) follows a swell under the dock, across three ledges and back to the moored buoy. The [fixed camera](../Examples/Breakwater/Review/Breakers.mp4) shows the full ten-second impact and drainage. In [Waterline](../Examples/Breakwater/Review/Waterline.mp4) the camera moves, exposing the water on both sides of the pilings.

![Mara at the harbor with the fine hairline, knitted scarf and canvas coat](../Examples/Breakwater/Review/Mara-portrait.png)

The [close-up sequence](../Examples/Breakwater/Review/Mara-Detail.mp4) moves across the eyes, hairline and clothing. Compare the [front view](../Examples/Breakwater/Review/Mara-front.png), [skin](../Examples/Breakwater/Review/Mara-detail.png), [woven fabric](../Examples/Breakwater/Review/Mara-fabric.png) and [gloved hand at the pump](../Examples/Breakwater/Review/Mara-grip.png). The [character workshop](../Examples/Breakwater/Scripts/Character/README.md) includes the source and a reproducible native bake.

## Play and inspect

Run `./script/build_and_run.sh` on macOS. To open an existing local build, use [Breakwater.app](../dist/Breakwater.app). Press **F** to skip the 30-second opening. Look with a mouse drag or the arrow keys, move with **WASD**, sprint with **Shift** and jump with **Space**. **2** switches to first person, **3** returns to third person and **1** enters free flight.

1. Move up the pier to the blue boathouse on the left. The ring-marked sliding door opens on approach. Go around the bow of the dinghy to the workbench. Press **F** beside the dark blue log.
2. Cross the pier to the tank marked RINSE. Press **F** at the red handwheel. The glove takes hold, the spokes turn, the gauge responds and a green indicator comes on.
3. Follow the deck toward the lighthouse. The checkpoint at the bend is automatic. Follow the lamps and steps onto the island.
4. Press **F** beside the bronze bell to the right of the tower entrance. **Backspace** returns to the most recent checkpoint. **Return** plays again after completion.

In the Mac player, press **C** during gameplay to frame the character. Drag to orbit and scroll to see the face or full body. **C** returns to the controller camera. The live simulation continues and the audio listener stays with the player. **P** pauses, **H** toggles the interface and **T** switches between authored conditions. Resume before switching conditions.

| Environment | What to inspect |
| --- | --- |
| [Afterglow](../dist/Previews/Breakwater/Afterglow.png) | Warm low sun, calmer waves and an almost dry coat |
| [Gale](../dist/Previews/Breakwater/Gale.png) | Strong crosswind, dark wet cloth, beads and a heavier sea |
| [Last light](../dist/Previews/Breakwater/Signal.png) | The default blue harbor, amber key light, rain, lightning and delayed thunder |
| [Night watch](../dist/Previews/Breakwater/Night-watch.png) | Local lamps, the rotating optic and its visible shaft in the mist |

## Edit the project

The [manifest](../Examples/Breakwater/Meridian.project.json) maps the project folders and opens [LastLight.scene.json](../Examples/Breakwater/Levels/LastLight.scene.json). The CLI, MCP server and Studio use the same workspace selection in `.meridian-link.json`. Run `./script/build_and_run.sh --studio` to open the linked project and show Sequences. To select this example explicitly, add `--breakwater`. The editor’s **Shift-Command-K** toggles the timeline. **Command-Return** starts or stops a preview. Stop restores the pre-play document.

[Workbench.scene.json](../Examples/Breakwater/Levels/Workbench.scene.json) opens in free flight before the player and mission are installed. Both scenes reference the same art. Open the environment inspector to store or recall lighting, sky, fog, water and weather together.

![The actual editor with the Breakwater project, actor, hierarchy and shot list](../dist/Previews/Breakwater/Studio.png)

### Inspect the water

For a controlled listening test, open a [material bench](WaterMaterials.md#in-studio) and select **Panel**. The four small levels share the same geometry and jet. Test physics can isolate the water pressure or the solid it sets in motion.

Choose **High Water** among the five sequences and drag to tick 814. When the simulation catches up, click the [wet middle rock](../dist/Previews/Breakwater/Water-Probe.png). The readout gives the material, film thickness, speed and entrained air. At tick 846 click the [water below it](../dist/Previews/Breakwater/Foam-Probe.png) for returning foam and drift. The editor simulates an independent copy of the level while seeking. Stop returns to the original document.

The [coastal water guide](CoastalWater.md) covers placing a breaker, matching a viewport from an agent and interpreting the [comparison measurements](Breakwater-water.json). Compare the [real-time frame](../dist/Previews/Breakwater/Breakers.png) with [64-sample path tracing](../dist/Previews/Breakwater/Water-Path-Traced.png) at tick 832.

### Scripted workflows

From the repository root, run `swift build -c release -j 4` once. The [agent guide](AgentProjects.md) starts with an empty project and shows how to create models, textures, shots and packages. To inspect this project, use the following commands.

```sh
m=.build/release/meridian
p=Examples/Breakwater
"$m" call sceneGraph '{"root":"Mara","limit":30}' --project "$p"
"$m" call sceneGraph '{"component":"liquid"}' --project "$p"
"$m" call assetInfo '{"name":"mara"}' --project "$p"
"$m" call clothReport '{"name":"Cloth · scarf"}' --project "$p"
"$m" run @scripts/ProbeWater.jsonl --project "$p"
"$m" call oceanHit '{"sequence":"High Water","ticks":814,"uv":[0.478,0.346],"aspect":1.3958333333}' --project "$p"
"$m" run @scripts/Verify.jsonl --project "$p"
```

[Verify.jsonl](../Examples/Breakwater/Scripts/Verify.jsonl) checks the director’s wood footfalls, play handoff, door trigger, objectives, checkpoint and finale using [Walkthrough.json](../Examples/Breakwater/Scripts/Walkthrough.json). The replay skips the opening, moves the controller through the level and invokes the same interaction commands as a player.

The [assembly script](../Examples/Breakwater/Scripts/Assemble.jsonl) resets the session and **replaces both example levels**. Run it in a project copy if you have made edits. It registers the shipped models, grooms, scans, HDR maps and audio, generates procedural materials and meshes, installs the motion and lighting, settles 114 simulation steps of secondary motion at world tick zero, then saves both entry points. A linked MCP client can run it with `runScript` and the same `@scripts/Assemble.jsonl` argument. Nested failures identify the included file and line. The native script format rejects recursive references.

```sh
.build/release/meridian run @scripts/Assemble.jsonl --project Examples/Breakwater
.build/release/meridian run @scripts/ReviewTurn.jsonl --project Examples/Breakwater
```

[ReviewTurn.jsonl](../Examples/Breakwater/Scripts/ReviewTurn.jsonl) writes a movie and five frames to the project’s `Review` folder. It requires Metal and macOS 26 for native movie encoding. Rerunning replaces those review files. [Icon.jsonl](../Examples/Breakwater/Scripts/Icon.jsonl) paints the project icon. The app packagers recognize a root-level `Icon.png` and `CREDITS.md`.

For parallel work, give workers separate connections to the same project. The [work board](ParallelAuthoring.md) supports parent tasks, dependencies, leased claims, staged files, previews and revision-checked merges. The host chooses the agents. Breakwater retains 11 merged assignments. `projectOverview` reports the first 128 hierarchy entries. Use `sceneGraph` to page through all 1,185 entities or filter by component, subtree and name. The project registers 350 assets and 199 shape recipes.

### Render from the command line

Run `meridian run @scripts/PhysicalReview.jsonl --project Examples/Breakwater` from the repository root on a Mac with Metal. This [review recipe](../Examples/Breakwater/Scripts/PhysicalReview.jsonl) exports a seven-second [controller and pump sequence](../Examples/Breakwater/Review/Watchkeeper-physical.mp4) and a ten-second [coastal impact](../Examples/Breakwater/Review/Breakers-physical.mp4). Both mute recordings and the interface beacon so you can hear the water in its surroundings. It verifies the return to third person and the end of the walkthrough. The two review movies are replaced on each run. The saved scenes retain their original settings.

```sh
player=.build/release/meridian-metal
p=Examples/Breakwater
"$player" --scene "$p" --sequence "High Water" --movie .build/HighWater.mp4 \
  --size 1920x1080 --scale 1.5 --fps 30 --shutter 180
"$player" --scene "$p" --portrait --preset Gale --ticks 171 \
  --capture .build/Gale.png --size 1440x1680 --scale 1.61
"$player" --scene "$p" --ticks 572 --capture .build/Face.png --size 2560x1440 --scale 1.65
"$player" --scene "$p" --movie .build/LastLight.mp4 --size 1920x1080 --scale 1.5 --fps 60
"$player" --scene "$p" --replay "$p/Scripts/Walkthrough.json" --hud \
  --movie .build/Walkthrough.mp4 --size 1920x1080 --scale 1.375 --fps 30 --shutter 180
```

Use `--sequence "Under pressure"` or `--sequence "All clear"` for a single interaction. The replay also carries the wind, cloth and wave history from the walk-up.

## The shoulder and hand corrections

[Inspect the slow-motion turn](../Examples/Breakwater/Review/Fabric-and-grip.mp4). The [native close-up script](../Examples/Breakwater/Scripts/CloseUp.jsonl) plays the arm, fingers and valve at one-fifth speed while the weather and secondary motion continue in real time. The original [gameplay cut](../Examples/Breakwater/Review/Pressure.mp4) shows the interaction at full speed.

![The actual controller replay at the pump](../Examples/Breakwater/Review/Valve.png)

- The sleeve and body share bone weights along the armhole. A fitted back yoke, narrower hood and stitched seams replace the overlapping shoulder panels. The [waxed canvas](../dist/Previews/Breakwater/Shoulder-fit.png) keeps a broad highlight in rain. The bind mesh inverts the player’s dual-quaternion blending, and the depth filter samples a wider baseline in close shots to suppress false contour lines.
- A [knitted return](../Examples/Breakwater/Review/Scarf.png) comes over the lowered back edge of the collar. Its exit line is shared with a 17-particle pinned row. The wool tail is 10.8 cm wide and 32.3 cm long. Six moving capsule contacts keep it clear of the hood and back. The render mesh has a rounded 5.36 mm hem. Pose cuts carry both particle samples into the new frame so a staged position change cannot whip the sheet across the scene.
- The [valve grip](../Examples/Breakwater/Review/Hand.png) uses a guide reach followed by an anchored reach. The wrist and finger rotations follow the moving rim. The [bell grip](../Examples/Breakwater/Review/Bell-grip.png) closes above the stopper. These are authored contacts using two-bone IK and joint curves. The fingers do not solve arbitrary objects or apply forces to the mechanism. See the [geometry measurements](Breakwater-contact.json) and [the turn in motion](../Examples/Breakwater/Review/Pressure.mp4).

### Oil and rain in the same light

The native [surface study](../Examples/Breakwater/Scripts/SurfaceStudy.jsonl) holds the animation at tick 569 and keeps the camera and lighting fixed. The [dry frame](../Examples/Breakwater/Review/Bare.png) sets oil coverage to zero. The [oil frame](../Examples/Breakwater/Review/Oil.png) raises coverage to 0.925, with the strongest response on the forehead, nose and chin. The [wet frame](../Examples/Breakwater/Review/Rain.png) adds a surface water layer and droplets. In live play the oil control starts at 0.38 and approaches 0.813 with a 45-minute half-time.

| Dry | Oil | Oil and water |
| --- | --- | --- |
| ![Dry complexion](../Examples/Breakwater/Review/Bare.png) | ![Skin oil highlights](../Examples/Breakwater/Review/Oil.png) | ![Oil with water beads](../Examples/Breakwater/Review/Rain.png) |

```sh
.build/release/meridian run @scripts/SurfaceStudy.jsonl --project Examples/Breakwater
```

## Systems and limits

| System | Behavior in this scene |
| --- | --- |
| Character | 1,099,014 triangles in close-up, 410,628 in the control pose. Both share 54 joints, 48 mesh parts, six clips and ten facial shapes. Grounding uses the toe and ankle to place the sole with two-bone IK. Foot sliding can still occur. |
| Hair and skin | 6,062 groom guides across four layers, including 491 flexible guides. Fine brows, lashes and flyaways use fractional pixel coverage on Metal and GL. Fine groom strands filter the pigment map using the projected guide length. The 4K complexion and oil charts share the original UV layout. Surface oil and rain are independent. Screen-space skin diffusion has a finite radius. |
| Clothing | Wool scarf and three nylon sheets use a fabric solver with directional stretch, shear, bending, drag, moisture and optional bounded self-contact. The [coat hem](Garments.md) uses a fitted cage over animated vertices and thigh capsules. There is no tearing or full garment-to-scene contact solve. |
| Water | The [pump](Liquids.md) recirculates 1,368 particles through a metered nozzle. Its active floor sits 18.8 cm above the modeled pan top. The [ocean](../dist/Previews/Breakwater/Buoy.png) combines gravity waves, wind ripples, reflection, refraction and ballasted buoys. Three breakers move water over sampled ledges, across air gaps and back to sea. Each bed cell represents one reachable height. |
| Weather and light | Seeded gusts, drifting cloud cover, falling rain, retained surface water, lightning and a travel-time delay for thunder. The boathouse shelter excludes rain and wind. Surface shading uses up to four nearby shelter volumes. The beam integrates fog along the cone and clips at visible geometry. |
| Audio | Seven 48 kHz mono clips for other harbor sounds. Wave pressure, runoff, the vibrating shoreline and both buoy bells use physical synthesis with spatial propagation. Movie exports are stereo. |

See [asset provenance](../Examples/Breakwater/CREDITS.md) and [character source and rebuilding](../Examples/Breakwater/Scripts/Character/README.md).

## Performance

The following tables describe the original production captures. See the [current engine measurements](WorldPhysics.md) for the refined rig and the [material and character verification record](Water-materials-verification.json) for the camera cut and asset checks.

The release player ran on an Apple M5 Ultra at 1920 × 1080 with render scale 1. It advanced the 60 Hz simulation, mixed game audio offline and submitted SDR frames to private GPU targets. The measurements include draining the queue with up to three frames in flight. They exclude display pacing, window UI and movie encoding.

| Workload | Completed frames | Completions/s | CPU frame p95 |
| --- | ---: | ---: | ---: |
| Full opening, Metal 4.1 | 1,800 | 86.21 | 12.79 ms |
| Full controller replay, Metal 4.1 | 3,080 | 91.25 | 13.61 ms |
| High Water, Metal 4.1 | 1,200 | 96.69 | 11.35 ms |
| Fixed rock shot, Metal 4.1 | 600 | 94.29 | 11.39 ms |
| Third person in Gale, Metal 4.1 | 240 | 81.58 | 12.18 ms |
| Third person at Last light, classic Metal | 300 | 92.92 | 11.25 ms |

The synchronous opening test waited for HDR readback on every frame. Median latency was 16.67 ms and p95 was 18.89 ms. It exceeded the 16.67 ms budget on 61 of 120 samples. The [raw performance record](Breakwater-benchmarks.json) includes all commands, stage timings, input hashes and warm-up counts.

### Resolution and MetalFX

Each run below rendered the same 600 ticks after seeking to tick 356. The [native 4K frame](../dist/Previews/Breakwater/Breakers-4K.png) shows the waterline at tick 832. Use these numbers for this shot and machine. In particular, the CPU frame column excludes the wait to retire an earlier GPU submission.

| Mode | Internal resolution | Output resolution | Completions/s | CPU frame p95 |
| --- | ---: | ---: | ---: | ---: |
| Native | 1920 × 1080 | 1920 × 1080 | 94.29 | 11.39 ms |
| Native | 2560 × 1440 | 2560 × 1440 | 94.71 | 11.21 ms |
| Native | 3840 × 2160 | 3840 × 2160 | 93.77 | 11.30 ms |
| MetalFX | 2560 × 1440 | 3840 × 2160 | 93.75 | 11.36 ms |
| MetalFX | 1920 × 1080 | 3840 × 2160 | 93.15 | 11.39 ms |

The earlier [strand study](Strand-coverage.json) measured isolated brow pixels at 1152 × 648. The [original GL frame](../dist/Previews/Breakwater/OpenGL-before.png) comes from that study. The current [OpenGL](../dist/Previews/Breakwater/OpenGL.png) and [OpenGL ES](../dist/Previews/Breakwater/OpenGLES.png) previews are matched 1280 × 720 captures at tick 572. Both were rendered on the Mac, with ANGLE supplying the ES 3 context. The desktop SDL3 library on this Mac was built for macOS 27. The separate GL player passed its smoke test here. Earlier macOS versions remain untested.

## Verification

The [ocean verification](Ocean-contacts-verification.json) covers the current game, both views, separate materials and the ordinary swell. The [previous physics verification](Physics-verification.json) covers both playable replays and the separate [Sluice No. 4 study](WorldPhysics.md). Both Breakwater scenes inherit the world's gravity at the wash pump. Its saved liquid state is preserved.

### Earlier release baseline

The older [verification record](Breakwater-verification.json) covers 742 tests, 87 MCP tools and five resources, along with the previous executable and media hashes. Its [water checks](Breakwater-water.json) describe the camera, contact probes and recordings used for the comparisons below. These figures are historical.

- Three simultaneous MCP sessions returned identical results for 276 samples, including a 256-point survey with repeated, out-of-order probes. The live clock stayed at zero in every session. A separate concurrency regression ran in 24 fresh processes with eight clients competing to update one task revision.
- The release CLI rebuilt the two levels and the skerry mesh byte for byte from [Assemble.jsonl](../Examples/Breakwater/Scripts/Assemble.jsonl). The separate Mara rebuild reproduced the GLB. The CLI and a fresh MCP server both completed the 53-operation gameplay check, with 35 assertions and all four objectives complete at tick 3,080.
- A hidden Studio launch from outside the repository matched a capture made with an explicit project path. The paused sequence matched continuous simulation at tick 832. The viewport count and the CLI matched at ticks 814 and 846.
- The packaged game and project produced identical breaker, buoy and Gale portrait frames. In the 64-sample path-traced water shot, five pixels differed by one level per 8-bit channel. Repeat valve shots varied by the same amount on up to 11 of 1,742,400 pixels near the hair.
- All seven films passed a full decode. H.264 video uses Rec. 709 primaries and matrix with an sRGB transfer curve. The 48 kHz stereo AAC and video durations agreed within one audio sample.

The Mac apps are ad hoc signed for local use. The [debug-signed Android APK](../dist/Breakwater-arm64-v8a.apk) targets arm64 and caps surface textures at 512 pixels. Its 17 libraries passed 16 KiB segment checks. One host process loaded the [cooked level](../Android/README.md) extracted from the APK and saved at tick 1,714. A second process restored that save and finished the remaining 1,366 ticks. No Android device was used. Touch, memory pressure, app lifecycle and device performance still need hardware verification. Keyboard, mouse and gamepad checks used recorded inputs and state tests. The desktop renders ran offscreen.
