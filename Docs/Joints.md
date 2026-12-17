# Joints

A joint ties one collider to another, or to the world, and says which of the six ways they could move relative to each other are locked, limited or free. A hinge, a slider, a ball and a weld are the same joint with different axes locked, so anything said here about one axis holds for every kind.

Distance joints (`constraint`: rod, rope and spring) are a separate, older kind and are unchanged. [Ragdolls](Ragdolls.md) are built from the joints described here.

## The six axes

Each side of a joint carries a frame: a position and an orientation in that body's own space, or in the world for the side without a body. The joint measures where A's frame sits in B's.

| Axis | Measures | Unit |
| --- | --- | --- |
| `x`, `y`, `z` | A's frame origin along the axes of B's frame | m |
| `twist` | A turning about the X the two frames share | rad |
| `swingY`, `swingZ` | A's X leaning about B's Y and Z | rad |

Positive is A moving along, or turning right-handed about, the axis relative to B. The frame's X is the direction that matters for every kind: the hinge pin, the slider rail, the twist axis of a cone and the axle of a wheel.

| Kind | Locked | Free or limited |
| --- | --- | --- |
| `ball` | x, y, z | twist, swingY, swingZ free |
| `hinge` | x, y, z, swingY, swingZ | twist free |
| `slider` | y, z and all turning | x free |
| `fixed` | everything | |
| `coneTwist` | x, y, z | twist ±π/4, the two swings a cone of π/4 |
| `universal` | x, y, z, twist | swingY, swingZ free |
| `wheel` | x, z, swingY, swingZ | twist free, y limited to ±0.1 m |
| `sixDOF` | | everything free |

A kind is only a starting point. Any axis can be given another `motion`, and a `sixDOF` joint with axes set one by one is the general case. When both swings are limited they form one elliptical cone, not a square pyramid.

