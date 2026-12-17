# Recipe fields

Read this when you write a `generateTrack`, `generateClip` or `generateTravel` call, a pose clip or a constraint, and need a field the main skill does not show. Times are 60 Hz ticks unless a field says seconds. A value given per channel is a number or an array, and a short array repeats its last entry.

## Curve keys

| Field | Values |
| --- | --- |
| `tick`, `value` | Required. Ticks may be fractional and must increase. |
| `interpolation` | `bezier` (default), `linear`, `constant`: the shape of the segment after the key |
| `easing` | On a `linear` key: `smooth`, `easeIn`, `easeOut`, `easeInOut`, `backIn`, `backOut` |
| `handleMode` | `autoClamped` (default, never overshoots), `auto`, `aligned`, `free`, `vector` |
| `inHandle`, `outHandle` | `[ticks, value]` offsets for `aligned` and `free` |

A curve is `{"keys":[...],"before":"hold","after":"cycle"}`. Extrapolation is `hold`, `linear`, `cycle`, `cycleOffset` or `pingPong`. A cycle repeats from the first key to the last, so key the return value too.

```json
{"op":"track","sequence":"Yard","target":"entity:Pivot","path":"yaw","channels":[{"keys":[{"tick":0,"value":-0.2},{"tick":30,"value":0.2},{"tick":60,"value":-0.2}],"after":"cycle"}]}
```

## generateTrack recipes

Every recipe takes `kind`, and optionally `blend` (`replace`, `add`, `multiply`, `mix`), `weight` (0 to 1) and `start`. Layer several with `recipes`.

| `kind` | Main fields (defaults) |
| --- | --- |
| `wave` | `amplitude` 1, `offset` 0, `period` seconds or `frequency` Hz, `phase` cycles, `shape` sine, triangle, square, saw or pulse |
| `noise` | `amplitude` 1, `frequency` 1, `octaves` 1, `seed` 1, `correlation` 0 |
| `shake`, `handheld` | Added on top: `amplitude` (0.02, and 0.03 m for handheld), `frequency`, `seed` |
| `flicker` | Multiplies down: `amplitude` 0.3, `frequency` 8 |
| `spring` | Chases `to` or `target`: `frequency` 2, `dampingRatio` 0.35, `from`, `velocity` |
| `bounce` | `from`, `floor` 0, `restitution` 0.7, `squash` 0 to 1. Write it to `position` and to `scale`. |
| `ease`, `tween` | `ease`: `to`, `halfLife` 0.25 s. `tween`: `from`, `to`, `duration`, `easing` (default `smooth`) |
| `follow` | Another track: `source` {`target`, `path`}, `delay`, `scale`, `offset` |
| `path` | `points`, `speed` m/s or `duration`, `closed`, `spline` (`catmullRom` or `linear`), `bank`. On `rotation` or `yaw` it writes the facing. |
| `orbit`, `turntable` | `orbit`: `center` or `entity`, `radius` 5, `height`, `turns` 1. `turntable`: `turns` or `rate` |
| `lookAt` | `entity` or `at`, `height`, `lag` seconds |
| `wheel`, `ramp` | `wheel`: `source` track and `radius`. `ramp`: `rate` rad/s with `rampUp` and `rampDown` |
| `frame` (camera) | On `position`: `entity`, `distance` 4, `side` 0, `elevation` 0.6, `lag`. On `aim`: `entity`, `height`, `screen` [u, v] |
| `focus` (camera) | On `lens.focusDistance`: `subjects` [{`entity`, `tick`}] |

`fit` controls how samples become keys: `{"mode":"bezier","tolerance":0.001,"step":1}`. Use `mode: tick` for one key per tick. `targets` with `stagger` (`delay`, `variation`, `seed`) repeats one recipe across several entities with an offset.

```json
{"op":"generateTrack","sequence":"Yard","targets":["entity:Pivot","entity:Hinge"],"path":"roll","recipe":{"kind":"wave","amplitude":0.2,"period":2},"stagger":{"delay":9,"variation":0.25,"seed":2}}
{"op":"generateTrack","sequence":"Yard","target":"entity:Lantern","path":"position","recipe":{"kind":"path","points":[[0,-0.42,0],[0.2,-0.3,0],[0,-0.42,0]],"duration":60}}
```

