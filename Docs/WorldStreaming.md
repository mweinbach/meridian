# Streaming static scenery

In macOS Studio, mark a prop with **Stream static scenery** in its object inspector. Select **World → World streaming → Stream marked scenery** and move the camera. The map looks down the Y axis. The white line is the viewing direction and the rings mark the full detail and visibility distances. Green means detailed geometry, blue means a distant proxy, amber means a pending build, red means the budget only fits a shared box and grey means warm geometry outside the view. Clearing the scene toggle keeps the marks. Both edits participate in scene history.

In Swift, set `prop.streamed = true` before upsert, then call `try game.setWorldStreaming(WorldStreaming())`. The optional top-level `worldStreaming` record and `streamed` flags are the only persistent data. Existing scenes have neither. Use `game.scene(aspect: aspect, pinned: ids)` to keep a host's selections at full fidelity. A solo collection or `forRender: true` uses unbatched authored geometry for isolation or final output. Authoring, picking, camera evaluation, physics, sound and references always use the original entities.

## Residency

- Live geometry node instances stay on the regular draw path so they keep their shared mesh, individual transforms, tints and motion. Use the `realize` node to create a static mesh eligible for streaming. Realizing a mesh discards per-instance tints.
- Props that triggers or logic graphs show, hide or slide stay on the regular draw path. Gameplay can toggle them while nearby scenery finishes loading. Editing a binding or graph refreshes which props can stream.
- An in-memory cell manifest indexes marked standalone opaque static props, including OBJ, static glTF parts, primitives and modeled meshes. It uses a double-precision bounds hierarchy over transformed geometry, including shapes that extend outside their origin cell. Actors, colliders, animated or bound objects, cameras and their focus targets, selected props, live modeling, custom layered surfaces and effects remain on the regular path. Unmark a hero prop if its silhouette matters across the whole set.
- The game requests visible cells in increasing order of distance to their nearest bounds. Detail and range both have a release margin to prevent oscillation. Camera turns may keep offscreen batches warm within range. New visible demand takes priority. Far cells use the coarsest prepared mesh where available, otherwise a material-coloured box per part. Matching surfaces share a draw in each cell. The shared box also covers loading and over-budget cells.
- A serial worker builds transformed vertex and index buffers in cell-local coordinates from immutable source assets. There are no per-frame file reads, synchronous waits or changes to the 60 Hz clock. A frame polls only its own tickets. Edits, level changes, restart and fork never import another scene's pending jobs. Source meshes and textures remain in the ordinary asset library. This is a render-geometry cache, not a limit on total process memory or on the library loaded when opening a level.
- CPU and GPU byte limits reserve streamed vertex and index payloads, including outstanding requests, before starting jobs. The CPU reservation includes one draw record per input part before combining materials. Both limits charge the shared cube once. The renderer retains submitted buffers until completion. Driver overhead, command buffers, source assets, the manifest, textures and simulation are separate. Set the existing material texture budget independently.
- The two frame profilers report `world` totals for the timed interval. Loads count installed pages and evictions count retired pages, including LOD changes. Stalls count visible requests waiting on a worker, measured in cell-frames. Draws count per-frame streamed geometry submissions to the scene before auxiliary passes. Limited counts admissions reduced or denied by either budget. Page completion timing can vary with machine load. Selection order, transforms and game state are independent of completion order.

## Travel check

Open [WorldTravel.scene.json](../Examples/WorldTravel.scene.json) in Studio. The two rows are at X = 1,000,000,000,004 m. Fly forward between them, turn and return. The example uses no sidecar assets. The [six-second replay](../Examples/WorldTravel.replay.json) travels 80 m forward at 20 m/s and reverses for 30 m before stopping. From the repository root the coordinator can use

```sh
swift test --filter WorldStreamingTests
swift run -c release meridian-metal --scene Examples/WorldTravel.scene.json --replay Examples/WorldTravel.replay.json --size 960x540 --warmup 0 --benchmark 360
```

The test drains the background worker **between** frames to compare both trips, including cell order, camera-relative mesh precision, solver continuity and legacy saves. The benchmark runs at normal speed and includes cold requests. Compare its draw count, stalls, evictions and peak reservations across machines without assuming identical asynchronous completion ticks.