## Making a joint

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"post","solid":true,"position":[0,1.1,0],"scale":[0.1,2.2,0.1]}
{"op":"put","name":"door","body":"dynamic","mass":12,"position":[0.5,1.1,0],"scale":[0.9,2,0.05]}
{"op":"bodyJoint","name":"doorHinge","kind":"hinge","a":"door","b":"post","anchor":[0.05,1.1,0],"axis":[0,1,0],"angular":{"twist":{"limit":{"lower":0,"upper":1.6},"friction":0.4}}}
{"op":"bodyJoint","name":"latch","kind":"ball","a":"door","anchor":[0.95,1.1,0],"breakForce":1500}
```

`anchor` and `axis` are in world space and are read once: the two frames are taken from where the bodies stand now, so the joint starts at zero on every axis. `up` fixes the frame's Y, which is the direction a wheel's suspension travels. To author the frames directly, give `frameA` and `frameB` in place of `anchor`.

Leaving out `b` joins `a` to the world. Two joined bodies stop colliding with each other unless `collideConnected` is true. A name is unique among six-axis joints, couplings and distance joints.

With `kind`, `bodyJoint` makes the joint anew. Without it, the fields given change the joint that exists and everything else stays. The loads the solver has built up are kept as long as the bodies, the frames and the set of rows stay the same, so a motor's speed or a spring's target can be changed every tick without a jolt:

```json
{"op":"bodyJoint","name":"doorHinge","angular":{"twist":{"motor":{"velocity":1,"maxForce":30},"friction":null}}}
```

`null` clears a field. A `limit` given alone makes the axis limited, and clearing it frees the axis again. With only `name` the joint and its state are returned; `"remove":true` removes it.

## What an axis can carry

| Field | Meaning |
| --- | --- |
| `motion` | `free`, `limited` or `locked` |
| `limit` | `lower` and `upper`. `restitution` 0...1 returns that share of the arriving speed. `stiffness` and `damping` make the stop a spring that acts only outside the range |
| `motor` | Drives the axis at `velocity` with at most `maxForce`. A motor that cannot reach its speed pushes with exactly `maxForce` |
| `spring` | Pulls towards `target`. Give `stiffness` and `damping`, or `frequency` in hertz and `dampingRatio`, which are relative to the mass the axis moves. `maxForce` bounds it |
| `friction` | The largest force or torque that resists motion along the axis |

Forces are newtons on `x`, `y`, `z` and newton-metres on the angular axes. Twist limits lie within ±π, a single swing within ±1.55 and both swings of a cone within ±3.1.

`drive` on the joint itself pulls A's frame towards a target orientation relative to B's along the shortest arc, with one spring for all three angular axes. It is what powers a ragdoll's bones. It skips the axes the joint locks.

Springs and drives are solved implicitly: a spring stiffer than the step can resolve is damped, never unstable. Nor does one carry its body through anything: what a spring, a soft stop, a drive, a motor of any force or a coupling adds in a slice is bounded by what the body meets, at any stiffness the fields accept and at one to eight substeps, and a body held against a wall by a stretched spring falls asleep there. A kinematic body is the exception, since it goes where it is told: a blade welded to one is dragged through a fixed post unless the weld has a `breakForce` ([Settling.md](Settling.md)).

## A door with a latch that breaks

The block under "Making a joint" hangs a 12 kg door on a hinge that opens from 0 to 1.6 rad, and latches its free edge to the world with a ball joint that carries 1500 N. This continues it. `Tests/MeridianAgentTests/JointDocTests.swift` runs every `jsonl` block in this file and checks the numbers quoted.

```jsonl
{"op":"impulse","name":"door","impulse":[0,0,-3],"point":[0.9,1.1,0]}
{"op":"step","ticks":30}
{"op":"jointReport"}
{"op":"impulse","name":"door","impulse":[0,0,-12],"point":[0.9,1.1,0]}
{"op":"step","ticks":1}
{"op":"step","ticks":150}
{"op":"jointReport"}
```

1. A 3 N·s shove at the handle is stopped by the latch within one substep, which is a load of about 680 N. The latch holds and the door stays shut: twist 0.
2. A 12 N·s shove would need about 2700 N. The latch transmits the 1500 N it can bear and comes apart. That `step` lists `latch` in `brokenJoints`, and the joint is gone from the scene.
3. The door keeps the momentum the latch did not absorb, swings open against 0.4 N·m of hinge friction and comes to rest against its stop: twist 1.6, `stop` `upper`.

`breakForce` and `breakTorque` compare against the net force and torque the joint transmits, the same numbers `jointReport` gives as `force` and `torque`. `strain` is the larger of the two as a fraction of its limit. A broken joint is removed together with any coupling on it, and is named in the `brokenJoints` of the step in which it broke.

## A piston

A slider's `x` is its rail. A motor on it makes a ram.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"base","solid":true,"position":[0,-0.5,0],"scale":[4,1,4]}
{"op":"put","name":"piston","body":"dynamic","mass":5,"position":[0,0.1,0],"scale":[1,0.2,1]}
{"op":"bodyJoint","name":"ram","kind":"slider","a":"piston","anchor":[0,0.1,0],"axis":[0,1,0],"linear":{"x":{"limit":{"lower":0,"upper":1.5},"motor":{"velocity":0.5,"maxForce":600}}}}
{"op":"put","name":"crate","body":"dynamic","mass":20,"position":[0,0.5,0],"scale":[0.6,0.6,0.6]}
{"op":"step","ticks":120}
{"op":"jointReport","name":"ram"}
{"op":"step","ticks":120}
{"op":"jointReport","name":"ram"}
{"op":"bodyJoint","name":"ram","linear":{"x":{"motor":{"velocity":-0.5,"maxForce":600}}}}
{"op":"step","ticks":240}
{"op":"put","name":"anvil","body":"dynamic","mass":80,"position":[0,1.1,0],"scale":[0.5,0.5,0.5]}
{"op":"bodyJoint","name":"ram","linear":{"x":{"motor":{"velocity":0.5,"maxForce":600}}}}
{"op":"step","ticks":120}
{"op":"jointReport","name":"ram"}
```

