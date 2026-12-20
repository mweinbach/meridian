---
name: meridian-physics
description: Rigid bodies, mass, colliders, physical materials, hinges, sliders, motors, gears, breakable joints, ragdolls, cloth, rope, soft bodies with compliance, pair collision, plasticity and tearing, Voronoi cell fracture, force fields, volumetric smoke, fire and local fog, raycasts, water, floating and buoyancy, impact sound, sleeping, in Meridian. Use when the user wants something to fall, collide, bounce, roll, hang, swing, drape, tear, shatter, blow in wind, smoke, burn, float or make a contact sound, or asks why a body sinks, jitters, explodes or will not settle.
---

# Meridian physics

The world steps at a fixed 60 Hz with 4 rigid substeps. Everything below is an operation; read the `meridian` skill first for projects, `put`, `step` and the render loop. Look up an operation's fields before its first use.

## Which operation for which job

| Job | Operation |
| --- | --- |
| Fixed collider (floor, wall, post) | `put` with `"solid":true` (always a box) |
| Moving body | `put` with `body` `dynamic`, `kinematic` or `trigger`, plus `mass`, `friction`, `restitution`, `collider` |
| Round or convex shape | `collider`: `sphere`, `capsule`, `cylinder`, `hull`, `decomposed`, or `mesh` (kinematic only) |
| Real material: density, stiffness, bounce, rolling | `physicalMaterial`, bound with `put.physicalMaterial`; `solidFraction` derives mass |
| Push, throw, kick | `impulse` (N·s, optional world `point`), or `put.velocity` / `angularVelocity` |
| Hinge, slider, ball, weld, wheel, motor, limit, spring | `bodyJoint` with `kind`; change it later without `kind` |
| Rod, rope or spring between two points | `constraint` with a `distanceJoint` `link` |
| Gear, belt, rack, pulley | `coupling` between two `bodyJoint` axes |
| Ragdoll on a skinned actor | `ragdoll` with `preset:"humanoid"`; see [references/ragdolls.md](references/ragdolls.md) |
| Cloth of any mesh, rope, jelly (plus compliance, plasticity, tearing, pair and face collision) | `clothBody`, `rope`, `softBody`; pins with `deformablePins` |
| Breakable wall | `put.fracture` on a solid box, then `damage` or `impact` |
| Voronoi cell fracture of any closed mesh (or impact trigger) | `fractureMesh`, `fractureEntity`, `setCellFracture`, `clearCellFracture` |
| Wind, point, vortex, turbulence and drag force fields | `setForceField`, `clearForceField`, `sampleForceField` |
| Deterministic instanced particles (billboard, stretched, mesh, bursts, ramps, force fields) | `setParticleSystem`, `clearParticleSystem`, `burstParticles`, `particleReport` |
| Volumetric smoke, fire and static local fog (shadows, `dragStrength`, cache, OpenVDB `.vdb`) | `setSmokeVolume`, `clearSmokeVolume`, `setSmokeEmitter`, `clearSmokeEmitter`, `smokeReport`, `smokeSample`, `exportSmokeVDB` |
| Line of sight, ground probe, sweep | `castRay`, `castShape`, `overlapShape` |
| Water and floating | `put.basin` or `put.liquid`, and `displacement` or `buoyancy` on the body; see [references/water.md](references/water.md) |
| Impact sound | `physics.usesRecordedAudio:false`, then `sound` with `simulate` and `solo` |
| World settings | `physics` (gravity, substeps, iterations) |
| Measure | `bodyReport`, `jointReport`, `deformableReport`, `physicsIslands`, `inspect`, `assert` |

Full guides: `meridian docs Colliders`, `meridian docs Joints`, `meridian docs Ragdolls`, `meridian docs Deformables`, `meridian docs DestructionAndFields`, `meridian docs Particles`, `meridian docs Volumes`, `meridian docs CompoundBodies`, `meridian docs Islands`, `meridian docs Basins`, `meridian docs Liquids`, `meridian docs ContactAcoustics`, `meridian docs WorldPhysics`.

## Rules that decide whether it works

- A body sits at half its height: a box of `scale` 0.6 rests at y = 0.3. A sphere collider's diameter is the smallest `scale` component.
- The built-in `sphere` mesh has radius 1 at scale 1. It shrinks to fit a sphere collider. A new body put on the `sphere` mesh gets `"collider":"sphere"` unless you name another; with `"collider":"box"` the ball is drawn twice the size of its box.
- Only `cube` and `sphere` are built-in meshes. Make a cylinder, capsule or plane with `shape` first.
- A dynamic body must be at the root. Attach solid children to it to make one compound body; they move with it and never hit each other.
- `mass` is 0.001 to 1e6 kg (default 1). Keep touching bodies within about 1:100 of each other.
- Sleeping is automatic: a still island sleeps after 24 quiet ticks. `/sleepingBodyCount` counts sleeping bodies.
- `step` takes 1 to 3600 ticks. `render`, `sound`, `bodyReport` and `basinSample` with `ticks` advance a private copy and leave the live clock alone.

