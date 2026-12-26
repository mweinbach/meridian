# Generated animation

Four agent operations write animation from a description instead of hand keys:

- `generateTrack` evaluates recipes over a tick range and writes property-track keys: waves, noise, springs, bounces, paths, orbits, aiming and camera framing.
- `generateClip` solves a pose clip on a rigged model: walk, jog, run and sneak cycles with planted feet, idles, gestures, secondary overlap and transitions.
- `generateTravel` moves a rigged character along a route, on two legs or four, with every footstep planned and planted: see [Generated travel](GeneratedTravel.md).
- `bakeMotion` runs the simulation in a fork and writes what happened as keys: rigid bodies as transform tracks, a ragdoll as a pose clip.

All four write into the existing tracks and clips. Nothing new is evaluated at run time. Once written, a generated track is the same as one keyed by hand: `trackKey`, `retimeTrack`, `sampleTrack`, `bakeTrack` and the Studio timeline all edit it. A generated clip is an ordinary authored clip: `poseClip`, `editClip`, `mirrorClip` and export all work on it. A scene that never calls them is unchanged and saves byte-identically.

Generation is deterministic. The same call on the same scene writes the same keys: noise is seeded, and nothing reads the clock or iterates an unordered collection. Saves, loads and `Game.fork()` carry the result, because it is only keys.