## generateClip recipes

| `kind` | Fields |
| --- | --- |
| `walk`, `jog`, `run`, `sneak` | `speed`, `cadence` steps/min, `strideLength` leg lengths, `stance`, `stepHeight`, `armSwing`, `elbowBend`, `lean`, `crouch`, `mood`, `rootMotion` |
| `idle` | `breathing` 0.035 rad, `weightShift`, `lookAround` 0.45 rad, `seed` |
| `wave`, `point`, `reach`, `nod`, `shakeHead`, `look`, `sit`, `stand` | `side` left or right, `at` model-space point, `count`, `amount` |
| `trot`, `pace`, `canter`, `gallop` | Four legs. `walk` with `legs: quadruped` too. |
| `tripod`, `ripple`, `wave` with `legs: hexapod` | Six legs |
| `secondary` | `clip` and `chain` (joint names root to tip), `frequency` 2.5, `dampingRatio` 0.4 |
| `transition` | `clip`, `to`, `duration`, optional `fromTick` and `toTick` |

`joints` maps roles to joint names when the names are not recognised: `hips`, `spine`, `chest`, `neck`, `head`, `leftThigh`, `leftShin`, `leftFoot`, `leftToe`, `leftArm`, `leftForearm`, `leftHand` and the `right` twins.

```json
{"op":"generateClip","model":"walker","name":"Idle","recipe":{"kind":"idle","breathing":0.04,"lookAround":0.5,"seed":5}}
{"op":"generateClip","model":"walker","name":"WalkToIdle","recipe":{"kind":"transition","clip":"Walk","to":"Idle","duration":20}}
```

## generateTravel recipe

| Field | Meaning |
| --- | --- |
| `points` or `to` | The route. `to` paths around static colliders. |
| `speed`, `speeds` | Cruise speed, or `[[distance, speed], ...]` along the route |
| `gait` | `auto` (by speed), or one gait held throughout |
| `facing`, `facingOffset`, `lookAt`, `lookAtEntity` | `path`, `target` or `fixed`; π walks backward, ±π/2 strafes |
| `turnRate`, `acceleration`, `deceleration`, `startFromRest`, `stopAtEnd`, `settle` | Motion limits and the start and stop |
| `stepHeight`, `lean`, `bank`, `mood`, `load`, `limp`, `variation`, `seed` | Style |
| `stepSound` | An audio asset cued at every footfall |
| `footsteps` | An edited copy of the reply's footstep plan, sent back to re-solve the body |

```json
{"op":"generateTravel","entity":"Hiker","sequence":"Route","at":0,"recipe":{"points":[[6,0,0],[6,0,6]],"speeds":[[0,1.3],[2,3.5],[5,1.3]],"mood":"proud"}}
```

## Pose stacks

A stack is `{"layers":[...],"joints":[...],"constraints":[...]}`.

- A layer plays a clip: `clip`, `blend` (`override` or `additive`), `start`, `speed`, `loop`, `weight` (a curve) and `mask` (`include`, `exclude` subtree roots).
- Constraints: `chain` (`root`, `joint`, `target`, `pole`, `limits`, `iterations`), `aim` (`joint`, `target`, `axis`, `up`), `copyTransform` (`joint` or none, `target`) and `limitRotation`. Each takes an `influence` curve.
- A target is `{"entity":"Lamp"}`, `{"entity":"Fig","joint":"hand.R"}`, `{"joint":"chest"}` (the actor's own), `{"camera":true}` or `{"offset":[x,y,z]}` alone for a world point. `offset` is metres along the target's axes.

```json
{"op":"poseStack","entity":"Fig","stack":{"layers":[{"clip":"Hello","blend":"override","mask":{"include":["upperarm.R"]}}],"constraints":[{"kind":"aim","joint":"head","target":{"camera":true}}]}}
{"op":"poseStack","entity":"Lamp","stack":{"constraints":[{"kind":"copyTransform","target":{"entity":"Fig","joint":"hand.R"}}]}}
```
