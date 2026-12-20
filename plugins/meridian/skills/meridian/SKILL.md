---
name: meridian
description: Start here for any work with the Meridian engine. Covers projects, the MCP tools and CLI, the edit-render-check loop, saving and coordinates. Use when the user wants to make or change a 3D scene, model, animation, simulation, shot, movie or game with Meridian, or mentions a Meridian.project.json or *.scene.json file.
---

# Meridian

Meridian is a 3D engine you drive with JSON commands. One set of commands models, textures, rigs, animates, simulates at a fixed 60 Hz, renders and packages a game. Every command is an **operation** with a name and fields.

## Pick the next skill

| Task | Skill |
| --- | --- |
| Shapes, polygon modeling, modifiers, curves, text, remeshing, UVs, recipes, trees, scatters, textures, principled materials, area lights, HDR skies | `meridian-modeling` |
| Sculpting, skin graphs, multires, dynamic topology, retopology, detail baking, layered 3D painting, hair grooming | `meridian-sculpting` |
| Skeletons, skinning, poses, constraints, space switching, property drivers, walk cycles, routes, property curves | `meridian-animation` |
| Rigid bodies, colliders, joints, ragdolls, cloth, rope, soft bodies, Voronoi fracture, force fields, particles, smoke and fire, water, contact sound | `meridian-physics` |
| Cameras, shots, edits, color grading, AgX compositing, path-traced frames, movies, simulation caches, USD | `meridian-film` |
| Player, missions, triggers, navigation, sound, packaging a playable game | `meridian-game` |

## Call operations

**With the MCP server.** Common operations are tools, such as `put`, `render` and `save`. The rest are one step away:

1. `findTools` with `{"query":"rope"}` lists matching operations. Pass `{"names":["rope","bodyJoint"]}` to get their full fields. A long reply is shortened and says so. Name one field, such as `put.light`, to see all of it.
2. `runTool` with `{"name":"rope","arguments":{...}}` runs one. Do not put `op` in `arguments`.

Look up an operation before its first use. Unknown fields are rejected, so a guess costs a round trip.

**With the shell.** The same operations run through `meridian`:

```sh
meridian project create Demo          # make a project and remember it for this folder
meridian call sceneGraph '{"query":"crate"}'
meridian run @scripts/build.jsonl --linked
meridian docs                         # list the full guides; meridian docs Joints prints one
```

`call` starts a new process, so scene edits are lost unless you add `--save`. `run` executes a JSONL script in one process and stops at the first error.

Prefer a script for anything with more than a few steps. Write it with `writeScript`, replay it with `runScript`, and the scene can be rebuilt from scratch.

## Work in this loop

1. **Look first.** Call `projectOverview`. If no project is linked, use `createProject` with `{"path":"Demo"}` or `linkProject` with the folder of an existing one. Paths are relative to the workspace folder. If `unsavedChanges` is true and the edits are not yours, ask before discarding them.
2. **Edit.** `put` creates or patches one entity. `editScene` applies a list of commands and keeps none of them if one fails.
3. **Simulate if it moves.** `step` advances the live world. `render` with `ticks` advances a private copy instead.
4. **Look at the picture.** Call `render` and view the image. A successful reply only means the command ran. Check framing, scale, lighting and intersections yourself.
5. **Measure what a picture cannot show.** Use `world` for positions, `inspect` with a JSON Pointer for state, and `assert` to make a script fail when a value is wrong.
6. **Save.** Nothing is written until `save`. Edits made after the last save are lost when the session ends.

A live step changes the scene you save. Build and save first, then simulate on a copy, or `load` the saved scene again after testing.

## A complete first scene

```jsonl
{"op":"put","name":"Floor","position":[0,-0.25,0],"scale":[12,0.5,12],"color":[0.35,0.36,0.38],"roughness":0.8,"solid":true}
{"op":"put","name":"Crate","position":[0,3,0],"yaw":0.4,"color":[0.6,0.35,0.15],"body":"dynamic","mass":20}
{"op":"put","name":"Lamp","mesh":"sphere","position":[1.6,1.4,1],"scale":[0.3,0.3,0.3],"emission":[3,1.8,0.7]}
{"op":"environment","sunDirection":[-0.5,0.8,0.5],"sunColor":[1.6,1.5,1.35],"fogDensity":0}
{"op":"camera","position":[3.4,2.1,4.6],"yaw":-0.64,"pitch":-0.27,"fovY":0.7}
{"op":"save"}
{"op":"step","ticks":180}
{"op":"assert","path":"/entities/Crate/position/1","min":0.49,"max":0.51}
{"op":"render","width":640,"height":360,"png":"@renders/first.png"}
```

## Conventions

- **Axes:** +X right, +Y up, −Z forward. Right-handed.
- **Units:** meters, kilograms, seconds and radians. One tick is 1/60 s.
- **Yaw and pitch:** yaw 0 faces −Z. Positive yaw turns right (clockwise from above) for cameras and entities. Positive pitch looks up. `angularVelocity` and `orientation` are right-handed, so a positive Y rate turns left.
- **Colors:** linear RGB. Emission above 1 is brighter than white.
- **Box size:** `scale` is the full size of the unit cube, not half of it. A box resting on y = 0 sits at half its height.
- **Entity IDs** are the names you give `put`. Reusing a name patches that entity.
- **Collections:** group entities into flat or nested hierarchies (`parent`) with `setCollection`, `removeCollection` and `listCollections` for viewport/render visibility, locking and light linking.
- **Parents:** a child's position is local to its parent. `reparent` keeps the world pose. `put` with `parent` does not.
- **Paths** are project-relative. `@scenes`, `@models`, `@textures`, `@audio`, `@environments`, `@scripts`, `@renders` and `@builds` follow the project's folder map. `importAsset.source` is workspace-relative.

## Render well

- The default `software` backend runs anywhere. Use `"backend":"metal"` for speed and for the real-time look of the player.
- Add `samples` for path tracing (and optional `noiseThreshold` / `minSamples` for adaptive sampling). 32 to 64 with `"backend":"metal","denoise":true` is enough for a look. `bounces` needs `samples`.
- Pass `viewpoint` with `position` and `lookAt` to try an angle without moving the saved camera. `frameShot` finds a camera for named entities. Give it a `direction`, or it keeps the current one.
- After `renderMovie` or a `renderJob` that writes a movie, call `movieReport` with its `path`. It returns the length, frame count, codec and sound level of the finished file with a contact sheet, so no other video tool is needed. `"at":1.6` shows one frame.
- Set `"includeMedia":false` on MCP renders you do not need to see.

## When something fails

| Message or symptom | Cause |
| --- | --- |
| `Unexpected field` | Wrong field name. Look the operation up with `findTools`. |
| Black or empty frame | Check `visibleDraws` in the reply. Zero means the camera is not facing the scene. |
| Object should not be seen | Use `"hidden":true` on `put`. It still collides. |
| Object missing from physics | `put` needs `"solid":true` for a fixed collider or `"body":"dynamic"` for a moving one. |
| Edit vanished | It was never saved, or it ran in `meridian call` without `--save`. |
| `sceneChangedOnDisk` is true | Another writer saved the scene. Reload before saving, or pass `overwrite` only if the user agrees. |

Several agents can work on one project. Use `planWork`, `claimWork`, `stageWork`, `reviewWork` and `mergeWork`, and read `meridian docs ParallelAuthoring` first.
