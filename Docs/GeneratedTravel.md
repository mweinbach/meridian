# Generated travel

`generateTravel` moves a rigged character along a route as keys. It works in three passes. First it plans every footstep: where each foot lands, when it lifts and when it lands. Then it solves the body over those footsteps tick by tick. Finally it bakes the result into the sequence: the entity's `position` and `rotation` tracks, and a pose clip keyed on the entity at the take's start. Nothing new runs at play time. The take is ordinary tracks and an ordinary clip, so the Studio timeline shows and scrubs it, and `trackKey`, `editClip` and the other editing commands work on it. Saves, loads and `Game.fork()` carry it, and the same call on the same scene writes the same keys.

It walks, jogs and runs a two-legged rig; walks, trots, paces, canters and gallops a four-legged one; and walks a six-legged one in a wave, ripple or tripod gait. Feet land on the terrain and on static colliders: stairs, ramps and crates. The gait changes with speed. Corners round off at a limited turn rate, and a route that starts behind the character begins with a turn on the spot. See [Generated animation](GeneratedAnimation.md) for the other generators.

## Three examples

**A curved walk that stops.** The walker starts from rest, follows a Catmull-Rom curve through the points, slows at the end and settles into a stand with both feet down:

```jsonl
{"op":"reset","terrain":false}
{"op":"asset","name":"courier","kind":"model","path":"Examples/Models/Courier.gltf"}
{"op":"put","name":"Walker","mesh":"courier","position":[0,0,0]}
{"op":"cutscene","name":"Walk","timeline":{"duration":60,"cameras":[{"tick":0,"position":[6,1.6,2],"target":"Walker","fovY":0.7}]}}
{"op":"generateTravel","entity":"Walker","sequence":"Walk","recipe":{"points":[[0,0,0],[0,0,3],[2,0,5],[4,0,5]],"speed":1.3}}
```

The reply reports 7.74 m in 474 ticks and 16 footsteps. Each foot slides under 1 mm while planted, and no sole goes more than 0.3 mm into the ground. The sequence grows to hold the take.

**Up stairs.** Feet land on treads, never on an edge. A foot that skips a tread lifts high enough to clear its nosing, and the hips rise with the climb:

```jsonl
{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[40,1,40],"hidden":true}
{"op":"put","name":"Step1","mesh":"cube","solid":true,"position":[0,0.085,8.25],"scale":[1.2,0.17,1.8]}
{"op":"put","name":"Step2","mesh":"cube","solid":true,"position":[0,0.17,8.55],"scale":[1.2,0.34,1.8]}
{"op":"put","name":"Step3","mesh":"cube","solid":true,"position":[0,0.255,8.85],"scale":[1.2,0.51,1.8]}
{"op":"put","name":"Climber","mesh":"courier","position":[0,0,6]}
{"op":"cutscene","name":"Climb","timeline":{"duration":60,"cameras":[{"tick":0,"position":[4,1.4,8],"target":"Climber","fovY":0.7}]}}
{"op":"generateTravel","entity":"Climber","sequence":"Climb","recipe":{"points":[[0,0,6],[0,0.51,9.3]]}}
```

Each footstep names the collider it stands on in `support`: `Floor`, then `Step1` and `Step3`. The last footsteps stand 0.51 m up, on the top tread.

**Around a crate at a run.** `to` finds a way with the engine's navigation. The speed table ramps from a walk to 4 m/s and back down. The gait follows the speed: walk, jog, run, then jog and walk. The runner also slows for the corner around the crate instead of cutting inside it:

```jsonl
{"op":"put","name":"Crate","mesh":"cube","solid":true,"position":[-8,0.5,3],"scale":[2.4,1,1]}
{"op":"put","name":"Runner","mesh":"courier","position":[-8,0,0]}
{"op":"cutscene","name":"Dash","timeline":{"duration":60,"cameras":[{"tick":0,"position":[-3,1.4,4],"target":"Runner","fovY":0.7}]}}
{"op":"generateTravel","entity":"Runner","sequence":"Dash","recipe":{"to":[-8,0,14],"speeds":[[0,1.3],[3,4],[11,4],[14,1.3]]}}
```