## Bodies, colliders and materials

A crate, a rubber ball and a log drop onto a floor and fall asleep.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"Floor","position":[0,-0.25,0],"scale":[12,0.5,12],"solid":true,"color":[0.35,0.36,0.38],"roughness":0.8}
{"op":"physicalMaterial","name":"Bouncy","base":"rubber","restitution":0.8}
{"op":"put","name":"Crate","position":[-1.4,2,0],"yaw":0.3,"scale":[0.6,0.6,0.6],"body":"dynamic","mass":20,"color":[0.6,0.35,0.15]}
{"op":"put","name":"Ball","mesh":"sphere","collider":"sphere","position":[0,3,0],"scale":[0.5,0.5,0.5],"body":"dynamic","physicalMaterial":"Bouncy","solidFraction":1,"color":[0.8,0.2,0.1]}
{"op":"shape","name":"LogMesh","kind":"cylinder","radius":0.5,"height":1}
{"op":"put","name":"Log","mesh":"LogMesh","collider":"cylinder","position":[1.4,1,0],"roll":1.5708,"scale":[0.4,1.6,0.4],"body":"dynamic","mass":30,"color":[0.45,0.3,0.18]}
{"op":"step","ticks":360}
{"op":"assert","path":"/entities/Crate/position/1","min":0.29,"max":0.31}
{"op":"assert","path":"/entities/Ball/position/1","min":0.24,"max":0.26}
{"op":"assert","path":"/entities/Log/position/1","min":0.19,"max":0.21}
{"op":"assert","path":"/sleepingBodyCount","equals":3}
{"op":"bodyReport","name":"Ball"}
{"op":"render","width":640,"height":360,"png":"@renders/physics-bodies.png","viewpoint":{"position":[0,1.3,3.4],"lookAt":[0,0.3,0],"fovY":0.8}}
```

`solidFraction:1` with a material sets mass from density times collider volume: rubber's 1120 kg/m³ makes this 0.5 m ball 73 kg, and the binding replaces the body's friction and restitution. `bodyReport` returns mass, velocity, energy, `sleeping` and, for round bodies, the rolling and spin resistance in force. The log's mesh and collider both run along local Y, and `roll` lays it on its side.

## Joints, motors and gears

`anchor` and `axis` are world space and read once. The frame X axis is the hinge pin, the slider rail and the axle. Omit `b` to join a body to the world.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"Floor","position":[0,-0.25,0],"scale":[16,0.5,16],"solid":true,"color":[0.35,0.36,0.38]}
{"op":"put","name":"Post","solid":true,"position":[0,1.1,0],"scale":[0.1,2.2,0.1]}
{"op":"put","name":"Door","body":"dynamic","mass":12,"position":[0.5,1.1,0],"scale":[0.9,2,0.05],"color":[0.55,0.4,0.25]}
{"op":"bodyJoint","name":"Hinge","kind":"hinge","a":"Door","b":"Post","anchor":[0.05,1.1,0],"axis":[0,1,0],"angular":{"twist":{"limit":{"lower":0,"upper":1.6},"friction":0.4}}}
{"op":"bodyJoint","name":"Latch","kind":"ball","a":"Door","anchor":[0.95,1.1,0],"breakForce":1500}
{"op":"impulse","name":"Door","impulse":[0,0,-3],"point":[0.9,1.1,0]}
{"op":"step","ticks":30}
{"op":"assert","path":"/jointStates/Hinge/axes/3/value","min":-0.01,"max":0.01}
{"op":"impulse","name":"Door","impulse":[0,0,-12],"point":[0.9,1.1,0]}
{"op":"step","ticks":150}
{"op":"assert","path":"/bodyJoints/Latch","exists":false}
{"op":"assert","path":"/jointStates/Hinge/axes/3/value","min":1.55,"max":1.61}
{"op":"put","name":"Ram","body":"dynamic","mass":5,"position":[4,0.1,0],"scale":[1,0.2,1]}
{"op":"bodyJoint","name":"Lift","kind":"slider","a":"Ram","anchor":[4,0.1,0],"axis":[0,1,0],"linear":{"x":{"limit":{"lower":0,"upper":1.5},"motor":{"velocity":0.5,"maxForce":600}}}}
{"op":"put","name":"Pinion","body":"dynamic","mass":1,"position":[-3,1,0],"scale":[0.4,0.4,0.1]}
{"op":"put","name":"Wheel","body":"dynamic","mass":9,"position":[-3.8,1,0.2],"scale":[1.2,1.2,0.1]}
{"op":"bodyJoint","name":"PinionAxle","kind":"hinge","a":"Pinion","anchor":[-3,1,0],"axis":[0,0,1],"angular":{"twist":{"motor":{"velocity":6,"maxForce":20}}}}
{"op":"bodyJoint","name":"WheelAxle","kind":"hinge","a":"Wheel","anchor":[-3.8,1,0.2],"axis":[0,0,1]}
{"op":"coupling","name":"Teeth","a":"PinionAxle","b":"WheelAxle","ratio":3}
{"op":"step","ticks":120}
{"op":"assert","path":"/jointStates/Lift/axes/0/value","min":0.95,"max":1.05}
{"op":"assert","path":"/jointStates/WheelAxle/axes/3/rate","min":-2.05,"max":-1.95}
{"op":"jointReport","name":"Lift"}
```

