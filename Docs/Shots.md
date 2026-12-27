# Shots, cameras and edits

Cut a sequence into shots, look through camera entities, key camera moves, and assemble shots from several sequences into an edit with dissolves and fades. Edits are saved with the scene. The same edit renders as an EXR or PNG sequence or a movie, and exports as a CMX 3600 EDL or OpenTimelineIO timeline that conforms the per-shot renders in Resolve, Premiere, Nuke Studio or any OTIO tool.

Every command below runs from the repository root after a release build:

```sh
swift build -c release
mm="$PWD/.build/release/meridian-metal"
m="$PWD/.build/release/meridian"
```

Everything here is deterministic. A shot or clip is a function of its sequence and tick, so the same shot renders the same pixels on its own, as part of any edit, and after a resumed render. [FilmOutput.md](FilmOutput.md#repeatability) lists exactly what repeats.

## Orthographic views

Choose **Orthographic** in Studio’s world camera inspector or on a camera entity. **Vertical span** is the frame height in metres, from 0.00001 to 1e9. The width is the height times the output aspect. A height of 6 at 16:9 shows 10⅔ metres horizontally. Objects keep the same scale when you move them closer or farther away. Scroll to zoom, pan to translate, and use Frame to centre a subject and fit the span. Moving along the view axis changes which depths are visible. Near and far still measure metres along that axis.

[Orthographic.jsonl](../Examples/Orthographic.jsonl) places two cubes at different depths and captures a front view. The fly camera command accepts `orthographicHeight` as a patch. Omit it to leave the projection unchanged, or send `{"op":"camera","orthographicHeight":null}` to return to perspective. An independent render `viewpoint` accepts the same height. Omission on a new camera or a camera key gives the original perspective view. A camera rig uses height in place of `fovY`, `focalLength` or `fStop`. Orthographic rays have no perspective lens blur.

Camera keys interpolate the span between two orthographic keys. A change between projections cuts at the destination key. Animate a rig's `camera.orthographicHeight` to zoom during a shot. In Swift, use `viewRay(through:aspect:)` to obtain both the camera-relative origin and the unit direction. For example, a ray through the top right corner of that six-metre gate starts three metres above the central ray.

## Camera entities

Any entity becomes a camera when it carries a `camera` component. Its transform places the camera: the view looks down the entity's local −Z with +Y up, so `yaw`, `pitch` and `roll` match the view's. Roll turns the view about its axis, counter-clockwise as the camera sees it. A camera can be parented, duplicated and animated like any entity. Camera entities are never drawn and never collide.

| Field | Meaning |
| --- | --- |
| `orthographicHeight` | Full vertical span in metres for parallel projection. Omit for perspective. |
| `fovY` | Vertical field of view in radians, 0.01...3.13. Default 1.05. |
| `focalLength` | Focal length in mm, 1...5000. Use instead of `fovY`. |
| `sensorHeightMM` | Vertical gate in mm, 1...70. Default 24 (full frame). |
| `fStop` | Aperture, 0.7...64. Omit for a pinhole camera with everything sharp. |
| `focusDistance` | Focus in metres. Default 5. |
| `focusTarget`, `focusOffset` | Entity to hold in focus, with an offset in metres. Focus is measured along the view axis. |
| `near`, `far` | Clip planes in metres. Default the game camera's. |

```json
{"op":"put","name":"Mane cam","position":[-2.74,20.35,0.92],
 "camera":{"focalLength":50,"fStop":2,"focusTarget":"Copper mane"}}
```

The component is animatable. Property tracks use `camera.fovY`, `camera.focalLength`, `camera.sensorHeightMM`, `camera.fStop` and `camera.focusDistance` on `entity:<id>`. A rig with a focal length keys `focalLength`, not `fovY`. A camera that a shot uses, or that a track animates, keeps its component. An entity that a camera focuses on cannot be removed.

The sequence's own camera keys (`cameras`) and `camera` property tracks work exactly as before. A camera entity is an alternative, not a replacement.

### Camera safe frames and composition guides

When looking through a camera in Studio (or previewing an edit), the viewport draws optional session-only composition overlays configured in the **Frame guides** section of `CameraPanel` or toggled from the Command Palette (`Command-K`). None of these guide toggles are saved in the scene, and all defaults preserve prior Studio behavior (mask enabled at 62% opacity, all inner guides off, lens readout on).

| Guide | Behavior |
| --- | --- |
| `mask` & `passepartoutOpacity` | Darkens outside the output aspect frame (`0...1`, default `0.62`). |
| `actionSafe` | Dashed SMPTE RP 2046-1 inset at `0.93` (93%) of the output frame. |
| `titleSafe` | Dashed SMPTE RP 2046-1 inset at `0.90` (90%) of the output frame. |
| `thirds` | Rule of thirds grid (lines at `1/3` and `2/3` on both axes). |
| `goldenRatio` | Golden ratio phi-grid using `phi = 1.6180339887` (lines at `1 - 1/phi` and `1/phi`). |
| `centerCross` | Center crosshair reticle anchored at the frame midpoint. |
| `diagonal` | Two corner-to-corner diagonals plus four perpendicular reciprocal diagonals inside the frame. |

## Shots

A sequence's `shots` divide its ticks into named shots. Shots are in order and never overlap; ticks outside every shot play as before. A sequence without shots plays exactly as it did before shots existed.

| Field | Meaning |
| --- | --- |
| `name` | Unique within the sequence, at most 160 characters, no `/`. |
| `start`, `end` | First tick and the tick after the last. `end` is at most the sequence duration. |
| `camera` | Camera entity to look through. Omitted: the sequence's camera keys and tracks. |
| `environment` | Environment preset during the shot. Ocean, lights and weather stay the scene's. |
| `exposure` | Display exposure in stops, −24...24. Applies to PNG and movie output, not to scene-linear EXR. |
| `transform` | Display transform for the shot's PNG and movie renders: `filmic`, `filmicRec709`, `pq` or `hlg`. A transform given in the render job wins. |
| `lens` | Lens override. Without `focusDistance` the camera keeps its own focus. |
| `shadowRadius` | Sun shadow half-width in metres, 0.1...1000. |
| `hide`, `show` | Entities hidden or shown for the shot only. Saved entities never change. |

A shot boundary is a cut. The camera switches on the first tick of the next shot. Cloth, garments and hair on entities staged by the sequence are placed fresh, as they are when a sequence starts, so nothing swings in from the last shot. A motion-blur shutter closes at the cut and never averages poses from two shots.

```json
{"op":"shot","sequence":"Last shift","name":"mane",
 "shot":{"name":"mane","start":144,"end":300,"camera":"Mane cam","exposure":0.5}}
```

`shot` sets, replaces or removes (`"shot": null`) one shot and keeps the list sorted. Shots can also be given in full with `cutscene`'s `timeline.shots`.

Sending `cutscene` again replaces the shots, cues and camera keys. A timeline without `tracks` keeps the sequence's tracks and pose stacks, so keys written by `cameraMove`, `generateTrack` or curve edits survive; `"tracks": []` clears them. If a kept key falls outside a shorter timeline, the reply says the tracks were kept and nothing changes.

### Pinned shots and handles

A render of one shot can include handles: extra ticks before and after the shot for an editor to trim into. Handles play through the shot's own camera, lens, look and visibility, as though the shot ran on. `Game.pinShot(_:)` does this for any playback. While a shot is pinned, the camera does not cut to the next shot. A pin changes only the view: the simulation runs as the sequence does, and staged cloth and hair are still placed at each shot boundary. A shot, a clip of an edit and a cache of the sequence therefore hold the same state on every tick.

## Camera moves

To match a surveyed set to a film frame, see [Match a plate](CameraCalibration.md). The same measurements work in Studio, Swift and the solveCamera agent command.

Director keys also accept an optional `roll` in radians. Zero is level. Smooth and linear keys take the short arc across ±π. A cut holds the earlier bank. For a full turn use a bank move, which writes intermediate angles. In Studio, edit the roll on the director key, or use the roll channel of a camera entity. The shot inspector's **Camera trim** applies `cameraOffset` in the moving eye's right, up and back axes in metres, followed by `rollOffset` in radians. This lets two shots share one rig without changing each other's framing.

`cameraMove` bakes a move into ordinary property-track keys between `from` and `to`. The keys replace keys on the same paths in that range and leave the rest alone. Afterwards the move is ordinary animation: retime it, edit a key, or bake it for export.

The move keys the camera entity in `camera`. A parented camera is keyed in its parent's space, so the path is right in the world even while the parent moves; roll is keyed when the parent's motion turns the view. Without one, it keys the camera of the shot at `from`, or the sequence camera (`target: "camera"`). The starting pose comes from playing a copy of the sequence, so moves layer on top of existing animation.

| `kind` | Fields | Writes |
| --- | --- | --- |
| `dolly` | `distance` metres along the view (negative pulls back) | `position` |
| `crane` | `height` metres up, optional `target` to keep framed | `position` (and `yaw`, `pitch` with a target) |
| `rail` | `rail` with three world `[x,y,z]` points in metres for the first handle, second handle and end of a cubic Bézier. Starts at the posed eye. Optional `target` and `offset` | `position` and optional aim |
| `bank` | `degrees` added around the optical axis | `roll` |
| `orbit` | `target`, `degrees` counter-clockwise from above | `position`, `yaw`, `pitch` |
| `lookAt` | `target`, optional `offset`, `damping` seconds | `yaw`, `pitch` |
| `follow` | `target`, optional `offset` (default: keep the current offset), `damping` seconds | `position`, `yaw`, `pitch` |
| `shake` | `amplitude` degrees, `frequency` Hz (default 2), `seed` (default 1) | `yaw`, `pitch` |
| `focusPull` | `target` | `camera.focusDistance` or `lens.focusDistance` |

Moves ease in and out. Linear easing advances the path parameter uniformly. Keys default to four ticks apart. Shake samples every two ticks, or every tick above 7.5 Hz. Its optional `rollAmplitude` adds a third seeded noise channel in degrees. Seed, absolute tick and frequency determine the noise. Keep `step × frequency ≤ 30` at 60 Hz. On a moving joint use step 1 to match the pose at each tick. The keys store parent-local rest-space offsets after undoing that tick's joint motion. Set **Parent** and **Joint** in the inspector and use lock to view or **Camera move**. Start here and End here limit the replaced keys. The active shot's camera component, joint and scale survive the bake.

A focus pull racks in diopters over the first 12 ticks and then holds the plane through the target plus its world offset. For an attached camera, set an f-stop, choose distance focus and clear fixed shot focus overrides. Continuous target focus also supports a world offset. Framing guides include a centred 9:16 extraction inside the delivery frame. `shotReport.optics` gives the posed gate and focal length in millimetres, bank and field of view in radians, focus in metres and clipping planes. Pinhole cameras keep their physical gate without acquiring blur. Parallel cameras report vertical span instead of focal length.

```json
{"op":"cameraMove","sequence":"Last shift","camera":"Mane cam","kind":"rail","rail":[[1,2,4],[3,2,2],[3,1,1]],"from":144,"to":239,"target":"Copper mane","offset":[0,0.25,0]}
{"op":"cameraMove","sequence":"Last shift","camera":"Mane cam","kind":"bank","from":144,"to":239,"degrees":-12}
{"op":"cameraMove","sequence":"Last shift","camera":"Mane cam","kind":"shake","from":144,"to":239,"amplitude":0.4,"rollAmplitude":0.1,"frequency":3,"seed":12}
```

```json
{"op":"cameraMove","sequence":"Last shift","kind":"dolly","camera":"Mane cam","from":144,"to":299,"distance":1.2}
{"op":"cameraMove","sequence":"Last shift","kind":"shake","from":300,"to":479,"amplitude":0.6,"frequency":3,"seed":42}
```

## Framing and checking a shot

`frameShot` places a camera so a group of entities fills a fraction of the frame. It takes the bounding sphere of the entities' geometry, places the camera along `direction` (pointing from the subject toward the camera; default the current direction), aims at the centre and focuses there. `fill` is the sphere's share of the narrower frame axis. With `apply`, it moves a root camera entity, or writes a camera key at `tick` of the sequence. When another entity lies on the line from the camera to the subjects, such as a floor under a camera placed from below, the camera is still placed and the reply's `warnings` names that entity and its distance from the camera.

`shotReport` answers two questions about a frame:

- **What is in frame.** Each entity's draw bounds are clipped to the near plane and projected. `coverage` is the bounds' share of the frame, `x` and `y` place their centre (−1...1, left to right, bottom to top) and `distance` is the nearest point along the view. Bounds are not tested for occlusion: an entity behind a wall is still listed.
- **Is the subject sharp.** A thin-lens model with the camera's gate gives the circle of confusion at the subject's centre, the near and far limits of acceptable focus, and `inFocus`. The acceptable circle defaults to the gate height ÷ 800 (0.03 mm on a 24 mm gate). A pinhole camera is always in focus.

```json
{"op":"shotReport","sequence":"Last shift","shot":"mane","subjects":["Copper mane","Clock"]}
```

The tick defaults to the middle of the shot.

## Edits

An edit has a primary cut and optional independent picture tracks. A clip plays a shot, a sequence range or a registered movie. All source and record points below use 60 Hz ticks.

| Field | Meaning |
| --- | --- |
| `sequence` | Source sequence. |
| `video` | Registered movie key in place of `sequence` and `shot`. Omit `end` to use the remaining footage. |
| `gain` | Linked sound gain, 0 to 4. The default is 1. Use 0 to mute the source while keeping its picture. |
| `shot`, or `start` and `end` | The shot, or the source range. Without either, the whole sequence. |
| `trimStart`, `trimEnd` | Ticks removed from the head and tail. |
| `dissolve` | Cross-dissolve ticks from the previous clip. |
| `fadeIn`, `fadeOut` | Ticks fading up from black and down to black. |
| `speed` | Optional playback speed multiplier in `0.1...16.0` (default `1.0`). Mutually exclusive with `speedCurve`. Record length is `max(1, round(sourceCount / speed))`; dissolve and fade bounds apply to the scaled record length. |
| `speedCurve` | Optional `Curve` over clip-local record ticks defining instantaneous speed in `0.1...16.0`. Mutually exclusive with `speed`. All keys, interior segment samples and dissolve tails must stay finite and within `0.1...16.0`. Integrated deterministically via composite Simpson quadrature into a fixed-resolution lookup table (`EditSpeedRamp`, 1024...4096 segments) so `EditPlayer`, `OutputEdit`, `RenderTimedEdit`, `EditExport`, `AppleEditMovie`, `EditMix` and `EditAudioMixer` resampling agree identically on source time. |
| `grade` | Optional per-clip `CompositeStack` applied before linear-HDR blending during dissolves. |
| `name` | Label for reports and conform files. |

The edit's picture rate defaults to 24. Use an integer `fps` of 24, 25, 30, 50 or 60. For 24000/1001, 30000/1001 or 60000/1001, store both integers, for example `"fps":30000,"fpsDenominator":1001`. Studio's edit menu sets this rate and selecting the edit in the render form copies it. `handles` (ticks) is the default for shot renders and conform exports. Three additional optional edit-level fields are omitted from saved scenes when `nil` or empty:

| Edit field | Meaning |
| --- | --- |
| `grade` | Optional master `CompositeStack` applied once after clip blending and before overlays. Precedence is `job > clip > shot > scene` (a disabled higher grade suppresses lower ones). |
| `overlays` | Up to 128 timed display overlays (`kind`: `text` or `image`) with `start`, `duration`, optional `track` (`0...63`, default `0`; higher tracks draw over lower tracks, ties keep author order), `fadeIn`, `fadeOut`, `opacity` (`0...1`), normalized `position` (`[x, y]` in `0...1`, top-left origin), and `anchor` (`center`, `topLeft`, `topRight`, `bottomLeft`, `bottomRight`). Text overlays take `text` (`1...500` chars, supports `\n`), `fontSize` (`8...256` px at 1080p, scaled with frame height), `color`, `background`, `backgroundOpacity`, and `padding` (`0...64`). Image overlays take a registered `texture` key and `scale` (`0.01...4.0`, fraction of frame height). |
| `audioTracks` | Up to 64 extra audio clips mixed deterministically into the 48 kHz stereo soundtrack with `audio` (registered sound asset key), `start`, optional `trimStart` (seconds), `duration` (record ticks), `fadeIn`, `fadeOut`, `gain` (`0...4`), `gainCurve` (`Curve` over clip-local ticks multiplying `gain`, clamped `0...4`), and `loop`. |

```json
{"op":"edit","name":"Cut A","edit":{"fps":30,"handles":12,"clips":[
  {"sequence":"Current returns","start":0,"end":120,"fadeIn":12},
  {"sequence":"Last shift","shot":"clock","trimStart":30,"dissolve":24},
  {"sequence":"Last shift","shot":"mane"},
  {"sequence":"Last shift","shot":"kiln","trimEnd":60,"fadeOut":24}]}}
```

A dissolve starts at the cut. The incoming clip starts at its in point. The outgoing clip plays on past its out point for the length of the dissolve, as in an editor, so the outgoing sequence must have that much material after the out point. A clip cannot both dissolve and fade in, and a clip that fades out cannot dissolve into the next one. When a shot's tail is longer than the edit's `handles`, the `edit` reply carries `warnings`: renders of the edit play the tail anyway, but `exportEdit` and shot renders need handles that long.

Pictures mix in scene-linear light before tone mapping. Inside a dissolve, the weight of the incoming clip at edit tick *t* is (*t* + ½) ÷ *D*. Fades multiply by the same ramp toward black. Shot exposure applies to each clip before the mix.

### Reusing a cut

In Studio's edit panel, open the stacked rectangles menu and choose **New Parent from This Edit**. Use **Insert Nested Edit** to place another instance after the selected clip. Open the child from the Clip inspector to change its cuts. Parents follow those changes. Renaming a child rewrites the references together. Deleting a referenced child, creating a cycle or shortening a child past an instance's out point fails before the document changes.

An instance uses the child's record clock as its source. For example, a clip with
`"nestedEdit": "Dialogue", "start": 30, "end": 150` plays two seconds from half a second into Dialogue. The end is exclusive. An omitted end follows the child's duration. Drag the edges in Ripple mode, slip the source under the block or use **Split Group at Playhead**. **Flatten** replaces just the selected instance with editable source cuts. Shot cameras remain pinned, and undo restores the group.

The child and parent must share a rate. Use a primary cut of ordinary, normal-speed hard cuts with matching source and record tick counts. Each leaf keeps its clip grade and linked sound. Put independent audio beds, picture lanes, titles and the master grade in the parent. A group belongs on the primary lane and cannot carry a transition, grade or retime. Expansion allows eight nested levels, 8,192 visited clips and switches, and 1,024 resulting picture clips including independent lanes.

**Flatten Group in a Copy** creates a separate named edit and keeps all decisions and unused takes in the original.

### Switching synchronized takes

1. Select a hard-cut take. Choose **Make Multicam with…** from the stacked rectangles menu and pick another sequence, pinned shot or registered movie. Trim the first take to the common duration before grouping. Its in point becomes sync zero.
2. In **Clip**, set each angle's offset from the start of its sequence, shot or movie in 60 Hz ticks. For example, align two claps at take ticks 12 and 18 with offsets 12 and 18. Every angle must cover the synchronized interval. Select a continuous **Audio master** independently of the picture.
3. Scrub the ruler inside the block and press an angle button to cut picture there. Click a decision to seek to it, or remove it to extend the previous take. Picture switches leave the master on one continuous source clock, including across a split with contiguous handles. Flattening stores that sound link on each resulting clip.

The scene stores stable take IDs and source-local switch ticks. The first decision is at zero. Trimming only hides decisions. Playback and frame or movie output expand the same visible intervals. Use a rendered deliverable for a grouped cut or linked master audio. Studio conform export currently requires ordinary clips with their own audio.

### Movies and independent video tracks

In Studio's edit strip, use the film menu to import MOV or MP4 footage. Reopen the menu and choose the movie to start an edit, insert a clip after the selection, or place it at the playhead above the cut. You can also place a copy of a selected shot above the cut. The **Video** inspector moves and trims these clips, sets speed and linked gain, and adjusts lane, opacity, scale and center. The main **Clip** controls and edge tools work on footage as well as shots. Saving, reopening and packaging use the normal scene asset references.

For example, put an original movie at `Video/interview.mov` relative to the project root. The following cut needs at least 180 source ticks (three seconds). The main clip plays two seconds at double speed. The inset starts on record tick 12. Its source audio is muted to avoid doubling the main dialogue.

```json
{"op":"asset","kind":"video","name":"interview","path":"Video/interview.mov"}
{"op":"assetInfo","name":"interview"}
{"op":"edit","name":"Interview","edit":{"fps":30,"clips":[{"video":"interview","start":30,"end":150,"speed":2}],"videoTracks":[{"at":12,"track":1,"opacity":0.9,"position":[0.75,0.25],"scale":0.4,"clip":{"video":"interview","start":120,"end":180,"trimEnd":12,"gain":0,"fadeIn":4,"fadeOut":4}}]}}
{"op":"sampleEdit","name":"Interview","tick":18}
```

`importAsset` with `kind: "video"` copies a workspace file into `@video` in a project. `assetInfo.video` reports the oriented size, length in ticks, nominal frame rate, sound and source color tags. Scene JSON stores the asset key and relative file reference. Older path-only movies still need the file on open. Studio imports also record a SHA-256 fingerprint and timing so the scene can reopen offline.

In the film menu, choose the movie and **Create Preview Proxy**. Studio makes a half-size movie with linked sound, capped at 960 pixels on its long edge, and selects it for viewport playback. **Use Original for Preview** switches back. Both operations support undo. Save the scene to persist the link. The generated movies are disposable local files under `.meridian-proxies` at the asset root. Take this folder and the saved scene to preview offline. A missing or stale preview is labeled in the menu and Studio uses the original when available. If both are offline the edit retains its timing and reports the unresolved source.

**Relink Original…** verifies a matching file by content, preserving existing trims and proxy settings. **Replace Footage…** accepts different bytes only if every existing cut still fits, and clears the old proxy. A changed original blocks playback until you restore or relink it. All final output requires originals, including sound, frame sequences, movies and resumed renders.

Each `videoTracks` entry holds a `clip`, an independent record start `at` and a `track` in 1…63. A lane can start or end anywhere and extend the edit past the primary cut. Uncovered areas are black after the cut ends. Higher lanes draw over lower ones in scene-linear light, with later array entries on top for ties. `position` is normalized [x,y] of the center from the top left, `scale` is relative to frame size and `opacity` is 0…1. Defaults fill the frame. Lane fades reveal lower pictures. Use dissolves on the primary cut. Lanes composite before the edit grade and titles. The sample report numbers the primary clips first, followed by placements in author order. Its pictures list follows draw order. Each weight above the cut is that layer's opacity.

On Apple platforms, AVFoundation selects the first video stream by presentation time and decodes the first audio stream if present. Source ticks count from the start of the video stream. Trims, fades and retiming apply to linked sound, resampled into the same 48 kHz stereo mix as the sequences. Speed changes alter pitch. Picture opacity and sound gain are independent. Frames follow the preferred orientation and fill the edit raster. Simulation-only depth, motion and object mattes are unavailable for movie clips.

The reader requests 16-bit RGB components. AVFoundation converts Y′CbCr using its matrix and range, then Meridian decodes the transfer and converts the source primaries to floating-point linear Rec.709 before filtering and compositing. PQ uses 203 cd/m² reference white, HLG uses 75% signal, and highlights above 1.0 survive grading. Tagged Rec.709 uses BT.1886. Untagged SDR defaults to sRGB. Only ordinary Rec.709 SDR can retry with 8-bit BGRA. Unsupported HDR decoding or an incompatible proxy encoder reports an error.

Use the edit as the source of a PNG/EXR render or movie job to keep the composite. Animatics intentionally hold each clip's middle picture. Use [multitrack OTIO](EditExchange.md) to conform movies and independent picture lanes or a reference EDL for a supplied flattened render. From Swift use `game.editTimeline(name)` or `edit.timeline(game.cutscenes, videos: game.videos)` to resolve media. `EditPlayer.seek(to:)` moves silently. Studio keeps up to six recent simulation checkpoints with mixer and speed-ramp state, spaced two seconds apart and just after clip starts. Cold seeks and evicted ranges may still require replay from the start of an active simulation.

Sound keeps playing across cuts. Each clip runs its own mix, which is warmed for 30 ticks before the clip starts, so reverb and looping emitters are already running at the first frame. Dissolves cross-fade at equal power. A hard cut overlaps the outgoing sound for one tick so the join never clicks. Fades ramp the sound with the picture.

A movie of an edit with `hud` burns in each clip's captions from its own sequence. Inside a dissolve it shows the caption of the clip with more of the picture, so the caption changes at the dissolve's midpoint. A clip faded fully to black shows none.

`sampleEdit` lists the clips on the record timeline (including `speed` when set). With a `tick`, it also lists which source ticks are on screen (including exact fractional `sourceTick` for retimed clips) and in the mix, with their weights and gains, plus active `overlays` and `audioTracks`. With `sequence` in place of `name`, it uses the sequence's shots in order. That is also what renders and exports do for a sequence.

### Worked example: speed ramps, overlay tracks and frame range

```jsonl
{"op":"createProject","path":"EditDemo"}
{"op":"reset","terrain":false,"seed":5}
{"op":"put","name":"prop","mesh":"sphere","position":[0,0.8,-4],"velocity":[1.2,0,0],"color":[0.7,0.7,0.7]}
{"op":"cutscene","name":"reel","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,1.2,2]}],"shots":[{"name":"slow","start":0,"end":40},{"name":"warm","start":40,"end":80}]}}
{"op":"edit","name":"teaser","edit":{"fps":30,"grade":{"transform":"agx","layers":[{"kind":"lens","vignette":0.2}]},"clips":[{"sequence":"reel","shot":"slow","speedCurve":{"keys":[{"tick":0,"value":0.5,"interpolation":"linear"},{"tick":40,"value":2.0,"interpolation":"linear"}]},"grade":{"layers":[{"kind":"cdl","slope":[0.7,0.95,1.4]}]}},{"sequence":"reel","shot":"warm","dissolve":8,"grade":{"layers":[{"kind":"cdl","slope":[1.4,0.98,0.6]}]}}],"overlays":[{"name":"Title","kind":"text","start":6,"duration":60,"track":2,"fadeIn":10,"fadeOut":10,"text":"Stormwatch\nTeaser","fontSize":52,"position":[0.5,0.86],"anchor":"center","background":[0.03,0.05,0.09],"backgroundOpacity":0.7,"padding":14},{"name":"Plate","kind":"text","start":6,"duration":60,"track":0,"text":"BASE","fontSize":32,"position":[0.5,0.86]}]}}
{"op":"sampleEdit","name":"teaser","tick":11}
{"op":"renderJob","job":{"items":[{"edit":"teaser","output":"Renders/teaser.####.png","renderer":"software","width":64,"height":36,"fps":30,"frameRange":[2,4]}]}}
```

### Playing an edit

`EditPlayer` plays an edit on the 60 Hz clock. Each clip runs on its own copy of the base game: its sequence starts at tick zero, its shot is pinned, and the copy steps to the clip's first source tick. The base game is never stepped or changed, so an edit can play beside live gameplay. `picture(_:settings:display:)` returns the mixed frame and `sound()` returns 800 stereo samples at 48 kHz for the current tick; `step()` advances one tick. A clip's copy is prepared when the clip starts. A player can do that work earlier instead: `upcoming` names the next clip, the steps it needs and the ticks until it starts, and `prepareAhead(steps:)` takes up to that many steps on it, so playback through a cut doesn't stall. The result is identical to a clip prepared when it starts.

## Rendering shots and edits

Render-job items take five more fields:

| Field | Meaning |
| --- | --- |
| `shot` | A shot of `sequence`, rendered with its handles. `*` renders every shot of the sequence, or every distinct shot of an `edit`, as separate items. |
| `edit` | Render a stored edit with its transitions. Give `edit` or `sequence`, not both. |
| `handles` | Ticks before and after a shot, 0...216000. Default the edit's, else 0. |
| `animatic` | Render one pose per clip, from the middle of its source, and hold it. The timing, transitions and sound are the edit's. |
| `contactSheet` | Write one PNG tiling a frame from every shot of the sequence, or every clip of the edit. |
| `frameRange` | Optional `[first, last]` inclusive frame numbers (relative to `firstFrame`, default `1`). Works on sequences, shots and edits (both EXR/PNG sequences and edit `.mov`/`.mp4` movies, writing only the requested frames with sample-accurate trimmed 48 kHz audio). For edits, `first <= last` and the range must lie completely inside the edit's total frames. |

`output` can use `{sequence}`, `{shot}` and `{edit}`. A clip with a tick range is named after its sequence. `/`, `\` and `:` in names become `_`. `*` requires `{shot}` in `output`. Shots and edits set their own range, so `startTick` and `ticks` are refused. Whole edits can write [auxiliary passes](FilmOutput.md#edit-passes) on EXR and PNG sequences. Animatics, contact sheets and movies carry beauty only.

An edit takes `subTick`, `shutterSamples` and `shutterCurve` like a sequence: every clip is sampled at exact times between ticks, a dissolve mixes two moving clips at each shutter sample, and the shutter closes at a hard cut and at a cut inside a clip. `cache` then plays each clip from its sequence's cache. Animatics and contact sheets hold whole ticks. See [Simulation cache](SimulationCache.md#motion-blur).

Each shot item reports `shot` and `startTick`, the sequence tick of its first frame including handles. Metal raster, Metal path tracing and both portable renderers all accept shots and edits. Movies of edits need `meridian-metal`; frame sequences and contact sheets also run in-process through the agent's `renderJob`.

The same items are available as flags. `--shot` renders one shot of `--sequence`, or `*` for each. `--edit` renders an edit, and `--animatic` holds one pose per clip:

```sh
"$mm" --scene .meridian/shots/stormwatch-shots.scene.json --sequence "Last shift" --shot '*' \
  --frames '.meridian/shots/renders/{shot}/{shot}.####.exr' --size 1920x1080 --fps 30
"$mm" --scene .meridian/shots/stormwatch-shots.scene.json --edit "Cut A" \
  --movie .meridian/shots/renders/cut-a.mov --codec prores422HQ --transform filmicRec709 --size 1920x1080 --fps 30
"$mm" --scene .meridian/shots/stormwatch-shots.scene.json --edit "Cut A" --animatic \
  --movie .meridian/shots/renders/cut-a-animatic.mp4 --size 960x540 --fps 30
"$mm" --scene .meridian/shots/stormwatch-shots.scene.json --edit "Cut A" --shutter 180 --shutter-samples 8 \
  --cache '.meridian/shots/caches/{sequence}.mcache' --bake-cache \
  --movie .meridian/shots/renders/cut-a-blur.mov --codec prores422HQ --transform filmicRec709 --size 1920x1080 --fps 24
```

## Conforming in an editor

`exportEdit` writes the edit as a `.edl` (CMX 3600) or `.otio` (OpenTimelineIO JSON) file that points at shot renders. `media` is the render's output pattern with `{sequence}`, `{shot}` and `{edit}`. Use the same pattern and handles as the render job. A pattern with `#` describes an image sequence, numbered from `firstFrame` (default 1).

- Source timecode counts frames from the start of each render including handles. Record timecode starts at one hour. At 30000/1001 and 60000/1001 Studio and EDL use drop-frame labels (`01:00:00;00`). The first two or four labels of each minute are skipped except every tenth minute. Other rates use non-drop labels (`01:00:00:00`).
- The EDL uses the `AX` reel with `* FROM CLIP NAME` and `* SOURCE FILE` comments. Dissolves use `D` events and fades dissolve from or to `BL`. Constant speeds use `M2` motion events. The EDL describes picture only.
- OTIO puts the primary cut on V1 and stacks placed pictures above it. The writer uses ExternalReference for movies and ImageSequenceReference for frame patterns. Fades and dissolves use SMPTE dissolve transitions. [Import and relink](EditExchange.md) describes the supported subset and the settings preserved in Meridian metadata.

The scene clock runs at 60 Hz. Studio stores frame `n` at the nearest tick to `n × 60 / fps`, rounding halves away from zero. Compute **absolute boundaries** before subtracting them. Adding a rounded one-frame tick count repeatedly would make the cut drift.

| fps | Ticks for boundaries 0 through 5 | One frame in a duration field |
| --- | --- | --- |
| 24 | 0, 3, 5, 8, 10, 13 | 3 |
| 25 | 0, 2, 5, 7, 10, 12 | 2 |
| 30 | 0, 2, 4, 6, 8, 10 | 2 |
| 60 | 0, 1, 2, 3, 4, 5 | 1 |

At 24 fps, `start: 3, end: 5` selects the second frame. For trims, fades, dissolves and handles, encode the frame count as a duration measured from zero. A one-frame handle before tick 60 starts at tick 58 and the handle after tick 60 ends at 63. Existing tick-based scenes still load. Export reports the first off-grid boundary and a suggested tick, and checks that the media includes the outgoing dissolve tail. Match the shot render and export frame rates.

OTIO places extra sounds on audio tracks with gaps for silence and separate tracks for overlaps. Audio ranges use the 48 kHz mix clock, so a source trim need not be a whole picture frame. File assets link to their resolved file URLs. The available range is the whole file and the clip range is the audible slice. An omitted duration plays to the source end or picture out, whichever comes first. Loops become repeated clips. In-memory sounds have missing media references. Gain, envelopes and fades remain in Meridian metadata. Constant picture speeds use a standard linear time warp with the record duration. Speed ramps carry the authored curve in metadata for readers that understand Meridian.

[FrameConform.jsonl](../Examples/FrameConform.jsonl) exports a four-second edit with one-frame cuts and overlapping bells. The first bell starts at one second and stops at picture out. The second starts at 1.5 seconds and lasts half a second.

## Worked example: three shots and a cut of Stormwatch

[`Examples/stormwatch-shots.jsonl`](../Examples/stormwatch-shots.jsonl) adds a 50 mm camera on the steward's copper mane, frames it, splits *Last shift* into three shots, keys a dolly and a handheld shake, builds a four-clip edit from both Stormwatch sequences, exports the conform files and saves the result:

```sh
mkdir -p .meridian/shots
"$m" run Examples/stormwatch-shots.jsonl
```

| Shot | Ticks | Camera | Overrides |
| --- | --- | --- | --- |
| `clock` | 0...143 | sequence keys | |
| `mane` | 144...299 | `Mane cam`, dolly 1.2 m | +0.5 EV display exposure |
| `kiln` | 300...479 | sequence keys, seeded shake | hides `Signal banner`, f/2.8 |

*Cut A* runs 510 ticks (8.5 s, 255 frames at 30 fps): 2 s of *Current returns* fading up over 6 frames, a 12-frame dissolve into `clock`, then a cut to `mane` at frame 117, a cut to `kiln` at frame 195, and a 12-frame fade to black.

Render every shot with handles, the edit as frames and a movie, an animatic and a contact sheet with one job:

```sh
cat > .meridian/shots/job.json <<'EOF'
{"items":[
 {"scene":"stormwatch-shots.scene.json","sequence":"Last shift","shot":"*","handles":12,
  "output":"renders/{shot}/{shot}.####.exr","width":1920,"height":1080,"fps":30},
 {"scene":"stormwatch-shots.scene.json","edit":"Cut A","output":"renders/cut-a/cut.####.png","width":960,"height":540,"fps":30},
 {"scene":"stormwatch-shots.scene.json","edit":"Cut A","output":"renders/cut-a.mp4","width":960,"height":540,"fps":30},
 {"scene":"stormwatch-shots.scene.json","edit":"Cut A","animatic":true,"output":"renders/cut-a-animatic.mp4","width":960,"height":540,"fps":30},
 {"scene":"stormwatch-shots.scene.json","sequence":"Last shift","contactSheet":true,"output":"renders/sheet.png","width":480,"height":270}
]}
EOF
"$mm" --job .meridian/shots/job.json
```

Paths in a job resolve beside the job file; assets resolve from the working directory. The shot items report `startTick` 0, 132 and 288. `clock` has no handle before tick 0, and `kiln`'s tail handle stops at the sequence's end. The 255-frame edit renders 267 poses: the 12 frames inside the dissolve render both clips. Frame 118 of the edit is pixel-identical to frame 7 of the `mane` render, the same source tick 144. The animatic renders 4 poses.

Then import `.meridian/shots/cut-a.otio` with `renders/{shot}/{shot}.####.exr` media, or relink `cut-a.edl` to the shot renders.

## Agent operations

| Operation | Purpose |
| --- | --- |
| `put` with `camera` | Add, change or remove (`null`) a camera component. |
| `shot` | Set, replace or remove one shot of a sequence. |
| `cameraMove` | Bake a dolly, crane, rail, orbit, bank, look-at, follow, shake or focus pull into tracks. |
| `solveCamera` | [Fit a perspective plate](CameraCalibration.md), inspect errors in pixels and optionally key the shot's camera. |
| `frameShot` | Place a camera so entities fill part of the frame; optionally apply it. |
| `shotReport` | Entities in frame by coverage, and depth of field at subjects. |
| `edit` | Set or remove a named edit. |
| `sampleEdit` | Clips on the record timeline, and what is on screen and in the mix at a tick. |
| `exportEdit` | Write a CMX 3600 EDL or OpenTimelineIO file. |
| `importEdit` | Read a project-relative OTIO timeline into a named edit. |
| `renderJob` | Render shots, edits, animatics and contact sheets with the fields above. |

## API for hosts

A shot panel or exporter works from the core types:

- **Cameras.** `Entity.camera` (`CameraRig`), `Game.cameraIDs`, `Game.cameraView(_:)` for the presented view through a camera, `CameraRig.problem` for validation.
- **Shots.** `Cutscene.shots`, `Cutscene.shotIndex(at:)`, `Cutscene.shot(named:)`, `Game.setShot(_:named:in:)`, `Game.currentShot`, `Game.pinShot(_:)`, `Game.posed(sequence:at:shot:)` for a copy at any tick.
- **Moves and queries.** `Game.applyCameraMove(_:in:)` with `CameraMove`; `Game.framing(_:fill:direction:from:aspect:)`, `Game.visibleEntities(from:aspect:minimum:)`, `Game.focus(on:from:acceptableMM:)` and `Game.bounds(of:scene:)`.
- **Edits.** `Game.edits`, `Game.setEdit(_:named:)`, `Edit.timeline(_:)` → `EditTimeline` with `spans`, `layers(at:)` and `audio(at:)`, and `EditPlayer` for playback. `Edit.shots(of:in:)` builds the edit implied by a sequence.
- **Exports and renders.** `EditExport.events(_:sequences:conform:)` gives every clip on whole frames, with its media path and range, for a USD or OTIO writer. `EditExport.edl` and `EditExport.otio` write the files. `RenderJob.expandingShots(base:live:)` and `RenderSequence.render(_:base:live:renderer:item:progress:)` run shots and edits.

A USD exporter can write one `UsdGeomCamera` per camera entity from `cameraView` at each tick (focal length and gate from `CameraRig`, `fStop` and `focusDistance` from the view's lens), and use `EditExport.events` to place each shot's time range.

## Saved data

Three optional fields were added; every existing scene loads and saves unchanged.

- `entities[].camera`: the camera component.
- `cutscenes.<name>.shots`: the shot list.
- `edits`: named edits.

Loading checks shots, camera components and edits with the same rules as the commands, and refuses a scene that breaks them.

## Limits

- 1024 shots per sequence, 1024 clips per edit, 256 edits per scene, 256 hidden or shown entities per shot. An edit runs at most 5,184,000 ticks (24 hours).
- Sequence camera keys have no roll; only camera entities roll.
- A camera attached to a joint can't be keyed by a move or flown from Studio.
- Visibility is bounding-box coverage without occlusion.
- `meridian-metal` renders edits offline. Studio's edit panel plays an edit's picture and sound in the viewport; the live game window plays sequences and shots but not edits.
- In Studio's `EditPanel`, audio tracks display cached `(min, max)` mono-folded waveform peaks (`EditWaveform.peaks`), interactive `gainCurve` editing (click to add keys, drag to move in a single undo gesture, switch interpolation, or remove keys), a `speedCurve` ramp toggle and curve editor on video clips, and overlay track lanes (`T1`, `T2`, ...) stacked by descending z-order.

## Measured release speeds (Apple silicon)

- `EditSpeedRamp` LUT construction (1024 segments), monotonicity checks across 500...1000 samples, validation and cross-component agreement (`EditTimeline`, `EditPlayer`, `TimedEdit`, `EditExport`): ~2 ms.
- `EditOverlayRenderer` multi-track z-order compositing (4 tracks, 100x100 RGB8/RGBA8/RGB16/HDRFrame): ~2 ms.
- `EditWaveform.peaks` deterministic peak extraction (1000 samples, 50 buckets, looped and unlooped): < 1 ms.
- `EditAudioMixer.resample` + 10 ticks of ramped `EditPlayer.sound()` and software `picture()`: ~15 ms.
- `frameRange` PNG sequence export (full vs ranged 4-frame non-timed and 3-frame timed blend at 24x16 software): ~27 ms total.
- `AppleEditMovie` + `AppleTimedMovie` ranged `.mov` export with sample-accurate trimmed 48 kHz AAC audio (4 short encodes at 32x18): ~536 ms total.
