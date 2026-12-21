# Render settings

Fields for shots, camera moves, render jobs and exchange, with delivery settings. These fragments assume the scene and sequence `Drop` from the film skill.

## Shot fields

| Field | Meaning |
| --- | --- |
| `name`, `start`, `end` | Unique name; first tick and the tick after the last |
| `camera` | Camera entity. Omitted: the sequence's camera keys |
| `exposure` | Display stops for PNG and movie output, not linear EXR |
| `transform` | `filmic`, `filmicRec709`, `agx`, `agxPunchy`, `pq` or `hlg`; a job's `transform` wins |
| `lens` | `fStop`, `focusDistance`, `sensorHeightMM` override for the shot |
| `hide`, `show` | Entities hidden or shown for this shot only |
| `environment` | Environment preset during the shot |

Change one shot without touching the rest of the timeline or its camera moves:

```json
{"op":"shot","sequence":"Drop","name":"close","shot":{"name":"close","start":75,"end":150,"camera":"Close cam","exposure":0.3,"hide":["CrateB"]}}
```

## Camera moves

| `kind` | Fields | Keys |
| --- | --- | --- |
| `dolly` | `distance` along the view, negative pulls back | position |
| `crane` | `height`, optional `target` to keep framed | position, yaw, pitch |
| `orbit` | `target`, `degrees` counter-clockwise from above | position, yaw, pitch |
| `lookAt` | `target`, `offset`, `damping` seconds | yaw, pitch |
| `follow` | `target`, `offset`, `damping` | position, yaw, pitch |
| `shake` | `amplitude` degrees, `frequency` Hz, `seed` | yaw, pitch |
| `focusPull` | `target` | focus distance |

Moves ease in and out; `"easing":"linear"` keeps a constant speed. A move replaces keys of the same paths between `from` and `to`, so an orbit after a dolly on the same camera and range wins.

```json
{"op":"cameraMove","sequence":"Drop","kind":"orbit","camera":"Wide cam","target":"Orb","degrees":20,"from":0,"to":74}
{"op":"cameraMove","sequence":"Drop","kind":"crane","camera":"Wide cam","height":0.6,"target":"Orb","from":0,"to":74}
{"op":"cameraMove","sequence":"Drop","kind":"shake","camera":"Close cam","amplitude":0.4,"frequency":3,"from":75,"to":149}
```

## Render job items

| Field | Default | Notes |
| --- | --- | --- |
| `output` | required | `.png` or `.exr` pattern with `####`, or `.mp4` / `.mov` |
| `sequence`, `shot`, `edit` | live scene | `shot: "*"` needs `{shot}` in `output` |
| `handles` | edit's, else 0 | Ticks before and after each shot |
| `width`, `height`, `fps` | 1920, 1080, 30 | Movies need even sizes; `fps` 24, 25, 30 or 60 |
| `renderer` | `metal` | `metal`, `software`, `metalPath`, `cpuPath` |
| `samples`, `bounces`, `denoise` | 64, 3, false | Path renderers; `denoise` with `metalPath` only |
| `noiseThreshold`, `minSamples` | none | Optional deterministic Welford adaptive sampling (`noiseThreshold` 0.0001...1.0) |
| `shutter`, `shutterSamples` | 0, 1 | Degrees; time samples per frame for exact-time blur |
| `passes` | none | `depth`, `normal`, `albedo`, `emission`, `motion`, `object`, `position`, `uv`, `ao`, `mist`, `shadow`, `diffuse`, `specular`, `indirect` |
| `codec`, `transform` | `h264`, `filmic` | See below |
| `grade` | none | Optional `CompositeStack` override for the item (also applies to offline movie export) |
| `cache`, `bake` | none, false | Play a `.mcache`; `bake` makes or extends it first |
| `frameRange` | all | `[first, last]`, to split a shot or trim an edit (including trimmed movie audio) |
| `contactSheet`, `animatic` | false | One PNG of every shot; one held pose per clip |
| `hud`, `audio` | false, true | Captions burn into sequence and edit movies; movies carry the mix |

| Codec | Container | Transforms |
| --- | --- | --- |
| `h264` | .mp4, .mov | `filmic`, `filmicRec709`, `agx`, `agxPunchy` |
| `hevc10` | .mp4, .mov | all but `linear` |
| `prores422HQ`, `prores4444` | .mov | all but `linear` |

EXR is scene-linear with half colour and float depth and motion. A PNG sequence with `passes` writes each pass as an EXR beside the frame, such as `close.depth.0001.exr`.

## Delivery

A path-traced EXR plate with passes and motion blur, and a ProRes review movie of the edit:

```json
{"op":"renderJob","job":{"items":[{"sequence":"Drop","shot":"close","output":"@renders/plate/close.####.exr","renderer":"metalPath","samples":128,"bounces":4,"denoise":true,"width":1920,"height":1080,"fps":24,"shutter":180,"shutterSamples":8,"cache":"Caches/Drop.mcache","bake":true,"passes":["depth","normal","motion","object"]},{"edit":"Cut","output":"@renders/review.mov","codec":"prores422HQ","transform":"filmicRec709","width":1920,"height":1080,"fps":24}]}}
```

An HDR movie needs a 10-bit codec:

```json
{"op":"renderJob","job":{"items":[{"sequence":"Drop","output":"@renders/drop-hdr.mov","codec":"hevc10","transform":"pq","width":1920,"height":1080,"fps":24}]}}
```

## Exchange

| Operation | Useful fields |
| --- | --- |
| `exportUSD` | `sequence`, `shot`, `fps`, `cameras` (real camera prims), `skeletons`, `deforming`, `root` (one subtree), `.usda` or `.usdz` |
| `importUSD` | `source`, `name`, `cameras`, `skeletons`, `sequence` (time samples become tracks), `parent`, `convertBinary` (auto-converts `.usdc` via `usdcat` on macOS, default true) |
| `exportModel` | `name`, `path`; a static GLB of the posed entity and its children |
| `exportEdit` | `path` `.edl` or `.otio`, `media` pattern with `{sequence}`, `{shot}`, `{edit}`, `firstFrame` |

Render the shots with the same `handles` and frame pattern the EDL names, and an editor relinks them directly.
