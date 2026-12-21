---
name: meridian-film
description: Shoot, grade and deliver film from a Meridian scene. Covers camera entities and lenses, cutscene sequences, shots and cuts, NLE speed, overlays, per-clip grades and audio tracks, compositing and color grading with AgX and .cube LUTs, dolly, orbit and focus pulls, framing, captions and sound cues, path-traced stills, render jobs to PNG, EXR with passes and graded movies, motion blur, simulation caches, and USD, GLB, EDL and OTIO exchange. Use when the user wants a cinematic shot, a camera move, a rack focus, a color grade, a short film, frames for compositing, a movie file, or the scene in Blender, Nuke or Resolve.
---

# Meridian film

A film is a **sequence** (`cutscene`) cut into **shots**, each looking through a **camera entity**, cut together by an **edit** and written by a **render job**. Everything stays editable: moves are ordinary keys, and edits are timing only. Read the `meridian` skill first for projects, units and the render loop, and `meridian-animation` for keys and curves.

## Which operation for which job

| Job | Operation |
| --- | --- |
| A camera with a real lens (focal length, f-stop, focus) | `put` with `camera` |
| Place a camera so subjects fill the frame | `frameShot` with `apply` |
| A timeline with shots, captions and sounds | `cutscene` with `timeline.shots` and `timeline.cues`; add one shot later with `shot` |
| Dolly, crane, orbit, aim, follow, shake, rack focus | `cameraMove` |
| What a shot sees, and what is in focus | `shotReport` with `subjects` |
| A still, raster or path traced | `render` with `sequence` and `ticks`; add `samples` to path trace |
| Cuts, dissolves, fades, `speed` / `speedCurve` ramps, stacked `track` overlays, grades and extra audio tracks (with `gainCurve`) | `edit`, checked with `sampleEdit` |
| Scene or shot color grading, compositing and `.cube` LUTs | `setGrade`, `clearGrade`, `gradeReport`, `compositeFrame`, `inspectLUT` |
| An EDL or OTIO for an editor | `exportEdit` |
| PNG or EXR frames, AOV passes, adaptive sampling, movies, contact sheets | `renderJob` |
| Physics and smoke that render in any frame order, or motion blur from exact times | `bakeCache`, then `cache` on job items |
| The shot for Blender, Houdini or usdview (including `UsdSkel`, `UsdLux` area lights, `UsdVol`) | `exportUSD` with `sequence`, `shot`, `fps`, `skeletons` and `cameras` |
| A prop as GLB | `exportModel` |
| A USD stage into the scene (`.usda`, `.usdz`, and `.usdc` via `usdcat` on macOS when `convertBinary` is true) | `importUSD` |

## How a shot works

- A **tick** is 1/60 s. At 24 fps one frame is 2.5 ticks, so cuts, fades and dissolves for a 24 fps delivery go on multiples of 5 ticks.
- A shot's `end` is the tick after its last frame. Shots must not overlap. `timeline.cameras` is required, even when every shot names its own camera; one key is enough.
- `frameShot` `direction` points from the subjects **toward the camera**. `[0.5,0.25,0.8]` is front-right and a little above. `fill` is the share of the shorter frame axis. It also sets the lens focus on the subjects.
- A `focusPull` racks to its target over the first 12 ticks after `from`, then holds it. Pull before the moment the audience should look.
- Sending `cutscene` again replaces shots, cues and cameras. A timeline without `tracks` keeps the sequence's tracks, so `cameraMove` keys survive; `"tracks": []` clears them. To change one shot use `shot`.
- `render` with `sequence` and every `renderJob` play the sequence on a copy. The live scene never advances.

## Recipes