The 3 N·s shove is held by the latch. The 12 N·s shove needs about 2700 N, so the latch breaks, disappears from `/bodyJoints`, and the door swings to its 1.6 rad stop. The slider rises 1 m in 2 s. A gear holds `rateA + ratio·rateB = 0`, so the wheel turns at -2 rad/s. Change a motor or spring every tick without a jolt by sending `bodyJoint` with only `name` and the axis fields. `jointReport` gives each axis's `value`, `rate`, `stop` and `load`, plus `force`, `torque` and `strain` toward breaking.

## Rope, cloth and soft bodies

A deformable entity needs a single mesh and no body or `solid`. Pin particles with `box` in world space, `vertices`, or `to` another entity; `attach` makes the pull go both ways.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"Floor","position":[0,-0.25,0],"scale":[20,0.5,20],"solid":true,"color":[0.35,0.36,0.38]}
{"op":"put","name":"Beam","solid":true,"position":[-3,3.1,0],"scale":[1,0.2,0.2],"color":[0.3,0.3,0.32]}
{"op":"put","name":"Weight","body":"dynamic","mass":5,"position":[-3,0.8,0],"scale":[0.4,0.4,0.4],"color":[0.6,0.4,0.2]}
{"op":"rope","name":"Line","points":[[-3,3,0],[-3,1,0]],"segments":20,"radius":0.02,"pinStart":true,"endTo":"Weight","endAttach":true}
{"op":"put","name":"RailA","solid":true,"position":[1,1.5,0],"scale":[0.1,0.1,2.4],"color":[0.3,0.3,0.32]}
{"op":"put","name":"RailB","solid":true,"position":[3,1.5,0],"scale":[0.1,0.1,2.4],"color":[0.3,0.3,0.32]}
{"op":"shape","name":"Sheet","kind":"plane","radius":1,"height":2,"segments":16}
{"op":"put","name":"Hammock","mesh":"Sheet","position":[2,1.6,0],"color":[0.75,0.12,0.1]}
{"op":"clothBody","name":"Hammock","density":1,"pins":[{"box":[[0.9,1.5,-1.1],[1.1,1.7,1.1]],"to":"RailA"},{"box":[[2.9,1.5,-1.1],[3.1,1.7,1.1]],"to":"RailB"}]}
{"op":"put","name":"Ball","mesh":"sphere","collider":"sphere","body":"dynamic","mass":2,"position":[2,2.2,0],"scale":[0.4,0.4,0.4],"color":[0.2,0.3,0.7]}
{"op":"shape","name":"Pad","kind":"roundedBox","radius":0.7,"height":0.8,"thickness":0.15,"segments":8}
{"op":"put","name":"Cushion","mesh":"Pad","position":[6,0.4,0],"color":[0.7,0.3,0.6]}
{"op":"softBody","name":"Cushion","stiffness":0.1,"density":60}
{"op":"put","name":"Slab","body":"dynamic","mass":40,"position":[6,1.2,0],"scale":[1.2,0.2,1.2],"color":[0.4,0.4,0.45]}
{"op":"step","ticks":240}
{"op":"assert","path":"/entities/Weight/position/1","min":0.75,"max":0.85}
{"op":"assert","path":"/entities/Ball/position/1","min":1.2,"max":1.7}
{"op":"assert","path":"/entities/Slab/position/1","min":0.85,"max":0.95}
{"op":"deformableReport","name":"Hammock"}
{"op":"render","width":640,"height":360,"png":"@renders/physics-deformables.png","viewpoint":{"position":[1.5,1.9,7],"lookAt":[1.5,1.2,0],"fovY":0.85}}
```

The rope holds the 5 kg weight 2 m below the pin, the hammock carries the ball between its rails, and the slab rests on the cushion's top. `deformableReport` gives particles, mass, `maxStrain`, `atRest`, bounds, and area, length or volume against rest. Particle state is not under `inspect`, so assert on the bodies a deformable carries.

## Fracture and queries

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"Floor","position":[0,-0.25,0],"scale":[20,0.5,20],"solid":true}
{"op":"put","name":"Wall","solid":true,"position":[0,1.5,0],"scale":[4,3,0.3],"fracture":{"columns":8,"rows":6,"strength":1}}
{"op":"castRay","from":[0,2,4],"to":[0,2,-4]}
{"op":"damage","position":[0,1.5,0.15],"radius":0.8,"energy":3}
{"op":"assert","path":"/lastDamage/released","min":5}
{"op":"step","ticks":120}
{"op":"assert","path":"/entities/Wall/fracture/damage","exists":true}
{"op":"castShape","shape":"sphere","size":[0.5,0.5,0.5],"from":[0,3,3],"to":[0,3,-3]}
{"op":"overlapShape","shape":"box","size":[1,1,1],"at":[0,0.3,0.6]}
```

