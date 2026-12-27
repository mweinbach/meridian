# Meridian

Meridian is a Swift game engine with a fixed 60 Hz simulation, native macOS Studio, a [desktop editor for Linux and Windows](Docs/PortableStudio.md), native Metal and OpenGL players, an Android NativeActivity, a portable software renderer and CPU and Metal path tracers.

**Make something with an agent.** `./install.sh --build --agents all` installs Meridian Studio and the `meridian` command, then connects Claude Code, Codex and OpenCode. Open one of them in an empty folder and ask for a model, a shot or a level. [Installation](Docs/Installation.md) covers downloads, updates, the bundled skills and removal.

**Or start with [Breakwater](Docs/Breakwater.md).** Take the night watch as Mara. Check the log in Slip 04, test the wash pump and cross the causeway to ring the bell. Everything runs in one simulation, from the opening camera move through the player’s last interaction.

![The Breakwater pier, bell buoy and skerry](Examples/Breakwater/Review/Ocean-Overview.png)

Install [Git LFS](https://git-lfs.com/) before cloning to fetch the full character models and the 4K movie. If you already cloned the project, run `git lfs install` and `git lfs pull`. The build scripts generate `dist/` locally.

- [Watch and hear the ocean hit the pier, skerry and buoy in 4K60](Examples/Breakwater/Review/Ocean-Contacts-4K60.mp4). Compare [one fixed view](Examples/Breakwater/Review/Ocean-Uncut.mp4) with [ordinary swell alone](Examples/Breakwater/Review/Ocean-Swell.mp4), then [isolate each physical source](Docs/OceanContacts.md).
- [Hear water strike wood, stone, steel and rubber](Docs/Previews/Water-Materials.wav), [listen to changes in panel stiffness](Docs/Previews/Panel-Stiffness.wav) or [open the controlled experiment in Studio](Docs/WaterMaterials.md). The same measured impacts drive the liquid and the surface it hits.
- [Watch Mara in close-up](Examples/Breakwater/Review/Mara-Detail.mp4), inspect the [4K complexion](Examples/Breakwater/Review/Mara-detail.png) and [gloved hand](Examples/Breakwater/Review/Mara-grip.png), or [rebuild the rig and its textures with MCP](Examples/Breakwater/Scripts/Character/README.md#build-with-the-project-tools).
- **[Watch Sluice No. 4](Examples/Sluice/Review/Tidal-release.mp4)**, [compare a thicker liquid](Examples/Sluice/Review/High-viscosity.mp4) or [open its editable project](Examples/Sluice/Meridian.project.json). A surge lifts a moored float, swings a pendulum and excites a bronze shell. The scene has no audio assets or timed strikes. [Run the controls](Docs/WorldPhysics.md).
- [Set gravity and materials](Docs/WorldPhysics.md), [read how orientation and solver state are kept](Docs/RigidBodyState.md), [see how bodies are solved, slept, woken and TOI-substepped per island](Docs/Islands.md), [see how driven bodies are stopped, spin is resisted and heaps settle](Docs/Settling.md), [build a compound body](Docs/CompoundBodies.md), [choose a collider shape](Docs/Colliders.md), [join bodies with hinges, sliders and motors](Docs/Joints.md), [turn a rig into a ragdoll](Docs/Ragdolls.md), [simulate cloth, rope and soft bodies](Docs/Deformables.md), [fracture meshes with Voronoi cells and apply force fields](Docs/DestructionAndFields.md), [emit deterministic instanced particles](Docs/Particles.md), [measure mesh vibration](Docs/MeshModes.md) and [listen to contact](Docs/ContactAcoustics.md) or [fluid motion](Docs/FluidSound.md).
- [Model a channel](Docs/Basins.md), [bake its bed and wet lines](Docs/BasinWetness.md), [drive coastal waves](Docs/OceanPhysics.md), [shade a particle jet](Docs/FluidMaterials.md) or [simulate volumetric smoke, fire and local fog with volumetric shadows, drag and OpenVDB export](Docs/Volumes.md).
- [Generate dense GLBs](Docs/DenseModels.md), [build models from a recipe of solids, sweeps, scatters and grown trees](Docs/GeneratedModels.md), [build high-resolution maps](Docs/HighResolutionTextures.md), [compose any surface from a texture graph](Docs/TextureGraphs.md), [generate or capture HDR environments](Docs/Environments.md), [choose geometry detail](Docs/GeometryDetail.md) and [budget Metal mip residency](Docs/TextureResidency.md).
- [Run High Water](Docs/CoastalWater.md#see-the-same-event-in-a-game), [inspect the rock from a fixed camera](Examples/Breakwater/Review/Breakers.mp4) or [follow the buoy and pilings](Examples/Breakwater/Review/Waterline.mp4). [Coastal water](Docs/CoastalWater.md) covers placing a wave, choosing materials and sampling the results.
- [Inspect the scarf and valve grip](Examples/Breakwater/Review/Fabric-and-grip.mp4) at one-fifth speed or [compare skin oil and rain](Docs/Breakwater.md#oil-and-rain-in-the-same-light).
- [Render the opening and walkthrough](Docs/Breakwater.md#render-from-the-command-line) or [replay the route](Examples/Breakwater/Scripts/Walkthrough.json).
- [Install Meridian and connect your agents](Docs/Installation.md). [Build a project with the CLI and MCP](Docs/AgentProjects.md). [Coordinate parallel workers](Docs/ParallelAuthoring.md) through a shared assignment board and isolated drafts.
- [Import animated FBX models, export a posed FBX and bake or play Alembic geometry caches](Docs/GeometryInterchange.md).
- [Model with polygons](Docs/PolygonModeling.md), [stack non-destructive modifiers and skin graphs](Docs/Modifiers.md), [build curves, lofts, NURBS patches, 3D text and SVG shapes](Docs/Curves.md), [sculpt with brushes, masks, face groups, forms, dynamic topology and trim](Docs/Sculpting.md), [sculpt across multiresolution levels](Docs/Multires.md), [voxel-remesh, quad-retopologize and draw cages on a target surface](Docs/Remeshing.md), [edit, relax, stitch, pack and inspect UVs](Docs/UVEditing.md), [bake normals, height, occlusion and curvature onto light meshes](Docs/Baking.md), [paint layered PBR textures in 3D](Docs/SurfacePainting.md), [groom hair with brushes](Docs/Grooming.md), [inspect assets with clay, matcaps, cavity, wireframe, contact sheets and interactive path tracing](Docs/ModelingViews.md), [cut, repair, unwrap and reduce meshes](Docs/MeshTools.md), [share principled PBR materials between entities](Docs/Materials.md), [light a scene from emissive surfaces](Docs/Materials.md#emission), [configure scale-invariant directional sun shadows](Docs/Shadows.md), [place area lights, omnidirectional local shadow maps and light linking](Docs/AreaLights.md), [animate any property with curves](Docs/AnimationCurves.md), [drive entity, material, shape-key and joint properties with expressions](Docs/Drivers.md), [build a skeleton, bind a shape and paint weights](Docs/Rigging.md), [pose, constrain, switch space and inspect motion paths on a rig](Docs/PoseAnimation.md), [generate motion from recipes](Docs/GeneratedAnimation.md), [send a character on two, four or six legs along a route with planted feet](Docs/GeneratedTravel.md), [cut shots into an edit with speed ramps, overlay tracks, grades, waveforms and audio tracks](Docs/Shots.md), [grade and composite frames with live or offline AgX and GTAO](Docs/Compositing.md), [render adaptively sampled path-traced sequences, AOV passes and HDR movies](Docs/FilmOutput.md), [bake physics and smoke simulation caches and render sub-tick motion blur](Docs/SimulationCache.md) and [exchange scenes, skeletons, area lights and binary `.usdc` as USD](Docs/USD.md).
- [Edit the character](Examples/Breakwater/Scripts/Character/README.md), [fit a skinned garment](Docs/Garments.md) or [build a liquid simulation](Docs/Liquids.md). [Asset credits](Examples/Breakwater/CREDITS.md) travel with the project.

## Make a film and play its set

[Last Ferry](Examples/LastFerry/README.md) builds a ten-shot film and a playable night shift on the same landing. Open the edit to change the camera moves, adjust a handoff or retime the sound. The dialogue sheet gives recording cues for the captioned lines. The example includes a small preview job, a 4K master job and a game replay.

- **Direct a performance.** [Map character controls](Docs/CharacterControls.md), [import a BVH take](Docs/BVH.md), [animate a face](Docs/FaceAnimation.md) and [pass a prop between actors](Docs/PropHandoff.md).
- **Finish a shot.** [Solve a camera from landmarks](Docs/CameraCalibration.md), [track and key a plate](Docs/TrackedFootage.md), [mix stereo stems](Examples/Audio/Mixer.md), [exchange a timeline](Docs/EditExchange.md) or [share a render across machines](Docs/SharedRendering.md).
- **Build a level.** [Grade roads and riverbeds](Docs/Landscape.md), [stream static scenery](Docs/WorldStreaming.md), [add an interactive puzzle](Docs/GameplayGraphs.md), [direct autonomous actors](Docs/Actors.md) and [branch a quest](Docs/Quests.md). The [two-player relay](Docs/Coop.md) runs locally with simulated packet delay and loss.

## Try the 3D ocean

[Watch the 10-second simulation with sound](Examples/Breakwater/Review/VolumeOcean.mp4) or [inspect the solver and controls](Docs/VolumeOcean.md).

The [volumetric Breakwater recipe](Examples/Breakwater/Scripts/VolumeOcean.jsonl) runs a finite-depth wind sea through the pier and skerries with the scheduled breaker list empty. It samples the moving buoy and water in a 56 × 22 × 92 grid. The open boundary supplies swell from the surrounding sea. The 4K contact study above uses the earlier coastal model.

```sh
swift build -c release --product meridian
.build/release/meridian run @scripts/VolumeOcean.jsonl --project Examples/Breakwater
```

In an MCP session use `runScript` with `@scripts/VolumeOcean.jsonl`, then query `oceanVolumeReport` or `oceanVolumeSample` at an XYZ point. The experiment runs in memory and leaves the saved levels unchanged.

## Run on macOS

Use Swift 6.2 or newer. Run from the project root. Studio uses the same saved project selection as the CLI and MCP server. Pass `--project PATH` to the `meridian-studio` executable to choose a different project, or `--new` for a clean scene.

```sh
./script/build_and_run.sh
./script/build_and_run.sh --studio
```

The first command stages and opens `dist/Breakwater.app` with its models, textures and WAV files. The second opens the project scene in `dist/Meridian Studio.app`, which also holds the `meridian` command and the agent plugin. Both are local, ad hoc signed builds. Use `--build` to package without opening a window or `--verify` for a hidden launch and frame capture. The same flags work after `--studio`.

| Control | Action |
| --- | --- |
| W A S D, Shift, Space | Walk, sprint, jump |
| Drag or arrow keys | Look around |
| C, then drag or scroll | Inspect the character, orbit or zoom. C returns to play |
| T, H | Cycle environments or toggle the HUD |
| G | Strike the surface under the center mark |
| F | Interact with the current objective or skip a skippable sequence |
| 1, 2, 3 | Fly, first person, third person |
| Backspace, Return | Return to a checkpoint, replay the whole level after finishing |
| P, R, Esc | Pause, reload the scene, quit the Metal player |

**Gamepad** support is shared by the Mac player, Studio play mode, SDL and Android. The left stick moves and the right stick turns. Use the south button (A) to jump, west (X) to interact, skip or play again, east (B) to respawn and north (Y) to cycle cameras. Hold the left shoulder to sprint, press the right trigger to strike, or use the right shoulder to descend in fly mode. Prompts follow the most recent input device and use Xbox-style button names.

In Studio, press **Command-K** (or **F3**) for the command palette, **Control-Option-Q** for quad-view, **Shift-Z** for the progressive path-traced viewport, **Shift-Command-K** to open Sequences and **Command-Return** to play or stop. Drag the timeline to preview a shot. Stop restores the exact pre-play document. The [authoring guide](Docs/Authoring.md) covers nested collections, workspace presets, the asset browser (including drag-and-drop), camera composition guides, the timeline, material controls, physics, navigation, sound and project files.

## Verify a playable project

```sh
MERIDIAN_VERIFY_MARA=1 swift test -c release -j 4
.build/release/meridian run @scripts/Verify.jsonl --project Examples/Breakwater
.build/release/meridian-metal --scene Examples/Breakwater --portrait --preset Gale --ticks 88 \
  --size 1080x1350 --capture .build/Portrait.png
```

[Verification results](Docs/Breakwater-verification.json) include package and media checks. [Verify.jsonl](Examples/Breakwater/Scripts/Verify.jsonl) checks the 30-second opening and plays a controller input recording through all four objectives. It requires no window or audio device.

## Stormwatch

Use `./script/build_and_run.sh --stormwatch` or `./script/build_and_run.sh --studio --stormwatch` to open the original foundry level. After its opening, use **G** at the kiln, cross the boardwalk with **W** and use **F** at the flywheel.

```sh
swift test -c release
swift run -c release meridian run Examples/stormwatch-replay.jsonl
```

Run the tests optimized. The whole suite takes about five minutes that way on an M5 Ultra and about two hours in a debug build.

The [replay check](Examples/stormwatch-replay.jsonl) runs the saved scene for 1,110 ticks. It checks the opening, breach, boardwalk contact, steward route, pendulum joint, moving gate, power restoration, finale and return to gameplay. To regenerate the editable scene from the Foundry assets, run `swift run -c release meridian run Examples/stormwatch.jsonl`. That command replaces `Examples/stormwatch.scene.json`.

### Capture and profile

The Metal player can render offscreen. These commands create a still, an 18.5-second movie with stereo sound, and a timing report. Movie export requires macOS 26 or newer. The live player and still-image path remain available on earlier supported systems.

```sh
swift build -c release -j 4
.build/release/meridian-metal --scene Examples/stormwatch.scene.json \
  --ticks 222 --capture .build/Steward.png --size 1920x1080 --hud
.build/release/meridian-metal --scene Examples/stormwatch.scene.json \
  --replay Examples/stormwatch.replay.json --movie .build/Stormwatch.mp4 \
  --size 1280x720 --fps 30 --hud
.build/release/meridian-metal --scene Examples/stormwatch.scene.json \
  --replay Examples/stormwatch.replay.json --size 1920x1080 \
  --benchmark 1098 --warmup 12
```

Use `--sequence "Current returns"` for an individual sequence. Omit `--replay` and `--duration` to export the remaining active sequence. `--hud` includes captions and mission graphics. Movie captures omit the interactive skip prompt. `--mute` removes the audio track. [Exact picture rates](Docs/FilmOutput.md#exact-picture-rates) include 24, 25, 30, 50, 60 and the three rates with denominator 1001.

The [profiling notes](Docs/Performance.md) cover this scene. Use `--benchmark` for synchronized HDR readback or `--benchmark-live` to time GPU-completed presentation into private textures. [Breakwater measurements](Docs/Breakwater.md#performance) distinguish both from display refresh.

## Author and package other levels

```sh
swift run meridian schema
swift run meridian serve
swift run meridian mcp --workspace .
swift run -c release meridian bundle Examples/stormwatch.scene.json .build/StormwatchGame
```

The CLI accepts one JSON object per line. The schema lists operations, fields and nested data types. The MCP server exposes the same operations with inline frame and WAV previews. Use a fresh output directory for `bundle`. A bundle contains `main.scene.json`, its transitive asset files and a resource manifest. SwiftPM execution through the agent is disabled unless the host explicitly supplies `--allow-swiftpm`.

## Other platforms

- The [desktop package](Desktop/Package.swift) uses SDL3 and OpenGL 3.3. With SDL3 and pkg-config installed, run `swift run --package-path Desktop -c release meridian-play --scene Examples/stormwatch.scene.json`. Add `--smoke .build/desktop.png` for a hidden render. It supports the same `--sequence`, `--replay` and `--ticks` selectors.
- The [Android build](Android/build.sh) needs the Swift 6.3.3 Android SDK, its configured NDK, Android SDK platform 36, build-tools 36.0.0, JDK and zip. Run `Android/build.sh arm64-v8a Examples/Breakwater dist/Breakwater-arm64-v8a.apk --max-texture 512`. The player uses EGL and OpenGL ES 3 with adaptive internal resolution, a display-resolution HUD, AAudio and touch input. Software rendering is the fallback. Use the left half to walk, the right half to look, and the lower-right prompt to skip a cinematic.
- iOS hosts can import the `Meridian` library and use `AppleRenderer`, `AppleSound` and `Game`. This project does not include a standalone iOS application.
- The portable library and CLI use SwiftPM. The CI workflow covers macOS, Linux and Windows builds. Local cross-compilation alone does not establish device performance.

## License

Meridian is available under the [MIT License](LICENSE). It covers the engine, the tools, the plugin, the guides and the example content made for this project.

The examples also use some CC0 assets by other artists: the character and harbor sources listed in the [Breakwater credits](Examples/Breakwater/CREDITS.md), the [Tucker Wreck](https://polyhaven.com/a/tucker_wreck) sky in Sluice, and [Ship Pinnace](https://polyhaven.com/a/ship_pinnace) by James Ray Cock, Rico Cilliers, Nicolò Zubbini and Yann Kervran in `Examples/Models/Pinnace.glb`.
