# Author a Meridian project with an agent

Build an enamel lantern, inspect its PBR material and export a portable scene. The [workshop script](../Examples/AgentWorkshop.jsonl) uses the software renderer and needs no source art.

## Start in the shell

For an assembled test scene, link [Sluice No. 4](../Examples/Sluice/Meridian.project.json). Run `meridian run @scripts/Verify.jsonl --project Examples/Sluice` from the repository root. The test first observes calm water, then measures the identical rig under a surge and changes a single material property. It restores the entry scene without saving those changes. The [world physics guide](WorldPhysics.md) explains how to reproduce the entire project from the asset recipe.

Run the blocks in one shell from the repository root with the release `meridian` executable built. The temporary workspace keeps the example separate from your current project.

```sh
m="$PWD/.build/release/meridian"
ws="$(mktemp -d)"
echo "$ws"
"$m" project create Workshop --workspace "$ws" --folder models=Art/Models
"$m" project configure --workspace "$ws" --folder textures=Art/Textures
cp Examples/AgentWorkshop.jsonl "$ws/Workshop/Scripts/lantern.jsonl"
"$m" run @scripts/lantern.jsonl --workspace "$ws" --linked
```

Open `$ws/Workshop/Renders/lantern.png`. The script revolves three profiles around the Y axis, sweeps the handle along a curve and reuses a cylinder for both supports.

`generateMaterial` writes a recipe and three 128 × 128 maps under `Art/Textures/Enamel`. Setting `"material":"Enamel"` in `put` assigns `color.png`, `normal.png` and `orm.png` together. The ORM map packs ambient occlusion, roughness and metalness into red, green and blue.

`exportModel` bakes the lantern and its five children into `Art/Models/Lantern.glb`, registered as `LanternGLB`. The bench and wall stay outside the model. The script checks the map assignment and part count, renders the frame, then saves the editable level to `Scenes/main.scene.json`.

### Select and inspect an existing project

```sh
"$m" project link Workshop --workspace "$ws"
"$m" project info --workspace "$ws"
"$m" call sceneGraph '{"root":"Lantern","component":"light","limit":10}' --workspace "$ws"
"$m" project files --workspace "$ws" --folder textures
"$m" call assetInfo '{"name":"LanternGLB"}' --workspace "$ws"
"$m" call previewAsset '{"name":"Enamel","width":192,"png":"@renders/enamel.png"}' --workspace "$ws"
"$m" call render '{"width":640,"height":480,"png":"@renders/scene.png"}' --workspace "$ws"
```

Expect eight entities, four registered assets and an empty `missingFiles` list. `assetInfo` reports six model parts and no external dependencies because this GLB embeds its maps. For a glTF with separate images or buffers, check `dependencies`. Use `importAsset` to copy those files with the model.

`projectOverview` shows the first 128 IDs. Use `sceneGraph` in the CLI or MCP to search the full hierarchy. The example finds the light on `Glass` under `Lantern`. Omit `root` for the whole scene, or add `query` to match any part of an ID or mesh key. Repeat the same filters with `nextOffset` as `offset` for the next page. `entityCount` and `rootCount` cover the full scene. `matchedCount` counts filtered rows before paging. Each row includes its posed world position and inherited hidden state, even outside the camera frame.

`Meridian.project.json` selects the entry scene and maps `@scenes`, `@models`, `@textures`, `@audio`, `@environments`, `@scripts`, `@renders` and `@builds` to folders. Changing a folder affects future writes. Project selection and `importAsset.source` use workspace-relative paths. Linked scene and output paths are project-relative.

- Shell `project create` and `project link` remember the project in the workspace’s `.meridian-link.json` unless you pass `--no-remember`. Override it for one invocation with `--project Workshop`. Use `--linked` to load the remembered project with `run` or `serve`.
- To adopt a folder containing a standalone level, supply `--scene` with the level’s path inside that folder when linking. To change which saved level future connections open, use `project configure --entry`. Remembering a link stores the project path only.

### Save or package

```sh
"$m" call packageScene '{"path":"@builds/Lantern"}' --workspace "$ws"
"$m" bundle "$ws/Workshop" "$ws/SmallLantern" --max-texture 64
```

`packageScene` exports the current session, including unsaved edits. `bundle` reads the saved project or scene from disk. Both need a fresh destination and produce `main.scene.json`, `resources.json` and the registered files. The second command limits surface maps to 64 pixels on their long edge and panoramas to 64 pixels high. Keep the original project for its scripts and material recipes.

## Use Codex or another MCP client