A fractured wall must be a solid root cube with no body, pitch or roll. Debris pieces become dynamic bodies named `Wall/rubble:N`. `castRay` returns the nearest `id`, `point`, `normal` and `distance`, or null; terrain is not a collider, so use `ground` for terrain height. Pass `includeTriggers` to see trigger volumes.

## Contact sound

```jsonl
{"op":"reset","terrain":false}
{"op":"physics","usesRecordedAudio":false}
{"op":"put","name":"Plate","solid":true,"position":[0,-0.01,0],"scale":[1.2,0.02,0.7],"physicalMaterial":"metal","vibration":{}}
{"op":"put","name":"Striker","mesh":"sphere","collider":"sphere","body":"dynamic","position":[0,0.5,0],"scale":[0.1,0.1,0.1],"physicalMaterial":"metal","solidFraction":1}
{"op":"sound","simulate":true,"solo":"Plate","seconds":1,"path":"@audio/strike.wav"}
{"op":"assert","path":"/tick","equals":0}
{"op":"step","ticks":20}
{"op":"acoustics","name":"Plate"}
{"op":"step","ticks":100}
{"op":"assert","path":"/entities/Striker/position/1","min":0.045,"max":0.055}
```

`sound` with `simulate` records a private copy, so the live tick stays 0. Its reply gives peak and RMS in dBFS and `silent`; a peak near -1 dBFS here means the strike was heard. `acoustics` reports closing speed, impulse, pulse duration and peak force for the latest contacts.

## Mistakes and what the engine says

| What you see | Cause and fix |
| --- | --- |
| `Nothing named cylinder is registered in this scene` | Only `cube` and `sphere` are built in. Make the mesh with `shape` first. |
| A ball sinks halfway into the floor and slides instead of rolling | Its body has a box collider, half the drawn size: it was put with `"collider":"box"`, loaded from a scene saved that way, or had its body before its mesh became `sphere`. Set `"collider":"sphere"`. |
| `A mesh collider needs a kinematic body` | Use `decomposed` or `hull` for a dynamic concave mesh. |
| `colliderAxis applies to a capsule or cylinder collider` | Options only go with the collider that takes them. |
| `Give orientation or yaw, pitch and roll, not both` | Pick one rotation form per `put`. |
| `Joint j1: Deco must be a solid or a body` | Both ends of a joint need a collider. |
| `twist has a motor, which already resists up to its maxForce; remove friction` | Send `"friction":null` when adding a motor. |
| `twist limit needs lower ≤ upper within ±3.14 rad` | Twist within ±π, one swing within ±1.55. |
| `spring takes stiffness and damping, or frequency and dampingRatio` | Give exactly one pair. |
| `Joint r1: a distance joint already has this name` | Names are shared by `bodyJoint`, `constraint` and `coupling`. |
| `brokenJoints` is empty after a break | It lists only the latest tick. Assert `/bodyJoints/<name>` with `"exists":false`. |
| `A deformable is its own shape and motion` | Remove `body` and `solid` before `clothBody`, `rope` or `softBody`. |
| `A soft body needs a closed mesh` | A plane is open. Use `sphere`, `roundedBox` or another closed shape. |
| A body drops through a pinned cloth | The cloth is too light for it. Raise `density` (1 kg/m² carries 2 kg here; the default 0.3 does not). |
| A body in water falls to y = -100 and keeps going | A basin or liquid is water only. Put a `solid` bed under it. |
| `Specify a base or both density and youngModulus` | A new `physicalMaterial` copies a `base` or names both values. |
| `Assertion failed ... observed 0.29995996` | Physics never lands on an exact float. Assert with `min` and `max`. |
| `Invalid tick count` | `step` takes at most 3600 ticks; repeat it. |
| `notFound` at `/entities/X/body/sleeping` | Sleep is in `bodyReport` and `/sleepingBodyCount`, not on the entity. |