The `Examples/Animation` presets that start with `Travel`, `Hound` and `Beetle` show more: a quadruped trotting a figure of eight, a trot, canter and gallop, a walk that builds to a gallop and back, a ramp, a hand-held camera following a route around obstacles, and a beetle in all three six-legged gaits, on a winding route and climbing a ramp onto a ledge.

## The command

| Field | Default | Meaning |
| --- | --- | --- |
| `entity` | required | A skinned entity. Its model needs a rig with recognisable legs. |
| `sequence` | required | The cutscene to write into. It grows to hold the take. |
| `at` | 0 | Sequence tick where the take starts |
| `clip` | `<entity>.travel` | Name of the pose clip |
| `tolerance` | rotation 0.0005 rad, translation 0.2 mm | Key reduction for the clip |
| `fit` | `bezier` within 0.2 mm | Key fitting for the root tracks, as in `generateTrack` |
| `recipe` | required | Route, speed, gait and style, below |

The take replaces the entity's position and rotation keys between `at` and its end, and replaces its clip keys in that range. Keys outside the range stay.

## The recipe

Lengths are metres, angles radians, speeds metres per second, times 60 Hz ticks. Every field is optional except the route, which is `points` or `to`. Defaults scale with the rig's leg length: a quadruped's speeds and rates scale as the square root of the leg length over 0.5 m, and a biped's thresholds as the square root of the leg length over 0.9 m.

**Route and facing**

| Field | Default | Meaning |
| --- | --- | --- |
| `points` | — | World points to pass through. The entity's position comes first when it is not already the first point. Up to 4096. |
| `spline` | `catmullRom` | Through the points, or `linear` |
| `to` | — | A goal reached by `findPath` around static colliders from the entity's position. Use it or `points`, not both. |
| `facing` | `path` | `path` faces the travel direction; `target` faces `lookAt` (a point) or `lookAtEntity`; `fixed` holds `yaw` |
| `yaw` | the entity's yaw | The yaw `facing: fixed` holds |
| `facingOffset` | 0 | Added to the travel direction: π walks backward, π/2 or −π/2 strafes |
| `turnRate` | 2.6 (quadruped 2.2) rad/s | Largest turn rate. Corners round off, the root brakes ahead of a bend to the speed whose turning circle fits it, and a route behind the character starts with a turn on the spot. |

**Speed and gait**

| Field | Default | Meaning |
| --- | --- | --- |
| `speed` | the first gait's natural speed | Cruise speed, 0.05…30 |
| `speeds` | — | `[[distance along the route, speed], …]` with increasing distances. Speeds between entries are interpolated linearly. Overrides `speed`. |
| `acceleration`, `deceleration` | 1.6 and 2 m/s² (quadruped 2.5 and 3) | How fast the root speeds up from rest and brakes to stop |
| `startFromRest`, `stopAtEnd` | true, true | Start at zero speed. Brake to the end, take settling steps and stand. |
| `gait` | `auto` | `auto` changes gait with speed: walk, jog, run on two legs; walk, trot, canter, gallop on four; wave, ripple, tripod on six. Or one of `walk`, `jog`, `run`, `sneak` (two legs), `walk`, `trot`, `pace`, `canter`, `gallop` (four) or `wave`, `ripple`, `tripod` (six) held throughout. A gait for another number of legs is refused and the reply says which gaits fit. |
| `jogAbove`, `runAbove` | 1.9 and 2.9 m/s | Biped speeds where the gait changes |
| `trotAbove`, `canterAbove`, `gallopAbove` | 1.78, 2.7, 3.98 m/s | Quadruped speeds where the gait changes |
| `rippleAbove`, `tripodAbove` | 0.33 and 0.72 m/s × √(leg length / 0.5 m) | Hexapod speeds where the gait changes. They must increase. |
| `legs` | `auto` | `auto` uses six legs when it finds three pairs, otherwise four when it finds forelegs, otherwise two; `biped`, `quadruped` or `hexapod` forces it. A forced count the rig does not have is refused. |