1. After two seconds the piston has risen 1 m at 0.5 m/s with the crate on it. The axis reports a load of 245 N, the weight of 25 kg, well inside the motor's 600 N.
2. After another two it stands against the upper stop at 1.5 m.
3. Reversed, it returns to 0.
4. With an 80 kg anvil on the crate the load is 1030 N. The motor pushes with all of its 600 N and the piston does not move: the lower stop carries the rest.

## A geared pair

A coupling ties one axis of a joint to one axis of another.

- A **gear** holds `rateA + ratio · rateB = 0`. Two meshing wheels turn in opposite senses, so a pinion with a third of the wheel's teeth has ratio 3. A belt, which turns both the same way, has a negative ratio. Pairing a linear axis with an angular one makes a rack and pinion, with the pinion's radius as ratio.
- A **pulley** is a cord over the two axes: `qA + ratio · qB ≤ length`. It only pulls, and goes slack when the sum is shorter.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"pinion","body":"dynamic","mass":1,"position":[0,1,0],"scale":[0.4,0.4,0.1]}
{"op":"put","name":"wheel","body":"dynamic","mass":9,"position":[0.8,1,0.2],"scale":[1.2,1.2,0.1]}
{"op":"bodyJoint","name":"pinionAxle","kind":"hinge","a":"pinion","anchor":[0,1,0],"axis":[0,0,1],"angular":{"twist":{"motor":{"velocity":6,"maxForce":20}}}}
{"op":"bodyJoint","name":"wheelAxle","kind":"hinge","a":"wheel","anchor":[0.8,1,0.2],"axis":[0,0,1]}
{"op":"coupling","name":"teeth","a":"pinionAxle","b":"wheelAxle","ratio":3}
{"op":"step","ticks":120}
{"op":"jointReport"}
{"op":"bodyJoint","name":"wheelAxle","angular":{"twist":{"friction":45}}}
{"op":"step","ticks":120}
{"op":"jointReport"}
{"op":"bodyJoint","name":"wheelAxle","angular":{"twist":{"friction":90}}}
{"op":"step","ticks":120}
{"op":"jointReport"}
```

1. The pinion turns at 6 rad/s and the wheel at −2 rad/s. The coupling's `error`, the slip accumulated between the two, stays under a milliradian.
2. A 45 N·m brake on the wheel is 15 N·m at the pinion, through the ratio. The motor has 20, so the speeds hold and the pinion's twist axis reports 15 N·m.
3. A 90 N·m brake would need 30. The motor gives its 20 and the pair stands still.

The two boxes stand side by side and never touch: the coupling is the teeth.

## A cart on suspension

A `wheel` joint is a hinge about X on a slide along Y. A spring on the slide makes it a suspension, a motor on the twist drives it, and a limited `swingY` with a spring makes it steer.

The terrain of seed 7 is 14.61 m high at the origin. A 300 kg chassis is set down there on four 20 kg wheels of 0.35 m radius. Every wheel rides on a spring of 30 kN/m with 0.2 m of travel either way. The rear pair is driven at 11.4 rad/s, which is 4 m/s at the rim, with at most 400 N·m each. The front pair steers: `swingY` is limited to ±0.6 rad and held by a spring whose target is the steering angle.

```jsonl
{"op":"reset","seed":7}
{"op":"ground","xz":[0,0]}
{"op":"put","name":"chassis","body":"dynamic","mass":300,"friction":0.6,"position":[0,15.31,0],"scale":[1.4,0.3,2.4]}
{"op":"put","name":"frontL","mesh":"sphere","collider":"sphere","body":"dynamic","mass":20,"friction":1,"position":[1.1,15.06,0.9],"scale":[0.7,0.7,0.7]}
{"op":"put","name":"frontR","mesh":"sphere","collider":"sphere","body":"dynamic","mass":20,"friction":1,"position":[-1.1,15.06,0.9],"scale":[0.7,0.7,0.7]}
{"op":"put","name":"rearL","mesh":"sphere","collider":"sphere","body":"dynamic","mass":20,"friction":1,"position":[1.1,15.06,-0.9],"scale":[0.7,0.7,0.7]}
{"op":"put","name":"rearR","mesh":"sphere","collider":"sphere","body":"dynamic","mass":20,"friction":1,"position":[-1.1,15.06,-0.9],"scale":[0.7,0.7,0.7]}
{"op":"bodyJoint","name":"frontLAxle","kind":"wheel","a":"frontL","b":"chassis","anchor":[1.1,15.06,0.9],"axis":[1,0,0],"up":[0,1,0],"linear":{"y":{"limit":{"lower":-0.2,"upper":0.2},"spring":{"stiffness":30000,"damping":2500}}},"angular":{"swingY":{"limit":{"lower":-0.6,"upper":0.6},"spring":{"stiffness":4000,"damping":200}}}}
{"op":"bodyJoint","name":"frontRAxle","kind":"wheel","a":"frontR","b":"chassis","anchor":[-1.1,15.06,0.9],"axis":[1,0,0],"up":[0,1,0],"linear":{"y":{"limit":{"lower":-0.2,"upper":0.2},"spring":{"stiffness":30000,"damping":2500}}},"angular":{"swingY":{"limit":{"lower":-0.6,"upper":0.6},"spring":{"stiffness":4000,"damping":200}}}}
{"op":"bodyJoint","name":"rearLAxle","kind":"wheel","a":"rearL","b":"chassis","anchor":[1.1,15.06,-0.9],"axis":[1,0,0],"up":[0,1,0],"linear":{"y":{"limit":{"lower":-0.2,"upper":0.2},"spring":{"stiffness":30000,"damping":2500}}},"angular":{"twist":{"motor":{"velocity":11.4,"maxForce":400}}}}
{"op":"bodyJoint","name":"rearRAxle","kind":"wheel","a":"rearR","b":"chassis","anchor":[-1.1,15.06,-0.9],"axis":[1,0,0],"up":[0,1,0],"linear":{"y":{"limit":{"lower":-0.2,"upper":0.2},"spring":{"stiffness":30000,"damping":2500}}},"angular":{"twist":{"motor":{"velocity":11.4,"maxForce":400}}}}
{"op":"step","ticks":240}
{"op":"world","name":"chassis"}
{"op":"bodyJoint","name":"frontLAxle","angular":{"swingY":{"spring":{"target":0.3,"stiffness":4000,"damping":200}}}}
{"op":"bodyJoint","name":"frontRAxle","angular":{"swingY":{"spring":{"target":0.3,"stiffness":4000,"damping":200}}}}
{"op":"step","ticks":180}
{"op":"jointReport"}
{"op":"world","name":"chassis"}
```

1. In four seconds the cart drives 13.5 m along +Z, climbing 1.4 m over the uneven ground, and stays upright.
2. Setting the target of the two front `swingY` springs to 0.3 rad turns the wheels in a few ticks, without disturbing the loads the joints carry. Three seconds later the cart has turned 1.5 rad and is heading along +X.
3. Throughout, no joint is more than a millimetre from where its locked axes put it.

## Reading state

`jointReport` returns, for one joint or all:

| Field | Meaning |
| --- | --- |
| `error`, `angularError` | The largest drift of any joint from its locked and limited axes, in metres and radians |
| `joints.<name>.axes[n]` | `name`, `motion`, `value`, `rate`, `stop` (`free`, `lower`, `upper`) and `load` for each of x, y, z, twist, swingY, swingZ in that order |
| `joints.<name>.force`, `torque` | Net newtons and newton-metres the joint transmits |
| `joints.<name>.swing`, `swingLimit` | Angle between the two X axes, and the cone's limit in that direction |
| `joints.<name>.strain` | Fraction of the breaking load in use |
| `couplings.<name>` | `load` and `error` |
| `broken` | Joints that broke in the latest tick |

`inspect` reads the same under `/bodyJoints`, `/jointStates` and `/couplings`. Loads are those of the latest solved tick and are zero before the first.

In Swift:

```swift
var hinge = try game.joint(.hinge, a: "door", b: "post", anchor: D3(0.05, 1.1, 0), axis: D3(0, 1, 0))
hinge.angular[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: 0, upper: 1.6), friction: 0.4)
try game.setBodyJoint(hinge, named: "doorHinge")
try game.updateBodyJoint("doorHinge") { $0.angular[0].motor = Joint.Motor(velocity: 1, maxForce: 30) }
let state = game.jointState(named: "doorHinge")     // axes, error, force, torque, strain
let worst = game.jointError                          // (linear, angular) over every joint
try game.setCoupling(JointCoupling(a: "pinionAxle", b: "wheelAxle", ratio: 3), named: "teeth")
game.brokenJoints                                    // names broken in the latest tick
```

`bodyJoints`, `couplings`, `jointNames` and `couplingState(named:)` complete the set.

## Saved fields

A scene gains `bodyJoints` and `couplings` only when it has any. A joint writes its kind, its bodies, its two frames, and only the axes that differ from its kind's own.

```json
"bodyJoints": {
  "doorHinge": {
    "kind": "hinge", "a": "door", "b": "post",
    "frameA": { "position": [-0.45, 0, 0], "rotation": [0.5, 0.5, 0.5, 0.5] },
    "frameB": { "position": [0.05, 0, 0], "rotation": [0.5, 0.5, 0.5, 0.5] },
    "angular": { "twist": { "motion": "limited", "limit": { "lower": 0, "upper": 1.6 }, "friction": 0.4 } }
  }
},
"couplings": { "teeth": { "a": "pinionAxle", "b": "wheelAxle", "ratio": 3 } }
```

The loads the solver keeps are saved with the others in `physicsCache.joints`, one number per row, so a loaded scene continues exactly as the saved one would have. Loading checks every joint before replacing anything: both ends are colliders, at least one can move, frames are finite with unit rotations, limits are ordered and in range, springs have a stiffness or a frequency, and a coupling names two joints and an axis on each that is not locked.

## How they are solved

- **Locks are solved together.** The locked axes of every joint in a connected mechanism are factored and solved as one system each iteration, not one row after another. A chain of thirty links carries a load from end to end in one pass, and a light link between heavy ones does not stretch.
- **The rest iterate.** Stops, motors, friction, springs and drives are stepped one at a time with the contacts. After each of them the locks of its own joint answer at once, so that two of them on one joint see each other as they are, and a limb lying on its stop lies still; before, a stop and the friction on the same hinge did not agree within the iteration ([Settling.md](Settling.md)). The locks of the whole mechanism are solved again at the end of every iteration, so a stop never leaves a lock pulled apart.
- **Loads are kept.** Every row starts from the load it ended the last tick with.
- **Loaded links are steadied.** A light body carrying a large force through a lever arm is solved with a raised moment of inertia for that slice, just enough to keep it from buckling between substeps. A body whose loads are in proportion to its inertia is untouched, and a pendulum keeps its period.
- **Deterministic.** Rows, islands and factors are ordered by name. Two runs agree to the last bit, as do a fork and a save and load.

## In Studio

Select a body, or the solid a joint holds it to. The **Joints** panel in the inspector lists every joint on it: six-axis joints first, then distance joints (ropes, rods and springs), then the couplings.

**Adding.** **Connect to** chooses the second object; with two objects selected it starts as the other one, and **World** holds the joint to a fixed point. **Add joint** lists the kinds. The anchor is halfway between the two objects, or at the selected object's origin when the joint holds it to the world, and the axis is the object's own X. The new joint is named after the object and the kind, and its handles appear in the viewport.

**Editing.** Each joint has its name, which can be typed over (couplings follow the new name), a button that shows its handles, and a remove button. **Settings** opens:

- **Anchor** and **Axis direction**, in world space. Changing them rewrites both frames, so the joint stays at rest.
- Each of the six axes as **Locked**, **Limited** or **Free**. A limited axis shows its range, in degrees for turning and metres for sliding, starting at ±45° or ±0.5 m. An axis that is not locked shows **Friction**, a **Motor** with its speed and strength, and a **Spring** with where it rests, its stiffness in hertz and its damping ratio. Turning a motor on clears friction, which the engine does not take beside a motor; locking an axis clears all three.
- **Breaks above** a force and a torque. Zero never breaks.
- **Joined objects collide**.

Every change is one undo step; changes to the same joint in quick succession merge.

**While playing**, each joint shows where its moving axes stand and the load on each, which stop an axis rests against, the force and torque it carries, and, when it can break, a bar of how much of its breaking load is in use, red above 80%. A joint that breaks is marked **broke** in the list. Stopping Play brings it back.

**Handles.** With a joint's handles shown, the viewport draws a white ring at its anchor, a red axis with a knob at its end, and its limits in yellow: the arc a hinge may turn through, the cone a ball or cone-twist may lean within, the stretch of rail a slider may travel. Drag the ring to move the anchor in the plane facing the camera. Drag the knob to turn the axis; it moves on a sphere about the anchor, so it can point towards or away from the camera. Each drag is one undo step.

**Couplings.** Under the joints, **Couple with** chooses another joint, the segmented control chooses **Gear** or **Pulley**, and **Couple** ties the first joint of this object to it on the twist, or on the first axis that is not locked. A pulley starts taut where the two joints stand. Each coupling shows its ratio, a pulley's cord length, and its load while playing.

A worked example, the door above: add a dynamic door and a solid post, select both with the door active and choose **Add joint › Hinge**. Open **Settings**, set **Axis direction** to 0, 1, 0, make **Twist about X** limited from 0 to 92° with a friction of 0.4. Select only the door, set **Connect to** to **World**, add a **Ball** joint, drag its ring to the free edge of the door and set **Breaks above** to 1500 N. Press Play and push the door: the latch shows its strain, breaks and is marked broke, and the hinge reads its twist and the upper stop.

## Limits

- A body held by a joint now goes to sleep with its island; [Islands.md](Islands.md) has the rules. A body on a spring, a drive or a stop with a stiffness must be within 0.0005 m/s of rest first, and is not held against creep on a slope as other resting bodies are. A hinged span that still sways by millimetres is slowed until it sleeps: the thirty-plank bridge of the benchmark is asleep after thirteen seconds.
- A mechanism that rests its whole weight on the ground through one light part sinks that part a few millimetres further than a free body would.
- The raised inertia does not conserve angular momentum exactly on the bodies it touches. It acts only on links loaded far beyond their own weight.
- The continuous sweep that stops fast bodies before they pass through each other follows centres only. It is skipped for a jointed body and something it already touches, because a limb pivoting on a contact would otherwise hold up the whole scene; that contact's own rows keep the two apart.
- What a motor or a spring adds to a body within a slice is not swept, but the position pass no longer walks such a body further than its own weight carried it, and a spring's push is paced by the slice, so a thin blade stops at a thin post at any number of substeps ([Settling.md](Settling.md)). `bodyReport` returns `driven: true` for every body of a mechanism that holds a motor.
- `brokenJoints` names the breaks of the latest tick only. Read it after each step that matters, or check that the joint still exists.
- Four thousand and ninety-six joints and as many couplings per scene.