The [ocean replay](OceanContacts.md#inspect-in-an-agent-session) demonstrates synchronized mechanical probes. Pass a list of entity IDs as `sound.oceanContacts` to isolate water pressure and the structures it excites while the whole simulation keeps running. [VerifyOceanContacts.mjs](../Examples/VerifyOceanContacts.mjs) opens a fresh worker, renders private previews and checks them against independent playhead measurements.

The server reads the same operation catalog as the CLI. Restart an existing stdio connection after updating the engine and request `tools/list` again. Use `projectOverview` to see the selected scene, missing assets, scene changes and worker assignments before editing. Use `physics`, `physicalMaterial`, `bodyReport`, `fluidContact`, `basinSample`, `vibrationReport`, `acoustics` and `acousticPath` to trace a sound back to the simulation. A physical preview accepts `sound` with `simulate:true` and an optional `solo` entity ID. Use [waterOnly or receiverOnly](WaterMaterials.md) to inspect either side of a liquid impact. Set `includeMedia:false` when collecting many numeric reports. The server lists every operation as a tool and has five resources: the project overview, file index, work board, scene state and schema. With `--tools compact` it lists the common operations and reaches the rest through `findTools` and `runTool`, which saves an agent about 370 KB of schema.

For a large asset, run [`generateMesh`](DenseModels.md) and [`generateMaterial`](HighResolutionTextures.md) with `previewOnly:true` first. Compare triangle, byte and mip costs with the scene budget. Use `assetInfo` to check the registered result and `render` to check resident textures and the draw count. A [worker draft](ParallelAuthoring.md) can own a generated model or a complete PBR set.

To increase detail on an existing rig, [refineModel](GeometryDetail.md#animated-control-meshes) retains the skeleton, animation and morph targets. With `previewOnly:true`, inspect `sourceImages` for dimensions and shared material bindings. Use `replaceImages` to incorporate selected project PNGs by image index. Use a new destination and `registerAs` when staging it for review. The [Mara worker test](../Examples/VerifyMara.mjs) links a temporary project, builds all 16 charts and verifies the complete GLB after review and merge.

To use Meridian from any folder in Claude Code, Codex or OpenCode, run `meridian agents install`. [Installation](Installation.md) explains what it sets up. The rest of this section is for working on the engine inside this repository.

Open the repository as a [trusted Codex project](https://developers.openai.com/codex/mcp/). Its [local configuration](../.codex/config.toml) starts the `meridian` server through [the launcher](../script/meridian-mcp.sh). The launcher uses the repository as its workspace. In a standalone checkout it rebuilds missing executables or ones older than their Swift sources or package manifest.

While Git has linked worktrees, the launcher skips automatic builds in both the main checkout and the linked worktrees. Other checkouts with a `.git` file also skip automatic builds. This keeps parallel editing sessions from starting duplicate builds. To use MCP there, explicitly run `swift build -c release --product meridian` and `swift build -c release --product meridian-metal` in the desired checkout before reconnecting. Current executables still start immediately.

Existing connections retain the version they started with. Reconnect after changing the engine. Ask Codex to call `projectOverview` first. Check `projectPath`, `activeScene` and `unsavedChanges`. A disconnected session lists nearby projects in `availableProjects`.

For a separate workshop inside that workspace, try this prompt.

> Use Meridian to create a fresh Workshop project. Keep my remembered project unchanged. Set models to Art/Models and textures to Art/Textures. Read Examples/AgentWorkshop.jsonl from the checkout, pass the parsed commands to writeScript at @scripts/lantern.jsonl and run it. Show me a render, check LanternGLB’s parts and dependencies, then report the saved scene path.

| Action | MCP tool and arguments |
| --- | --- |
| Create a project | `createProject` with `{"path":"Workshop","folders":{"models":"Art/Models"}}` |
| Select an existing level | `linkProject` with `{"path":"Workshop","scene":"@scenes/main.scene.json"}` |
| Set a folder | `configureProject` with `{"folders":{"textures":"Art/Textures"}}` |
| Read or replay the recipe | `readScript` or `runScript` with `{"path":"@scripts/lantern.jsonl"}` |
| Inspect one field | `inspect` with `{"path":"/entities/Cap/orm"}` |
| Locate a mesh point in the camera view | `surfaceHit` with `{"uv":[0.5,0.5],"aspect":1.7777778}` |
| Check the visible water or prop at a future frame | `oceanHit` with `{"sequence":"High Water","ticks":814,"uv":[0.478,0.346],"aspect":1.3958333333}` |
| Inspect an intersection or draining film | `oceanSample` with `{"xz":[4.2,-14.38],"includeContact":true}` |
| Compare several contacts in one preview | `oceanSurvey` with `{"probes":[{"xz":[5.24,-15.22],"ticks":814},{"xz":[5.2,-14.12],"ticks":846}]}` |
| Preview and save direct edits | `render` with `{"width":480,"height":360}`, then `save` with `{}` |

MCP keeps project selection local to the connection by default. Add `"remember":true` to `createProject` or `linkProject` for future connections.

For the shell example, have a stdio client launch `"$m" mcp --workspace "$ws" --project Workshop` with the expanded paths. Initialize JSON-RPC, discover tools with `tools/list` and send `tools/call` requests. Omit `op` and `id` from `arguments`. Nested commands still need `op`. The first text block carries the native JSON reply. Check `isError` on every result. A successful stdio process exit can include individual failed calls.

### Keep a batch small

Use `oceanSurvey` to compare many coastal contacts. Each probe’s offset is relative to the same live tick. Up to 256 results come back in the order requested. The server can share one forward simulation even when the requested offsets are out of order. Forecasting from a paused sequence leaves the live playhead paused. A client connected before an engine rebuild needs a fresh stdio session to discover new tools.

Use `load` with `{"path":"@scenes/LastLight.scene.json","details":false}` for the Breakwater project. It returns the same progress fields as `step`. The full scene remains available to `inspect` and `sceneGraph`. Omitting `details` returns the complete snapshot.

For repeated MCP calls, set `includeMedia` to `false` on `render`, `previewAsset`, `reviewWork` or `sound`. This skips preview encoding and transfer. Requested output files and the text results are unchanged. Leave the option out for the one or two frames you want to see. This is an MCP transport option. A JSONL script already returns text and writes its media directly.

```json
{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"render","arguments":{"sequence":"High Water","ticks":814,"backend":"metal","width":960,"height":540,"png":"@renders/worker-2-814.png","includeMedia":false}}}
```

Start the render on a freshly loaded level at tick zero. Each worker should use a distinct output path. Compare the returned tick, dimensions, visible geometry, luminance and image fingerprint before requesting an inline preview. Use [coastal probes](CoastalWater.md) to tell a geometry problem from a material or lighting change.

| Read with `resources/read` | Contents |
| --- | --- |
| `meridian://project/overview` | Project, active scene, hierarchy, assets and unsaved changes |
| `meridian://project/files` | First page of files and registered keys. Use `projectFiles` for filters and pagination. |
| `meridian://project/work` | Shared tasks, owners, revisions and blockers |
| `meridian://scene/state` | Current in-memory scene and simulation |
| `meridian://engine/schema` | Operation names, required fields and nested types |

## Share an object between scenes

Use [linked asset libraries](AssetLibraries.md) when several scenes should follow one saved prop. The [two-scene example](../Examples/LinkedLibrary.jsonl) creates a source and two consumers, moves the instances independently, changes the source mesh and refreshes each consumer explicitly. It also detaches the second copy.

## Choose how to edit

Use `sceneGraph` with `component:"vibration"` to find parts with solved geometry, `component:"dynamicBody"` for mass owners or `component:"fixture"` for attached contacts. The `material` filter resolves explicit and inherited physical material names. For example, `{"op":"sceneGraph","root":"No 4","component":"fixture","material":"Bell bronze"}` finds the eight faces welded to the floating assembly in Sluice. Each node names its dynamic owner where applicable. `assetInfo` includes objects using a separate vibration proxy.

- `call` performs one operation in a fresh process. Add `--save` for a direct scene edit. `serve` keeps a session open for newline-delimited JSON and continues after errors. `schema` prints the catalog.
- `run` stops on the first failing line. Blank lines and lines whose first non-whitespace character is `#` are skipped by `run`, `runScript`, `readScript` and `stageWork`, and reported line numbers still match the file. A plain filename is relative to the invoking directory. `@scripts/…` resolves inside the linked project. `runScript` also stops at the first error and retains earlier edits and files. A script may call other project scripts up to eight levels deep. Cycles are rejected with a file and line trace. [Breakwater’s assembly](../Examples/Breakwater/Scripts/Assemble.jsonl) combines 23 native scripts. For an all-or-nothing group of scene edits without file writes, use `editScene`.
- For parallel work, start separate connections to the same project. Use `planWork` to assign disjoint records, `claimWork` to reserve a task and `stageWork` to submit a private draft. Review the diff and preview with `reviewWork`, then pass the reviewed revision to `mergeWork`. [Parallel authoring](ParallelAuthoring.md) covers delegation, leases, conflicts and recovery.