These blocks run in order in one fresh project. They render at 320 to 640 pixels with few samples so the whole file takes a few seconds. For final quality see [Final quality](#final-quality).

### The set

A gallery corner: a gold orb on a plinth, two crates, a ball that will fall, and a red gem in the foreground for a rack focus. The floor and wall are wide enough that no lens sees past their edges.

```jsonl
{"op":"environment","sunDirection":[-0.6,0.45,0.4],"sunColor":[1.5,1.25,0.95],"fogDensity":0,"lights":[{"position":[1.8,2.6,2],"color":[1,0.85,0.6],"intensity":12,"radius":9}]}
{"op":"put","name":"Floor","mesh":"cube","position":[0,-0.25,0],"scale":[40,0.5,40],"color":[0.3,0.2,0.13],"roughness":0.6,"solid":true}
{"op":"put","name":"Wall","mesh":"cube","position":[0,3,-2.5],"scale":[40,6.5,0.3],"color":[0.2,0.3,0.34],"roughness":0.9,"solid":true}
{"op":"shape","name":"plinth","kind":"cylinder","radius":0.35,"height":0.9,"segments":32}
{"op":"put","name":"Plinth","mesh":"plinth","position":[0,0.45,0],"color":[0.85,0.83,0.8],"roughness":0.5,"solid":true}
{"op":"put","name":"Orb","mesh":"sphere","position":[0,1.2,0],"scale":[0.3,0.3,0.3],"color":[0.95,0.7,0.35],"metallic":1,"roughness":0.2}
{"op":"put","name":"CrateA","position":[-1.4,0.3,0.4],"yaw":0.3,"scale":[0.6,0.6,0.6],"color":[0.55,0.33,0.16],"roughness":0.8,"solid":true}
{"op":"put","name":"CrateB","position":[-1.35,0.8,0.35],"yaw":-0.2,"scale":[0.4,0.4,0.4],"color":[0.6,0.38,0.2],"roughness":0.8,"solid":true}
{"op":"put","name":"Ball","mesh":"sphere","position":[1.1,2.4,0.6],"scale":[0.3,0.3,0.3],"color":[0.15,0.35,0.8],"roughness":0.35,"body":"dynamic","collider":"sphere","mass":1,"restitution":0.6}
{"op":"put","name":"Stand","mesh":"plinth","position":[1.7,0.45,2.95],"scale":[0.45,1,0.45],"color":[0.85,0.83,0.8],"roughness":0.5,"solid":true}
{"op":"put","name":"Gem","position":[1.7,1.0,2.95],"yaw":0.6,"pitch":0.6,"roll":0.4,"scale":[0.18,0.18,0.18],"color":[0.7,0.08,0.1],"roughness":0.15}
```

### Lenses and framing

A 35 mm wide and an 85 mm close-up at f/1.4. `frameShot` moves each camera and focuses it, here to about 7.4 m for the close-up. Long lenses at low f-stops give the shallow focus that makes a rack focus read.

```jsonl
{"op":"put","name":"Wide cam","position":[3,1.6,4],"camera":{"focalLength":35}}
{"op":"put","name":"Close cam","position":[1,1.3,2],"camera":{"focalLength":85,"fStop":1.4}}
{"op":"frameShot","entities":["Plinth","CrateA","Orb"],"fill":0.9,"camera":"Wide cam","direction":[0.55,0.25,0.8],"apply":true}
{"op":"frameShot","entities":["Orb"],"fill":0.5,"camera":"Close cam","direction":[0.4,0.05,1],"apply":true}
{"op":"assert","path":"/entities/Close cam/camera/focusDistance","min":7,"max":8}
```

### Sequence, cues and camera moves

Two shots of 75 ticks each, a caption and a sound cue. `sound` records a WAV from the scene itself, so the file needs no outside audio; any WAV registered with `asset` works the same. The wide shot dollies in 0.8 m. The close-up holds the gem sharp, then racks to the orb at tick 105.

```jsonl
{"op":"sound","path":"@audio/drop.wav","seconds":1.5,"simulate":true}
{"op":"asset","name":"drop","kind":"audio","path":"@audio/drop.wav"}
{"op":"cutscene","name":"Drop","timeline":{"duration":150,"cameras":[{"tick":0,"position":[3,1.6,4],"target":"Orb"}],"shots":[{"name":"wide","start":0,"end":75,"camera":"Wide cam"},{"name":"close","start":75,"end":150,"camera":"Close cam"}],"cues":[{"tick":5,"duration":60,"caption":"Something fell in the gallery."},{"tick":80,"duration":60,"sound":"drop","source":"Orb","gain":0.6}]}}
{"op":"cameraMove","sequence":"Drop","kind":"dolly","camera":"Wide cam","from":0,"to":74,"distance":0.8}
{"op":"cameraMove","sequence":"Drop","kind":"focusPull","camera":"Close cam","target":"Gem","from":0,"to":104}
{"op":"cameraMove","sequence":"Drop","kind":"focusPull","camera":"Close cam","target":"Orb","from":105,"to":149}
{"op":"shotReport","sequence":"Drop","tick":90,"subjects":["Gem","Orb"]}
{"op":"shotReport","sequence":"Drop","tick":140,"subjects":["Gem","Orb"]}
{"op":"render","sequence":"Drop","ticks":40,"width":640,"height":360,"png":"@renders/drop-040.png"}
{"op":"assert","path":"/cutscenes/Drop/shots/1/camera","equals":"Close cam"}
```

`shotReport` lists what is in frame by `coverage`, with `x` and `y` from -1 to 1, and for each subject `inFocus` with its depth of field. At tick 90 the gem is in focus and the orb is not; at tick 140 it is the other way round. Check this before rendering anything slow.

### A path-traced still

`samples` switches `render` to path tracing. Metal with `denoise` is clean at 24 samples. Without `backend` it runs on the CPU, which works anywhere but stays grainy at low samples.

```jsonl
{"op":"render","sequence":"Drop","ticks":140,"backend":"metal","samples":24,"bounces":3,"denoise":true,"width":640,"height":360,"png":"@renders/drop-140-pt.png"}
```

The raster renderers blur a subject in front of the focus plane much less than the path tracers do. Judge a foreground rack focus on a path-traced frame.

### The edit and conform files

A fade up, a 10-tick dissolve and a fade out. A dissolve starts at the cut and runs into the incoming clip, using the outgoing shot's tail, so the edit needs `handles` at least as long as its longest dissolve. `exportEdit` writes a CMX 3600 EDL or OTIO that points at the shot renders made below.

```jsonl
{"op":"edit","name":"Cut","edit":{"fps":24,"handles":10,"clips":[{"sequence":"Drop","shot":"wide","fadeIn":10},{"sequence":"Drop","shot":"close","dissolve":10,"fadeOut":15}]}}
{"op":"sampleEdit","name":"Cut","tick":80}
{"op":"exportEdit","name":"Cut","path":"@builds/cut.edl","media":"Renders/{shot}/{shot}.####.png"}
{"op":"exportEdit","name":"Cut","path":"@builds/cut.otio","media":"Renders/{shot}/{shot}.####.png"}
```

`sampleEdit` at tick 80 shows both clips with picture weights 0.45 and 0.55.

### Render job: frames, passes, blur and movies

One job writes every shot as PNG frames with handles, two EXR frames with depth, normal and Cryptomatte passes, motion-blurred frames from the cache, the edit as an H.264 movie with sound, the sequence as a movie with captions, and a contact sheet. Software and `cpuPath` items run in the CLI; movies and Metal renderers run through `meridian-metal` beside it.

```jsonl
{"op":"bakeCache","path":"Caches/Drop.mcache","sequence":"Drop"}
{"op":"renderJob","job":{"items":[{"sequence":"Drop","shot":"*","handles":10,"output":"@renders/{shot}/{shot}.####.png","renderer":"software","width":320,"height":180,"fps":24},{"sequence":"Drop","shot":"close","output":"@renders/exr/close.####.exr","renderer":"cpuPath","samples":4,"width":320,"height":180,"fps":24,"passes":["depth","normal","object"],"frameRange":[1,2]},{"sequence":"Drop","shot":"wide","output":"@renders/blur/wide.####.png","renderer":"software","width":320,"height":180,"fps":24,"shutter":180,"shutterSamples":4,"cache":"Caches/Drop.mcache","frameRange":[10,14]},{"edit":"Cut","output":"@renders/cut.mp4","width":480,"height":270,"fps":24},{"sequence":"Drop","output":"@renders/drop-captions.mp4","width":480,"height":270,"fps":24,"hud":true},{"sequence":"Drop","contactSheet":true,"output":"@renders/sheet.png","width":320,"height":180}]}}
```

The reply gives each item's frames written and skipped and seconds per frame. Run the same job again and complete frames are skipped. Check the finished movies by decoding them:

```jsonl
{"op":"movieReport","path":"@renders/cut.mp4","frames":9,"png":"@renders/cut-check.png"}
{"op":"movieReport","path":"@renders/cut.mp4","at":1.6}
```

The reply has the size, `fps`, `frames`, `seconds`, codec and the sound's `peak` in dBFS. `sound` is missing when the movie has no audio track.

### Exchange

The close-up as a USD stage at 24 fps with real camera prims, the gem as a USDZ prop and as a GLB.

```jsonl
{"op":"exportUSD","path":"@builds/drop-close.usda","sequence":"Drop","shot":"close","fps":24,"cameras":true}
{"op":"exportUSD","path":"@builds/gem.usdz","root":"Gem","camera":false,"lights":false}
{"op":"exportModel","name":"Gem","path":"@models/gem.glb"}
```

`importUSD` brings a `.usda` or `.usdz` back. It lands where it was exported, IDs that clash get `_2`, and `sequence` turns time samples into a new sequence. Import into a fresh project, or a scene without those IDs:

```json
{"op":"importUSD","source":"@builds/drop-close.usda","name":"Drop","cameras":true,"sequence":"Drop return"}
```

## Final quality

Raise sizes and samples only after the low-resolution pass looks right. [Render settings](references/output.md) lists every job field, codec, transform and pass; read it before a delivery.

- Size `1920x1080`, `fps` 24, `shutter` 180 with `shutterSamples` 8 for motion blur.
- Stills and frames: `renderer` `metalPath`, `samples` 64 to 256, `bounces` 4, `denoise` true. `cpuPath` has no denoiser, so it needs more samples for the same grain.
- Masters: `codec` `prores422HQ` to a `.mov` with `transform` `filmicRec709`, `agx` or `agxPunchy`. HDR: `hevc10` or ProRes with `pq` or `hlg`.

## Mistakes and fixes

| You see | Cause and fix |
| --- | --- |
| `... key at tick 140.0 is outside 0.0...90.0. The tracks were kept from the earlier timeline` | A shorter `cutscene` kept `cameraMove` keys past its new end. Send `tracks` with the keys to keep, or `"tracks": []` and key the moves again. |
| `timeline: Missing field: cameras` | Give `timeline.cameras` one key even when every shot names a camera. `cameras: []` fails with `Cutscene T: cameras needs at least one key, the first at tick 0`. |
| `shot a: Plinth has no camera component` | Shots look through camera entities. `put` the camera with `camera` first. |
| A frame of floor, or the camera under the set; `frameShot` warns `Floor is between the camera and the subjects` | `frameShot` `direction` points from subject to camera. A negative y puts the camera below the floor. |
| `Cam2 already focuses on Orb` | A camera with `focusTarget` cannot be pulled. Remove `focusTarget`, or skip the `focusPull`. |
| A rack focus that shows nothing | f/8 and a wide lens keep everything sharp. Use 85 mm or longer and f/2 or lower, and check `inFocus` with `shotReport`. |
| `clip 1 (a) out point is 37 ticks, between frames at 24 fps; use a multiple of 5 ticks` | `exportEdit` needs cuts on frames. Put shot bounds, fades and dissolves on multiples of 5 ticks for 24 fps. |
| `wide needs 12 frames after its out for the dissolve into close; raise handles to at least 30 ticks` | The `edit` reply warns about this first. Renders play the dissolve anyway; set `handles` on the edit to the ticks named for `exportEdit` and shot renders. |
| `rendering every shot needs {shot} in output` | `shot: "*"` writes one sequence per shot. Put `{shot}` in the path. |
| `shots and edits set their own range; omit startTick and ticks` | With `shot` or `edit`, trim with the shot bounds or `frameRange`. |
| `PQ and HLG need hevc10, prores422HQ or prores4444` / `ProRes needs a .mov output` | H.264 is 8-bit SDR only. ProRes goes in `.mov`. |
| `movies need even dimensions` | Use even `width` and `height` for movies. |
| `denoise needs the metalPath renderer` | `denoise` is Metal path tracing only. With `cpuPath`, raise `samples`. |
| `At 24 fps use a shutter of 0° for a sharp frame or 144° through 360°` | Without `shutterSamples` the shutter must cover a whole tick. Add `shutterSamples` for smaller angles. |
| `write passes with an EXR or PNG sequence` | Movies carry no passes. Render passes to a frame sequence. |
| `hud draws captions on whole ticks; it does not combine with cache, shutterSamples or subTick blend or velocity` | Burn captions in a separate movie without those fields. Frame sequences refuse `hud` with `codec, audio and hud apply to movies`. |
| A caption changes halfway through a dissolve | An edit movie with `hud` shows the caption of the clip with more of the picture: the outgoing one until the dissolve's midpoint. |
| `no cache at ...; bake it with bakeCache or set bake true` / `is stale: entity Ball changed. Bake it again.` | Bake after the last scene change, or add `"bake": true` to the item. |
| `items[0].fps: expected 24, 25, 30 or 60, found 23.976` | Frames sit on the 60 Hz tick clock, which NTSC rates do not divide. Render at 24 and retime in the editor. |

## More

`meridian docs Shots`, `meridian docs Compositing`, `meridian docs FilmOutput`, `meridian docs SimulationCache` and `meridian docs USD` print the full guides: every shot, edit and grading field, AgX transforms, the EXR layout, HDR metadata, cache formats and USD mapping.