## Tracks from recipes

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"Ball","mesh":"sphere","position":[0,2,0],"scale":[0.5,0.5,0.5],"color":[0.85,0.2,0.12]}
{"op":"cutscene","name":"Bounce","timeline":{"duration":180,"cameras":[{"tick":0,"position":[0,1.1,7],"target":"Ball","fovY":0.75}]}}
{"op":"generateTrack","sequence":"Bounce","target":"entity:Ball","path":"position","recipe":{"kind":"bounce","from":[0,2.2,0],"floor":0.25,"restitution":0.62,"squash":0.35},"fit":{"tolerance":0.001}}
{"op":"generateTrack","sequence":"Bounce","target":"entity:Ball","path":"scale","recipe":{"kind":"bounce","from":[0,2.2,0],"floor":0.25,"restitution":0.62,"squash":0.35}}
```

The ball falls from 2.2 m, keeps 62 % of its speed at each impact and comes to rest. It stretches in flight and squashes for a few ticks after each contact. On `position`, the squash lowers the centre so the bottom of the ball stays on the floor. On `scale`, the same recipe writes volume-keeping scale and multiplies it into the ball's own 0.5. The reply lists the keys per channel and the largest fitting error. Here the y channel needs about fifty Bézier keys for 181 samples, each within 1 mm.

`generateTrack` writes to a sequence (`sequence`) or a scene loop (`loop`; `duration` creates one). `target` is `entity:<id>`, `light:<index>`, `material:<name>`, `environment` or `camera`, and `path` is any property that `animatable` lists. `from` and `to` bound the range, by default the whole sequence or loop. Keys outside the range stay.

### Layers

`recipes` is a list evaluated in order, given in place of `recipe`, never beside it. Each layer starts from the values below it: the existing track, the sequence camera for `camera.position`, or the property's current value. It then combines its own values with them:

| `blend` | Result | Default for |
| --- | --- | --- |
| `replace` | the recipe's value | everything else |
| `add` | below + recipe | `noise`, `shake`, `handheld` |
| `multiply` | below × recipe | `flicker`, and `bounce` on `scale` |
| `mix` | the recipe's value, weighted | — |

`weight` (0…1, default 1) applies to every blend: `out = below + weight × (blended − below)`. A weighted `replace` therefore pulls every channel toward the recipe's value, including channels the recipe leaves at 0. Use `add` for a layer that should move only one channel. `fresh: true` ignores the existing track's values in the range and starts from the property's resting value.

Values are clamped to the property's range, as playback clamps them. Rotation tracks are fitted on the sphere, so a yaw that wraps past π stays continuous.

### Fitting

`fit` decides how samples become keys:

| Field | Default | Meaning |
| --- | --- | --- |
| `mode` | `bezier` | `bezier`: fewest Bézier keys with free handles; `linear`: fewest linear keys; `tick`: a linear key at every step |
| `tolerance` | 0.001 | Largest error at any sample, in the property's units (radians for rotation) |
| `step` | 1 | Ticks between samples. Fractional steps are allowed. |

Bézier fitting breaks the tangent at a corner, such as a bounce's impact, instead of rounding it off. Per-tick keys are exact at every tick and cost one key per tick per channel. A channel that would need more than 4096 keys is refused. Raise the tolerance or the step.

### Stagger

`targets` with `stagger` repeats the recipes across several targets, each `delay` ticks later than the one before. `variation` (0…1) adds seeded jitter to each target's delay and gain. Noise also takes a different seed per target, so a row of flags does not move in lockstep:

```jsonl
{"op":"shape","name":"Pole","kind":"cylinder","radius":0.035,"height":3,"segments":12}
{"op":"put","name":"Pole0","mesh":"Pole","position":[-1.4,1.5,-3]}
{"op":"put","name":"Flag0","parent":"Pole0","mesh":"cube","position":[0.46,1.18,0],"scale":[0.9,0.56,0.02],"color":[0.8,0.15,0.12]}
{"op":"put","name":"Pole1","mesh":"Pole","position":[0,1.5,-3]}
{"op":"put","name":"Flag1","parent":"Pole1","mesh":"cube","position":[0.46,1.18,0],"scale":[0.9,0.56,0.02],"color":[0.95,0.6,0.1]}
{"op":"put","name":"Pole2","mesh":"Pole","position":[1.4,1.5,-3]}
{"op":"put","name":"Flag2","parent":"Pole2","mesh":"cube","position":[0.46,1.18,0],"scale":[0.9,0.56,0.02],"color":[0.2,0.5,0.25]}
{"op":"generateTrack","sequence":"Bounce","targets":["entity:Pole0","entity:Pole1","entity:Pole2"],"path":"rotation","recipes":[{"kind":"wave","amplitude":[0.55,0,0],"period":1.6},{"kind":"noise","amplitude":[0.15,0,0],"frequency":0.7,"seed":4}],"stagger":{"delay":9,"variation":0.25,"seed":2}}
```

Before its own start, a staggered target holds the value it starts with (dynamics), or runs the earlier part of its cycle (waves and noise).

### Recipes

Lengths are in metres, angles in radians, frequencies in hertz and times in 60 Hz ticks, except where a field says seconds. A value given "per channel" is a number or an array such as `[0, 0.3, 0]`, and a short array repeats its last entry. `start` (default: the range start) is the tick where a recipe's own time begins. `duration` limits recipes that have a natural length.

**Signals**

| Kind | Writes | Fields and defaults |
| --- | --- | --- |
| `wave` | `offset + amplitude × shape(phase)` | `shape` sine, triangle, square, saw or pulse (`duty` 0.5); `amplitude` 1; `offset` 0; `frequency` 1 Hz or `period` in seconds; `phase` in cycles; `amplitudeEnvelope` and `frequencyEnvelope` curves (the phase is integrated, so a changing frequency never jumps) |
| `noise` | smooth seeded gradient noise | `amplitude` 1, `frequency` 1, `octaves` 1 (1…8), `lacunarity` 2, `gain` 0.5, `seed` 1, `correlation` 0 (0…1: share of one signal common to every channel) |
| `shake` | noise added on top | `amplitude` 0.02, `frequency` 1.5, `octaves` 3 |
| `flicker` | noise that only dims, multiplied in | `amplitude` 0.3, `frequency` 8, `octaves` 2, around 1 |
| `handheld` | an operator's sway plus jitter, added | `amplitude` 0.03 m of sway at 0.3 Hz (0.008 rad on `roll`), with jitter of a fifth of it at 2.5 Hz; `frequency` scales both; `seed` |

**Dynamics and derived motion**

| Kind | Writes | Fields and defaults |
| --- | --- | --- |
| `spring` | a damped spring chasing `target` (or `to`, or a `source` track) | `frequency` 2 Hz and `dampingRatio` 0.35, or `stiffness` and `damping` with `mass` 1; `from` and `velocity` at start |
| `bounce` | a ball dropped from `from` on one channel (`channel` 1, y) | `gravity` 9.80665, `restitution` 0.7, `floor` 0, `velocity` up at start; `squash` 0…1 (see above). Impacts are solved exactly, not stepped. |
| `ease` | exponential approach to `to` | `halfLife` 0.25 s, or `rate` per second |
| `tween` | `from` to `to` over `duration` | `easing` smooth (default), linear, easeIn, easeOut, easeInOut, backIn, backOut |
| `follow` | another track, delayed and scaled | `source` {target, path}, `delay` ticks, `scale`, `mirror`, `offset`; `frequency` and `dampingRatio` smooth it like a spring |
| `wheel` | the angle a wheel turns as `source` moves | `radius` 0.35 m, `scale` (−1 reverses). Write it to `pitch` or `rotation` of a wheel parented to the vehicle. |
| `ramp` | the running sum of a rate, such as a propeller's angle | `rate` 2π per second, `rampUp` 1 s, `rampDown` 1 s |

**Placement and aiming**

| Kind | Writes | Fields and defaults |
| --- | --- | --- |
| `path` | position along a Catmull-Rom spline (`spline: linear` for straight segments) through `points`; on `rotation`, `yaw`, `pitch` or `roll` it writes the facing along the path | `speed` m/s, or eased over `duration` with `easing`; `closed`; `ground` puts each sample on the terrain plus `height`; `bank` rolls into turns per radian-per-second of yaw rate, at most `maxBank` 0.6 |
| `orbit` | a circle of `radius` 5 around `center` or an `entity`, `height` above it | `turns` 1 over `duration` (or `rate`), `angle` start; on angles it faces the centre (`face: center`) or along the circle (`face: tangent`) |
| `turntable` | a steady turn on the spot | `turns`, `rate`, `angle` |
| `lookAt` | angles (or a camera `aim` point) that face an `entity` or point `at` | `height`, `lag` seconds |

**Camera**

| Kind | Writes | Fields and defaults |
| --- | --- | --- |
| `frame` on `camera` `position` | `distance` 4 behind the subject's heading, `side` 0 to its right, `elevation` 0.6 above; or a fixed `center` offset | `entity`, `height` 1, `lead` seconds of look-ahead, `lag` seconds of trailing |
| `frame` on `camera` `aim` | the point that puts the subject at `screen` [u, v], 0…1 from the top left (default [0.5, 0.45]; thirds are 0.333 and 0.667) | reads the camera's own position track, so generate position first; `fovY` defaults to the sequence's |
| `focus` on `camera` `lens.focusDistance` | the distance to each of `subjects` [{entity, tick}] in turn | each subject takes over at its tick over `duration` 20 ticks |

The camera's `roll` (radians about the view axis, positive turns the picture clockwise) is a channel like any other. It is saved only when it is not 0, and scenes without it play as before. A `tween` on `roll` makes a dutch angle. A `handheld` layer on `roll` adds an operator's wobble. A `path` recipe written to `roll` with `bank` leans the camera into its turns.

`cameraMove` keys the classic moves (dolly, crane, orbit, follow, shake, focus pull). Use it for those, and use the recipes above to keep a moving subject framed, to rack focus between subjects, or to layer a hand-held feel over any move. A dolly or push-in is a `tween` on `camera.position`. A whip pan is a `tween` on `camera.aim` with `easing: easeInOut` over a few ticks.

```jsonl
{"op":"generateTrack","sequence":"Bounce","target":"camera","path":"position","recipes":[{"kind":"frame","entity":"Ball","distance":5,"side":2,"elevation":0.4,"lag":0.3},{"kind":"handheld","amplitude":0.03,"seed":7}]}
{"op":"generateTrack","sequence":"Bounce","target":"camera","path":"aim","recipe":{"kind":"frame","entity":"Ball","height":0,"screen":[0.5,0.55]}}
```

## Clips from recipes

```jsonl
{"op":"asset","name":"courier","kind":"model","path":"Examples/Models/Courier.gltf"}
{"op":"generateClip","model":"courier","name":"Walk","recipe":{"kind":"walk","speed":1.3}}
```

The reply reports what the clip does as it plays back through the model:

| Field | Meaning |
| --- | --- |
| `rootSpeed` | Metres per second to move the character at, for an in-place cycle |
| `footSlide` | Largest drift of a planted foot in the world, in metres, with the character moving at `rootSpeed`. Under 3 mm on the example rigs. |
| `loopSeam` | Largest joint rotation difference between the first and last frame, in radians |
| `kneeBackwards` | Leg-frames where a knee bends against the facing |
| `limitViolations` | Joint-frames outside the model's joint limits |
| `continueAt` | For a transition, the destination clip's tick to play on from |
| `roles` | The joint found for each role |

Joints are found by their usual names: Mixamo (`mixamorig:LeftUpLeg`), Blender (`thigh.L`), Biped and plain English. `joints` maps any role to a joint name: `hips`, `spine`, `chest`, `upperChest`, `neck`, `head`, and `leftThigh`, `leftShin`, `leftFoot`, `leftToe`, `leftShoulder`, `leftArm`, `leftForearm`, `leftHand` with their `right` twins. Hips are required. `forward` is the model-space facing, by default taken from the toes or +Z.

**Locomotion: `walk`, `jog`, `run`, `sneak`.** The cycle is solved on the rig each tick. The planted foot moves back at exactly the travel speed. The swinging foot follows a lifted Hermite arc. Each leg is solved with two-bone reach toward a forward pole, and the foot rolls from heel to toe. The hips bounce, sway, twist and drop to keep the legs within reach. The spine leans and counter-twists, the head stays level, and the arms lower from a T-pose, swing against the legs and bend at the elbow. Lengths scale with the rig's leg length.

| Field | walk | jog | run | sneak |
| --- | --- | --- | --- | --- |
| `cadence` (steps/min) | 112 | 150 | 168 | 80 |
| `strideLength` (leg lengths) | 0.75 | 1.0 | 1.35 | 0.5 |
| `stance` (share planted) | 0.62 | 0.42 | 0.36 | 0.7 |
| `armSwing` (rad) | 0.3 | 0.5 | 0.8 | 0.12 |
| `elbowBend` (rad) | 0.25 | 1.3 | 1.5 | 1.0 |
| `lean` (rad) | 0.04 | 0.1 | 0.2 | 0.3 |
| `crouch` (leg lengths) | 0.03 | 0.05 | 0.06 | 0.16 |

`speed` sets the stride from the cadence, or the cadence when `strideLength` is given. `stepHeight`, `hipSway`, `bounce`, `hipTwist`, `heelRoll` and `toeRoll` tune the rest. `mood` adjusts the set: `tired` slows and slumps, `proud` lifts and lengthens, `happy` bounces, `sad` drags and drops the head. The cycle is `7200 / cadence` ticks and loops exactly. In place (the default), move the entity at `rootSpeed`. With `rootMotion: true` the hips travel and the clip gets accumulating root motion.

**Idle.** Breathing in the chest (`breathing` 0.035 rad), a slow weight shift between the feet (`weightShift` 0.04 leg lengths), a seeded look-around (`lookAround` 0.45 rad, `seed`), planted feet, lowered arms and blinks on any morph target named like "blink". The default length is 480 ticks, and it loops.

**Gestures: `wave`, `point`, `reach`, `nod`, `shakeHead`, `look`, `sit`, `stand`.** One-shot clips that ease in over the first quarter and out over the last, with the feet planted. `side` is left or right (default right). `at` is a model-space point for point, reach and look. `count` sets the repeats and `amount` the size. `sit` and `stand` move the hips down and back by `amount` (default 0.42 leg lengths) over 90 ticks.

**Secondary overlap.** `kind: secondary` with `clip` and `chain` (joint names from root to tip, such as a tail or an arm) plays the source clip and lets each bone of the chain trail its parent on a spring: `frequency` 2.5 Hz, `dampingRatio` 0.4, `gravity` 0, `drag` 0.3. Two warm-up cycles run first, and the third is recorded and blended at the seam, so the result still loops.

**Four legs: `trot`, `pace`, `canter`, `gallop`.** On a four-legged rig these make looping cycles from the planner that `generateTravel` uses: walk phases 0, ½, ¼, ¾ for hind left, hind right, front left, front right; a trot in diagonal pairs; a pace in lateral pairs; a canter; and a gallop with a moment of suspension. The canter and gallop flex the spine, and the head and tail counter the body's motion. `walk` with `legs: quadruped` (or `auto`, when forelegs reach the ground) makes a four-legged walk. The legs are found as in [Generated travel](GeneratedTravel.md#the-recipe). Each cycle is a whole number of ticks and loops exactly, and `speed`, `cadence`, `stepHeight`, `lean`, `mood` and `rootMotion` work as for two legs. The gallop gathers and extends with two moments of suspension, the canter rocks fore and aft, and the trot keeps a level back with a small bounce. `jog`, `run` and `sneak` are refused on four legs.

**Six legs: `tripod`, `ripple`, `wave`.** On a six-legged rig (see [Generated travel](GeneratedTravel.md#the-recipe) for how its legs are named) these make looping cycles in the three insect gaits: a tripod with three feet down, a ripple with four, a wave with five. `wave` makes the hexapod gait with `legs: hexapod`, or with `auto` on a rig with six legs; otherwise it is the hand gesture. `walk` on six legs is refused with the gaits that fit, and so are the two- and four-legged gaits.

**Transition.** `kind: transition` with `clip`, `to` and `duration` blends from the source at `fromTick` to the destination. The landing tick is the one whose feet best match, or `toTick`. `continueAt` says where to carry on in the destination.

`tolerance` is a pose tolerance for key reduction (rotation 0.002 rad, translation 0.5 mm by default; any field may be given alone).

The walk above moves along a sequence by a tween at its `rootSpeed`. 1.3 m/s over 240 ticks is 5.2 m:

```jsonl
{"op":"put","name":"Courier","mesh":"courier","position":[3,0,-2],"animation":"Walk"}
{"op":"cutscene","name":"Stroll","timeline":{"duration":240,"cameras":[{"tick":0,"position":[7,1.2,0],"target":"Courier","fovY":0.7}]}}
{"op":"generateTrack","sequence":"Stroll","target":"entity:Courier","path":"position","recipe":{"kind":"tween","from":[3,0,-2],"to":[3,0,3.2],"easing":"linear"}}
```

## Simulation to keys

```jsonl
{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[30,1,30],"hidden":true}
{"op":"put","name":"Crate","mesh":"cube","body":"dynamic","mass":2,"position":[-3,3,0],"yaw":0.4,"pitch":0.3,"scale":[0.4,0.4,0.4]}
{"op":"put","name":"Faller","mesh":"courier","position":[0,0,0]}
{"op":"ragdoll","entity":"Faller","preset":"humanoid","mass":60,"weight":1,"mode":"limp"}
{"op":"step","ticks":1}
{"op":"impulse","name":"Faller.mixamorig:Spine1","impulse":[0,0,-30]}
{"op":"cutscene","name":"Fall","timeline":{"duration":150,"cameras":[{"tick":0,"position":[4.2,1.3,-0.6],"target":"Faller","fovY":0.75}]}}
{"op":"bakeMotion","sequence":"Fall","ticks":150,"bodies":["Crate"]}
{"op":"bakeMotion","sequence":"Fall","ticks":150,"ragdoll":"Faller","clip":"Fall"}
```

`bakeMotion` forks the game and steps the fork `ticks` times from its current state, recording every tick. The game itself does not move. Afterwards:

- Each rigid body in `bodies` gets `position` and `rotation` tracks in the sequence (or `loop`), starting at sequence tick `at` (default 0). By default `bodies` is every dynamic body that is not a ragdoll bone, or none when `ragdoll` is given. The tracks are fitted with `fit`: Bézier within 1 mm by default, or `mode: tick` for a key on every tick.
- A `ragdoll` becomes a pose clip on its actor's skeleton (`clip`, default `<actor>.baked`, not looping), reduced with `tolerance`. If the actor itself moved while following the root bone, it also gets `position` and `rotation` tracks.
- With `release: true` (the default), the baked bodies stop simulating. The engine clears their `body` and `solid` so the keys replay the recorded motion without collision response. A released ragdoll is removed and its clip is keyed on the actor at `at` in the sequence.
- With `release: false`, a rigid take keeps its bodies, fixtures and joints. The generated [physics.kinematic](AnimationCurves.md#keyframed-colliders) track drives the take from `at` through `at + ticks`, then hands its last pose and velocity to live physics. The bodies can push other objects throughout. A new loop defaults to one extra tick for the handoff. A ragdoll stays in the scene and only its clip is stored.

The sequence grows to hold the take. A body held by a body joint can be baked when every dynamic body the joint holds is baked with it. On release, those joints are removed, and the reply lists them in `removedJoints`. A joint to a body that is not baked is refused. Rotation keys stay continuous across a body's turns: a body spinning several times gets keys that keep counting rather than jump by 2π, so the keys slerp the way it actually turned. Cloth, rope and soft bodies are recorded with `bakeCache` ([Simulation cache](SimulationCache.md)), which stores every tick of the whole simulation for playback, rather than as keys.

In the tests, the baked crate matches the live simulation to 1 mm and 0.005 rad. The replayed ragdoll's joints match the simulated ones to within 2 cm at the tolerances above.

## Presets

`Examples/Animation` holds nineteen scripts. Each builds its own rig from commands: a plain mannequin with Mixamo joint names, a hound, a dog body made with `generateForm` and bound with heat weights, or a beetle made the same way. So each runs from any directory with any `--workspace`. Each writes a few frames to `Animation-<name>-<tick>.png` in the workspace. Routes add top views, `Animation-<name>-top-<tick>.png`, with red markers on the route points:

| Preset | Shows |
| --- | --- |
| `WalkCycle.jsonl` | A walk cycle on the mannequin, moved at its root speed, with a side tracking camera built from `frame` |
| `RunCycle.jsonl` | The same for a run at 3.6 m/s |
| `Idle.jsonl` | An idle with breathing, weight shift and look-around |
| `FlagRow.jsonl` | Six flags swinging on a staggered wave with noise |
| `BouncingBall.jsonl` | A bounce with squash and stretch, travelling on an eased tween |
| `VehiclePath.jsonl` | A cart on a closed path with banking, wheels turned by `wheel`, and a chase camera |
| `RagdollFall.jsonl` | A pushed ragdoll baked to a clip and replayed without simulation |
| `HandheldFollow.jsonl` | A walker on a curved path, followed by a framed camera with a hand-held layer |
| `TravelCurveStop.jsonl` | `generateTravel` along a curve that slows and stops, side view and top view |
| `TravelStairsRamp.jsonl` | Up four stairs onto a landing and down a 10° ramp |
| `TravelWalkRunWalk.jsonl` | A speed table taking a walk through a jog into a run and back |
| `HoundFigureEight.jsonl` | A hound trotting a figure of eight, with top views |
| `HoundGallop.jsonl` | A hound speeding up through trot and canter to an 8 m/s gallop and back |
| `TravelNavigateHandheld.jsonl` | `to` finding a way around crates and a wall, with a hand-held follow camera that rolls |
| `HoundGaits.jsonl` | The generated dog at a 2.2 m/s trot, a 3.4 m/s canter and a 6 m/s gallop, one sequence each |
| `HoundWalkGallopWalk.jsonl` | The dog walking, building through trot and canter to a 7 m/s gallop, and easing back to a walk |
| `BeetleGaits.jsonl` | A six-legged beetle in a wave, a ripple and a tripod, one sequence each |
| `BeetleCurve.jsonl` | The beetle on a winding route, speeding from wave through ripple to tripod and back |
| `BeetleRamp.jsonl` | The beetle climbing a ramp onto a ledge in a ripple |

```sh
swift run meridian run Examples/Animation/HoundGallop.jsonl --workspace /tmp/presets
```

## Limits

- A locomotion clip is one gait at one speed, on flat ground. For routes, turns, stairs, slopes and speed changes use `generateTravel`, which has its own [limits](GeneratedTravel.md#limits). Foot planting is measured, not enforced at run time.
- `generateClip` cycles need two, four or six recognisable legs. Other rigs can still use `secondary`, `transition` and the head gestures.
- `bakeMotion` records rigid bodies and ragdolls. Deformables, liquids and fracture pieces belong in `bakeCache`.
- Recipes sample at `fit.step` and cannot add detail between samples. A bounce's impact falls on a sample only if the step allows it.
