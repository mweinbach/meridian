# Animation curves and property tracks

A property track animates one property of an entity, a scene light, the environment or the sequence camera. The track has one F-curve per channel, so a position track has three curves. A track can live in two places:

- **Sequence tracks** live in `Cutscene.tracks` and play on the sequence clock.
- **Scene loops** live in `Game.animations` and repeat on the world clock outside any sequence.

Tracks only change what is presented. Physics, `worldEntity`, the gameplay clock and `fork()` never see them.

## A rising beacon

Paste these commands into `.build/release/meridian serve`. You can also send them over MCP, using each `op` as the tool name.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"Buoy","mesh":"sphere","position":[0,0,0],"light":{"position":[0,0.5,0],"color":[1,0.6,0.2],"intensity":0,"radius":6}}
{"op":"cutscene","name":"Rise","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,1.5,6]}],"tracks":[{"target":"entity:Buoy","path":"position","channels":[{"keys":[{"tick":0,"value":0}]},{"keys":[{"tick":0,"value":0,"interpolation":"linear","easing":"easeInOut"},{"tick":90,"value":2}]},{"keys":[{"tick":0,"value":0}]}]}]}}
{"op":"sampleTrack","sequence":"Rise","target":"entity:Buoy","path":"position","from":0,"to":90,"step":30}
{"op":"trackKey","sequence":"Rise","target":"entity:Buoy","path":"position","tick":45}
{"op":"sampleTrack","sequence":"Rise","target":"entity:Buoy","path":"position","from":0,"to":90,"step":30}
{"op":"sceneLoop","name":"Beacon","loop":{"duration":60,"tracks":[{"target":"entity:Buoy","path":"light.intensity","channels":[{"keys":[{"tick":0,"value":0,"interpolation":"constant"},{"tick":30,"value":40,"interpolation":"constant"}]}]}]}}
{"op":"director","action":"play","name":"Rise"}
{"op":"director","action":"seek","tick":60}
{"op":"presented","name":"Buoy"}
{"op":"world","name":"Buoy"}
{"op":"step","ticks":40}
{"op":"presented","name":"Buoy"}
```

In the release CLI, the eased rise sampled `y` at 0, 0.4635496326054972, 1.5364503673945022 and 2 for ticks 0, 30, 60 and 90.

`trackKey` without a value inserts a key at tick 45 without changing the curve's shape:

- It turns the `easeInOut` preset into equivalent free handles.
- It splits the segment by de Casteljau subdivision.
- It freezes the neighbouring handles.
- The new key holds `y` = 1.

The resampled values differ from the first set only in the last bit.

After `seek` to tick 60:

- `presented` reports `y` = 1.5364503673945027.
- `world` still reports `y` = 0.

Forty world ticks later, the sequence has passed its last key, so `y` is 2. The Beacon loop sits at local tick 40, so the light intensity is 40.

## Curves

A curve is a JSON object with `keys`, and optionally `before` and `after`. Times are 60 Hz ticks and may be fractional; keys must increase strictly in time.

| Key field | Meaning |
| --- | --- |
| `tick`, `value` | Required. |
| `interpolation` | Shape of the outgoing segment: `constant`, `linear` or `bezier` (the default). |
| `easing` | A preset timing on a `linear` segment: `smooth`, `easeIn`, `easeOut`, `easeInOut`, `backIn`, `backOut`. |
| `handleMode` | `autoClamped` (the default), `auto`, `aligned`, `free` or `vector`. |
| `inHandle`, `outHandle` | `[ticks, value]` offsets from the key, used by `aligned` and `free`. `inHandle` ticks must be ≤ 0, and `outHandle` ticks ≥ 0. |

Easing presets are CSS cubic Béziers. `smooth` is (⅓, 0, ⅔, 1), which is exactly smoothstep. The two `back` presets overshoot.

Handle modes:

- **auto**: Catmull-Rom style. The slope is the difference between the neighbouring values divided by their time gap. Each handle is a third of its segment long.
- **autoClamped**: like auto, but the slope is flat at local extremes and is limited so the handles never pass a neighbour's value. Curves with this mode do not overshoot.
- **vector**: points each handle straight at the neighbouring key.
- **aligned**: keeps the two handles collinear. The out handle sets the direction, and the in handle keeps its own length.
- **free**: uses the stored handles as given.

The first and last keys use a flat slope, except under linear extrapolation, which uses the straight line to the neighbouring key. Under `cycle` and `cycleOffset`, the neighbours wrap around the seam.

Extrapolation (`before`, `after`):

| Mode | Outside the keys |
| --- | --- |
| `hold` (default) | the end value |
| `linear` | continues the end slope |
| `cycle` | repeats the span between the first and last keys |
| `cycleOffset` | repeats, adding the end-to-end change each cycle |
| `pingPong` | repeats, reversing every other cycle |

The repeated span runs from the first key to the last key. To cycle 0 → 40 → 0, author the return key too.

**Bézier timing.** A segment's handles are clamped so that no handle is longer, in ticks, than the segment. That keeps the curve a function of time. Time is solved by bracketed Newton iteration on the normalised control points:

- at most 64 steps;
- tolerance 1e-14;
- only `+ − × ÷`, `sqrt` and `floor`.

The result is bit-identical on every platform. `CurveTests` pins four bit patterns.

Limits:

- 4096 keys per curve;
- ticks within ±1e9;
- values within ±1e15;
- 1024 tracks per sequence or loop;
- 256 loops per scene.

## Properties

`animatable` lists every path for a target with its kind, range and current value. Applied values are clamped to the range.

| Target | Paths |
| --- | --- |
| `entity:<id>` | `position`, `rotation`, `yaw`, `pitch`, `roll`, `scale`, `color`, `emission`, `emissionStrength`, `metallic`, `roughness`, `alphaCutoff`, `hidden`, `audio.gain`, `audio.pitch`, `light.position`, `light.color`, `light.intensity`, `light.radius`, `light.cone.direction`, `light.cone.inner`, `light.cone.outer`, `light.cone.scattering` |
| `light:<index>` | the entity light paths without `light.` |
| `environment` | `sunDirection`, `sunColor`, `fogDensity`, `weather.wind`, `weather.rain`, `weather.wetness`, `indirect`, `shadowRadius`, `effects.saturation`, `effects.vignette`, `effects.occlusion`, `effects.sunAngle`, `skyLight.intensity`, `skyLight.rotation`, `skyLight.tint`, `skyLight.background` |
| `camera` | `position`, `yaw`, `pitch`, `fovY`, `orthographicHeight`, `aim`, `lens.fStop`, `lens.focusDistance`, `lens.sensorHeightMM`, `lens.shadowRadius` |
| `material:<name>` | `color`, `emission`, `emissionStrength`, `metallic`, `roughness` of a library material, for every user at once |

Kinds and channel counts:

- `scalar` and `angle` (radians, no wrapping) take 1 channel.
- `vector` and `color` take 3.
- `toggle` takes 1 constant curve of 0 and 1 values.
- `rotation` takes 3 channels of yaw, pitch and roll, in the entity's Euler convention.

Rotation channels must share key ticks, interpolation, easing and extrapolation. Rotation is then interpolated on the sphere:

- `linear` keys use shortest-arc slerp, with easing.
- `bezier` keys use squad.
- `constant` keys hold.

At a key, rotation returns the authored angles exactly.

`light.*`:

- An entity `light.*` track needs an entity that has a light.
- A `light:<index>` track addresses `environment.lights` by index.
- `lens.*` tracks add an f/64 pinhole-equivalent lens when the shot has none. An `fStop` track adds the lens at that stop.

A track list rejects:

- a path that appears twice;
- overlapping paths on the same target (`rotation` with `yaw`, `pitch` or `roll`; camera `aim` with `yaw` or `pitch`);
- transform tracks (`position`, `rotation`, `yaw`, `pitch`, `roll`, `scale`) on an entity that carries a collider, or on any ancestor of one. Animate a visual child instead.

## Evaluation order

Entities are layered in this order:

1. avatar pose
2. scene loops, by name
3. sequence actor keys
4. sequence tracks, in list order

The environment is layered in this order:

1. day cycle
2. scene loops
3. sequence sky keys
4. sequence tracks

Library materials are layered in this order, and every user resolves against the result:

1. the stored library value
2. scene loops, by name
3. sequence tracks

Material tracks change only what is drawn, never the library, the save or gameplay.

The sequence camera evaluates its camera keys, then its camera tracks. `aim` is applied last and sets the yaw and pitch.

Scene loops:

- evaluate at `(worldTick − offset) mod duration`;
- run whenever the scene presents, including during sequences;
- cannot hold camera tracks.

## References

- Renaming an entity in Studio (`Game.renameLoopTargets` and `Cutscene.renamingActor`) rewrites `entity:<id>` targets.
- Removing an entity that any track or loop references fails.
- `Cutscene.removingLight(_:)` drops tracks for a deleted scene light and shifts the indices above it.
- Sequences validate light indices against the environment when they are set.
- A `material:<name>` track must name a library material, not a preset. Renaming the material (`Game.renameVisualMaterial`) rewrites its tracks in every sequence and loop. Deleting it removes them, and a loop left with no tracks is removed.

## Converting keys

`convertTrack` replaces the keys of a sequence with tracks.

With `actor`, the actor's keys become tracks:

- a `position` track;
- a `yaw` track, or a `rotation` track if any key pitches or rolls;
- a `hidden` toggle track.

Cut keys become `constant`, linear keys become `linear`, and smooth keys become `linear` + `smooth`. Unwrapped angles keep each turn's direction.

With `camera: true`, the camera keys become tracks:

- Free, lensless keys convert exactly.
- Anchored, targeted or lensed shots are sampled on a fork every `step` ticks. The default keeps 4096 keys or fewer.
- The camera keys are reduced to one plain key.
- Keys that mix lens and pinhole are rejected, and so is a shot that already has camera tracks.

## Agent operations

| Op | Purpose |
| --- | --- |
| `animatable` | List a target's paths, kinds, ranges and current values. |
| `track` | Set, replace or remove (`channels: null`) one track in a `sequence` or `loop`. |
| `trackKey` | Without a value, insert a key with the shape preserved. With a value (a number, or one per channel), set a key and create the track if needed. With `delete: true`, remove the key, and the track with its last key. |
| `sampleTrack` | Evaluate a track at a `tick`, or `from`/`to`/`step` (at most 100000 samples). |
| `retimeTrack` | Offset and scale the keys in `from...to` about `pivot`, with their handles. Rejected if keys would cross. |
| `bakeTrack` | Replace the track with linear keys every `step` ticks, for export. |
| `sceneLoop` | Set or remove (`null`) a named loop: `duration`, optional `offset`, `tracks`. |
| `convertTrack` | Convert a sequence's `actor` keys or `camera` keys into tracks. |

Track ops take exactly one of `sequence` or `loop`. When `track` or `trackKey` creates a new loop, give its `duration`. Unknown fields in nested tracks, curves and keys are rejected, inside `cutscene` timelines too.

## Swift API

The Studio curve editor and the exporters use these types and members.

- **`Curve`**: `value(at:)`, `handles(at:)` (resolved and clamped), `insertKey(at:)`, `setKey(_:)`, `removeKeys(in:)`, `retime(_:offset:scale:pivot:)`, `freezeHandles(at:)`, `convertEasingToHandles(at:)`, `baked(from:through:step:)`, `sampled(from:through:step:)`, `problem`.
- **`CurveKey`**: `shape` and `mode` give the effective interpolation and handle mode.
- **`PropertyTrack`**: `sample(at:)`, `insertKey(at:)`, `baked(from:through:step:)`, `span`, `property`, `validate(…)`.
- **`AnimationRegistry`**: `properties(for:)` and `property(_:on:)`.
- **`Game`**: `setLoop(_:named:)`, `animations`, `renameLoopTargets(_:to:)`, `animatableValues(of:)`, `convertActorKeys(in:actor:)`, `convertCameraKeys(in:step:)`.

A USD exporter can bake any track with `baked(from:through:step:)`. Scalar Bézier curves can also map their resolved `handles(at:)` straight to USD spline tangents.

## Determinism and formats

Scalar curves are pure functions of time that use only basic arithmetic. Rotation tracks use libm trigonometry through the internal `TrackRotation` quaternion. That type converts through the engine's `Basis`, so it can be replaced by the physics quaternion without changing any saved data.

Both saved additions are optional, and scenes without them load unchanged:

- `Cutscene.tracks`;
- the snapshot's top-level `animations`.