Across a gait change the cadence, duty, step height, bounce, lean and leg phases blend continuously, so no foot skips a step or slides. Uphill the speed drops, to 55 % at most. Downhill it drops to 70 % at most. Steps shorten with it.

**Body and style**

| Field | Default | Meaning |
| --- | --- | --- |
| `joints` | found by name | Role to joint name: the biped roles of `generateClip`, plus `hindLeftThigh`, `hindLeftShin`, `hindLeftFoot`, `hindLeftToe`, `midLeftThigh` …, `frontLeftThigh` … with their `Right` twins |
| `bend` | from the rest pose | Model-space direction a left knee points away from the hip–ankle line, mirrored for the right. Set it for sprawled legs whose rest pose is straight. |
| `forward` | from the toes, or +Z | Model-space facing |
| `mood` | `neutral` | `tired`, `proud`, `happy` or `sad`. On two legs as in `generateClip`. On four and six, tired and sad are slower, lower-headed, shorter-stepped and crouched, with the tail down; proud carries the head and tail high with higher steps; happy is quicker, bouncier, with the tail up. |
| `stepHeight` | per gait | Metres the swinging foot lifts at least. It lifts higher where the ground between footprints needs it, up to 0.7 leg lengths. |
| `lean` | per gait | Forward lean, radians |
| `bank` | 1 | Lean into turns and accelerations, 0…4 |
| `spineFlex` | 0.12 canter, 0.22 gallop | Quadruped spine flexion and extension, radians |
| `ground` | true | Feet find the terrain and static colliders. With false, they stay at the route's height. |
| `variation`, `seed` | 0, 1 | Seeded per-step variation, 0…1, in placement, lift and timing |
| `limp` | — | Per leg, 0…1. A limping leg is planted for up to 30 % less of the cycle. |
| `load` | 0 | Weight carried in the arms, 0…1: bent arms, more crouch, quicker and shorter steps |
| `settle` | 24 | Ticks to stand after the last step |
| `footsteps` | — | A plan to use instead of planning one (below) |
| `stepSound` | — | A sound asset to cue at every footfall in the sequence, played from the entity |

Six-legged rigs are found by name. Explicit `hind…`, `mid…` and `front…` joints come first. Otherwise joint names are read as words, split at separators and capitals: a pair word (`hind` or `rear`, `mid` or `middle`, `front` or `fore`), a segment word (`thigh` or `femur`, `shin` or `tibia`, `foot` or `tarsus`, `toe` or `claw`) and a side (`L`, `left`, `R`, `right`). So `midThigh.L`, `rear_femur_right` and `FrontTarsusL` are all found. A role two joints claim is left unmapped. The hips are the first named joint above all legs, such as `thorax`.

A sprawled leg's knee points up and out. The bend plane is taken from the rest pose, or from `bend`, so the solver keeps each knee bending the way it rests. Two- and four-legged rigs keep their old bend planes unless their rest knees sit far out of the body's sagittal plane.

The three hexapod gaits:

| Gait | Duty | Legs down | Pattern |
| --- | --- | --- | --- |
| `wave` | 5/6 | 5 | One leg at a time, back to front on each side, the sides half a cycle apart |
| `ripple` | 2/3 | 4 | A wave on each side, the sides offset so two legs swing at once on opposite sides |
| `tripod` | 0.55 | 3 | Front and hind on one side with the middle on the other, alternating |

At least three feet stay down at every tick, through blends, starts, stops, limps and varied steps: the planner holds a lift until three other feet are standing. The hexapod body stays low and level, rolls and yaws a little toward the feet carrying it, bounces little and does not flex.

Four-legged rigs are found by name. Explicit `hind…` and `front…` joints come first. Otherwise arms whose hands rest below 35 % of the hips' height become forelegs. Joints named like `tail` swing against the body, the head counters the body's pitch, and the spine flexes in a canter and gallop.

## The footstep plan

The reply's `footsteps` lists every footfall in time order:

| Field | Meaning |
| --- | --- |
| `leg` | Index into `legs`: `left`, `right`, or `hindLeft`, `hindRight`, `frontLeft`, `frontRight` |
| `foot` | That leg's name |
| `lift`, `land` | Ticks from the take's start where the foot leaves its previous place and is planted here. A leg's first footstep is where it stands at the start, with `lift` equal to `land`. |
| `position` | The ground point under the ankle (two legs) or paw (four), world metres |
| `yaw` | The foot's facing, in the entity's yaw convention |
| `normal` | The ground's normal under a tilted foot on a ramp, limited to 0.45 rad from up; absent on level ground |
| `support` | The collider it stands on, absent on terrain or open ground |

To edit a take, copy `footsteps` from a reply, change positions, yaws or timings, and send them back in `recipe.footsteps` with the same route. The body is solved again over the edited plan. Footsteps are checked: each leg needs its starting footstep, and a foot cannot lift before it lands. Footstep sounds can be placed from the `land` ticks, or by `stepSound`.

## What the reply measures

The take is played back through the stored keys and measured against the real ground:

| Field | Meaning |
| --- | --- |
| `footSlide` | Per leg, the largest drift of a foot while planted flat, metres |
| `penetration` | The deepest any sole point went into the ground at any tick, swinging or planted, metres |
| `float` | The most a planted sole floated above the ground, metres |
| `kneeBackwards` | Leg-frames where a knee or elbow bends against its leg's usual direction |
| `legKneeBackwards`, `legPenetration`, `legFloat` | Four and six legs: the same per leg, in `legs` order |
| `fewestPlanted` | Four and six legs: the fewest feet down at any tick from the first lift to the last landing |
| `limitViolations` | Joint-frames outside the model's joint limits |
| `distance`, `seconds`, `duration` | Ground distance the root covered, and the take's length in seconds and ticks |
| `gaits` | Each gait change: `tick`, `gait` and the speed there. A gait held under a quarter second, the speed wavering at a threshold inside the blend, is not listed. |
| `end`, `endYaw` | Where the entity stands at the end |
| `legs`, `roles`, `joints`, `keys`, `tracks` | The legs and joints found, the clip's joint and key counts, and the root tracks written |

In the tests on the Courier rig, on a hound and on a beetle built from commands, planted feet slide under 1 mm on flat ground, stairs, ramps and curves. No sole goes 1 mm into the ground, and no knee bends backward.

## Four- and six-legged cycles

`generateClip` also makes looping four- and six-legged cycles from the same planner: `kind` `trot`, `pace`, `canter` or `gallop`, or `walk` with `legs: quadruped`; and `tripod`, `ripple`, or `wave` with `legs: hexapod` (or `auto` on a six-legged rig, where `wave` would otherwise be the hand gesture). Each loops exactly over a whole number of ticks. The reply reports `footSlide`, `loopSeam` and `kneeBackwards` like the two-legged cycles, and `rootSpeed` for moving it in place. `rootMotion: true` carries the hips forward instead.

## Limits

- Two, four and six legs. Other counts, and six-legged rigs that are not three left–right pairs, are not supported.
- The plan avoids obstacles only through `to`, which routes around static colliders, and through each swing's clearance over the ground between footprints. A body or arm can still brush an obstacle beside the route. Moving bodies are not seen.
- Ramps tilt the foot by up to 0.45 rad. On anything steeper the foot stays level, standing on the highest point under it.
- Stepping up or down is solved by reach. A rise much over half a leg length stretches the leg, and `penetration` or `float` in the reply will show it.
- Quadruped strides are capped so a paw stays within reach of its hip. A very fast gallop on a short-legged rig quickens its cadence instead of lengthening its stride.
- Arm swing and elbows are two-legged only. A hexapod's feet stay flat through the swing; no claw curls.
- Six legs need a rest pose whose knees bend clearly, or `bend`. The beetle's knees stay near body height in all three gaits.
- The measurements come from playback. Nothing enforces planting at play time, and nothing simulates balance.
