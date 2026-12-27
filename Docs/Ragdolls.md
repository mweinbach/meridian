# Ragdolls

A ragdoll turns a skinned actor's skeleton into rigid bodies joined by [six-axis joints](Joints.md), and blends what those bodies do with the clip the actor plays. One number, the weight, says how far simulation replaces animation, so a character can be hit, fall, lie still and get back up into its clip.

- **Bodies.** One hidden collider per chosen bone, fitted to the skinned mesh at rest. Each is an ordinary root-level entity named `<actor>.<joint>`, and each link an ordinary joint of the same name, so `put`, `bodyJoint`, `jointReport`, `inspect` and saves all apply to them.
- **Weight.** At 0 the clip plays and every body is kinematic, carried along the clip and pushing what it meets. Above 0 the bodies simulate. At 1 the visible skeleton shows the bodies alone; in between it blends them with the clip, bone by bone.
- **Modes.** While the weight is above 0 each bone is `animated` (its body stays on the clip), `powered` (simulated, with a drive towards the clip's pose relative to its parent) or `limp` (simulated, no drive). `power` scales every drive.
- **Keys.** Weight and power can be keyed on the world clock or on a sequence's clock.

A ragdoll is filed under its actor's entity id. An actor has at most one.

## A knockdown on the example rig

Paste these into `.build/release/meridian serve`, run from the repository root, or send them over MCP using each `op` as the tool name. `Tests/MeridianAgentTests/JointDocTests.swift` runs this block and checks the numbers quoted below.

```jsonl
{"op":"reset","terrain":false}
{"op":"asset","name":"courier","kind":"model","path":"Examples/Models/Courier.gltf"}
{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[30,1,30]}
{"op":"put","name":"Courier","mesh":"courier","position":[0,0,0],"animation":"Wave"}
{"op":"ragdoll","entity":"Courier","preset":"humanoid","power":0.25}
{"op":"step","ticks":20}
{"op":"put","name":"ball","mesh":"sphere","collider":"sphere","body":"dynamic","mass":12,"position":[0,1.25,1.2],"scale":[0.3,0.3,0.3],"velocity":[0,0,-9]}
{"op":"ragdoll","entity":"Courier","weight":1,"weightKeys":{"keys":[{"tick":170,"value":1,"interpolation":"linear"},{"tick":215,"value":0,"interpolation":"linear"}]}}
{"op":"step","ticks":150}
{"op":"ragdoll","entity":"Courier"}
{"op":"jointReport"}
{"op":"step","ticks":60}
{"op":"ragdoll","entity":"Courier"}
```

What happens:

1. The humanoid preset finds sixteen bones on the Courier by their Mixamo names and fits a body to each. The bodies weigh 70 kg together, the hips 11 kg and each hand 0.59 kg.
2. For twenty ticks the weight is 0. The clip plays and carries the bodies; nothing is simulated.
3. A 12 kg ball is thrown at the chest at 9 m/s and the weight is set to 1. Every bone is `powered` at a quarter strength, so the character keeps some tone but cannot stand against the blow.
4. By tick 170 it lies on the floor: the hips are below 0.35 m and the largest joint error is under a millimetre. Because `follow` is on, the actor entity has moved under the hips.
5. The weight keys run from 1 at tick 170 to 0 at tick 215. Over those 45 ticks the skeleton blends from the fallen bodies back to the clip, which now plays where the body came to rest.
6. At tick 230 the weight is 0 again, every body is kinematic and back on the clip, and the hips stand at 0.9 m.

## Building one

```swift
let description = try game.model("courier")!.humanoidRagdoll(mass: 70)
try game.buildRagdoll("Courier", description, power: 0.25)
```

`buildRagdoll(_:_:weight:power:mode:drive:follow:)` fits the bodies, makes the joints and stores the `Ragdoll`. Building again replaces the old one. The agent operation is `ragdoll` with `preset: "humanoid"` or a `description`; `ragdollPreset` returns the preset's description for a model, to edit and pass back.

The actor must have a skinned model, stand at the root of the scene and not be the player's avatar.

### Descriptions

A `RagdollDescription` names the bones and says how each joins the nearest described bone above it in the skeleton. It holds no sizes: bodies are fitted to the skin.

| Field | Meaning |
| --- | --- |
| `bones` | 1 to 256 entries, in any order. The one highest in the skeleton is the root. |
| `mass` | Kilograms shared among the bodies, default 70. |
| `friction`, `restitution` | Of every body. Defaults 0.8 and 0. |
| `jointFriction` | N·m resisting every free joint axis. It settles a limp body. |

| Bone field | Meaning |
| --- | --- |
| `joint` | Rig joint name. |
| `shape` | `capsule`, `box` or `sphere`. Left out, the bone is a capsule when it runs to one described child and is longer than it is wide, as an arm or a shin is, and a box otherwise. |
| `kind` | `coneTwist` (default), `hinge`, `ball` or `fixed`. |
| `twist`, `swing` | Cone-twist: half range about the bone, and `[y, z]` half ranges of swing, in radians. Defaults 0.5 and `[0.6, 0.6]`. |
| `bend` or `axis` | Hinge: the direction the bone folds towards in model space, such as `[0,0,-1]` for a knee, or the pin itself. |
| `range` | Hinge: `[lower, upper]` in radians. It must include 0, the rest pose. |
| `mass` | Share of the total. Without any shares, mass follows volume. |
| `mode` | Overrides the ragdoll's mode for this bone. |

The humanoid preset uses cone-twist joints for the spine, neck, head, shoulders, upper arms, hands, thighs and feet, and hinges for elbows and knees, with a person's mass distribution. It looks joints up by the usual names (Mixamo, Biped and similar), leaves out those the skeleton lacks, and needs at least the hips.

### Fitting

Every skinned vertex goes to the described bone that owns its dominant joint, or to the nearest described bone above that joint. A bone with one described child gets a box along the line to that child; other bones get a box squared to the model's axes. Extents are the 3rd to 97th percentile of the bone's vertices, at least 2 cm. A sphere takes the mean extent as its diameter.

A capsule lies along the bone when the bone runs to one described child, and otherwise along the longest side of the fitted box. Its length is the box's, caps included, so it ends where the box did. Its radius is the mean of the other two half sides, and at most half the length. A limb whose box is 0.26 m long and 0.09 by 0.08 m across becomes a capsule 0.26 m long of radius 0.0425 m. A capsule fills less than its box (its corners are gone), and mass that follows volume shifts a little from the limbs to the boxes; the total is unchanged.

The humanoid preset names a capsule for the upper arms, forearms, thighs and shins and a sphere for the head, and leaves the rest to the rule. On the Courier that is eight capsules, with the hips, spine, shoulders, hands and feet as boxes; a foot stays a box so that a sole rests flat. `RagdollDescription.Shape.fitting` is the rule, and `Shape.collider` turns a fitted box into a collider.

A ragdoll's bodies are ordinary entities in the scene file, so a scene saved with box limbs loads with box limbs and steps to the same bytes as it did. Build the ragdoll again to get capsules, or name `"shape": "box"` on a bone to keep a box.

## Driving it

```swift
try game.updateRagdoll("Courier") { ragdoll in
    ragdoll.weight = 1
    ragdoll.mode = .limp
    ragdoll.bones[5].mode = .powered
}
```

| Field | Meaning |
| --- | --- |
| `weight` | 0...1. See above. |
| `power` | 0...1. Scales the drive of every powered bone. |
| `mode` | `animated`, `powered` (default) or `limp`, for bones without their own. |
| `bones[n].mode` | Per-bone override. The agent operation takes `modes: {joint: mode}`. |
| `drive` | A joint spring: the drive of a powered bone at full power. Default 5 Hz, critically damped. A frequency is relative to everything the joint moves, the limb beyond it against the rest of the body. `maxForce` is a torque limit in N·m. |
| `follow` | Default true. While the weight is 1 the actor entity moves under the root bone, unless that bone is `animated`, so the clip that takes over plays where the body lies. The actor's yaw is not changed. |
| `keys` | By clock: `""` is the world clock, any other name a sequence. Each holds an optional `weight` and `power` curve in ticks. A keyed value replaces the stored one; a playing sequence's keys replace the world clock's. |

In passive mode the root has no drive. To keep the lower body on the clip while the upper body reacts, set the hips and legs to `animated`:

```jsonl
{"op":"ragdoll","entity":"Courier","weight":1,"weightKeys":null,"mode":"powered","modes":{"mixamorig:Hips":"animated","mixamorig:LeftUpLeg":"animated","mixamorig:LeftLeg":"animated","mixamorig:LeftFoot":"animated","mixamorig:RightUpLeg":"animated","mixamorig:RightLeg":"animated","mixamorig:RightFoot":"animated"}}
{"op":"step","ticks":30}
{"op":"ragdoll","entity":"Courier"}
```

When a body is released, it starts with the velocity the clip was giving it. When the weight returns to 0 the bodies are put back on the clip in one tick; key the weight down over a few ticks first so that the visible skeleton blends.

## Active balance and recovery

In Studio build the humanoid, turn on **Active balance** and press Play. **Push** and **Hard hit** queue a backward impulse at the hips. **Knock down** releases the drives and holds the fall. **Get up** restores automatic recovery. These are undoable edits. Leave **Simulated** at 1 to see the whole motion on dynamic bodies.

For agents, start with the floor and Courier above, just after the first build. The first hit adds about 0.21 m/s of sideways momentum per kilogram. The second exceeds the default fall threshold of 1.6 m/s.

~~~jsonl
{"op":"ragdoll","entity":"Courier","weight":1,"power":1,"balance":{}}
{"op":"step","ticks":30}
{"op":"ragdoll","entity":"Courier","hit":{"joint":"mixamorig:Hips","impulse":[15,0,0]}}
{"op":"step","ticks":60}
{"op":"ragdoll","entity":"Courier","hit":{"joint":"mixamorig:Hips","impulse":[0,0,-125]}}
{"op":"step","ticks":60}
{"op":"ragdoll","entity":"Courier"}
~~~

`balance` edits just the fields given. Use null to remove the controller. `feet` names one to four support joints on a custom build. The default uses the rig's left and right foot aliases. `hit` accepts an existing joint and a world-space impulse in N·s through that body's centre, adding at most 40 m/s to that part. It is spent once on a simulated tick. Use null to cancel it. Ordinary impulses and contact impacts also count.

`ragdoll` reports `state.balance`, including `phase`, `ticks`, mass `center` and `velocity`, `planted` foot joints, the `support` point and `normal`, and the last `impact` in m/s. Read it after stepping. Times below use the 60 Hz clock.

- While standing, the controller steers the projected mass centre towards the loaded feet and tilts the soles to the contact plane. A small strike softens the drives and bends the body along the impulse before restoring the stance. `fallSpeed` (0.2...10) sets the knockdown threshold.
- A large hit, a tilted pelvis or nine unsupported ticks can release the stance. Support comes from upward solver impulses, including terrain and ramps with normal Y at least 0.6. There is no lift in free fall. A fallen body can rest on the torso or limbs.
- After `settleTicks` quiet grounded ticks (1...600, default 24), `recovery` selects a get-up. `automatic` uses the pelvis orientation. `faceUp` and `faceDown` direct the path, and `stayDown` releases the drives until changed. The heading is chosen once from the lying pose. With `follow` enabled, the actor turns towards it and follows the loaded plane. The body sits or pushes up, loads its feet, then extends to the clip's pose. The weight stays keyed and the solver keeps ownership throughout. `riseTicks` is a minimum duration (30...600, default 90). A blocked attempt releases after twice that interval.
- Weight 0, zero drive power, or a root in animated or limp mode disables the controller. Other per-bone modes remain in force. Turn off `follow` to keep an authored actor transform. For a handoff to animation, key weight down after standing. Keyed partial weights blend in joint-local space.

Support, pending strikes, timers, get-up side and heading are saved in the ragdoll. Leaving balance unset keeps the original drive, follow, blend and saved fields.

## Collision

The bodies of one ragdoll never touch one another. They collide with everything else: the world, other bodies and other ragdolls. While the weight is 0 they are kinematic and push dynamic bodies out of the way.

## Sequences, saves and determinism

A ragdoll steps inside `Game.step` like every other body. Two runs agree to the last bit, `fork()` continues identically, and a save taken mid-fall loads and continues identically: the bodies and joints are entities and joints in the file, the kept joint loads are in `physicsCache`, and the `ragdolls` entry holds the rest.

Keys named for a sequence take effect while that sequence plays, on its clock, so a shot can drop an actor at a chosen frame:

```json
{"op":"ragdoll","entity":"Courier","sequence":"Fall","weightKeys":{"keys":[{"tick":0,"value":0,"interpolation":"constant"},{"tick":30,"value":1,"interpolation":"constant"}]}}
```

## Saved fields

A scene gains one optional key, `ragdolls`, only when it has one. Fields at their defaults are not written.

```json
"ragdolls": {
  "Courier": {
    "bones": [
      { "joint": "mixamorig:Hips", "body": "Courier.mixamorig:Hips",
        "offset": { "position": [-0.006, -0.004, 0], "rotation": [0, 0.7071, 0, 0.7071] } },
      { "joint": "mixamorig:Spine", "body": "Courier.mixamorig:Spine", "link": "Courier.mixamorig:Spine",
        "offset": { "position": [-0.056, -0.004, 0], "rotation": [-0.5, -0.5, -0.5, 0.5] }, "mode": "limp" }
    ],
    "weight": 1, "power": 0.25,
    "keys": { "": { "weight": { "keys": [ { "tick": 170, "value": 1 }, { "tick": 215, "value": 0 } ] } } }
  }
}
```

`offset` is the skeleton joint's frame in its body's axes. Loading checks every ragdoll before replacing anything: the actor has a skinned model with each named joint, each body is a root-level body that belongs to no other ragdoll, each link is a six-axis joint from its bone's body to an earlier bone's, weight and power are 0...1, and key curves are well formed.

## Reading state

- `Game.ragdolls[actor]` is the stored `Ragdoll`.
- `Game.ragdollState(actor)` returns the weight and power as keyed now, the total mass, and for each bone its body, link, mode, mass, position and whether it is being simulated.
- `ragdoll` with only `entity` returns both. `inspect` reads `/ragdolls`, and `/bodyJoints` and `/jointStates` cover the links.

## In Studio

Select an actor with a skinned model. The **Ragdoll** panel in the inspector builds one:

- When the skeleton has the usual joint names, the panel says how many bodies the humanoid preset makes, and **Build ragdoll** builds it.
- Otherwise it lists the skeleton's bones, with those that have a child ticked, at most 24, and **Build ragdoll from n bones** makes one body per ticked bone, joined by a cone-twist joint to the nearest ticked bone above it. A bone that runs to one ticked bone and is longer than it is wide becomes a capsule, any other a box.

An actor with a parent, or the player's avatar, cannot have one; the panel says so. Building is one undo step, and turns on the collider overlay so the bodies show.

Once built, the panel has **Knock down** and **Get up**, which set the overall weight to 1 and 0, a **Simulated** slider for the weight in between, **Drive power**, the mode of all bones, and the drive's stiffness in hertz and damping ratio. Each body is listed by its bone with its own mode, **As the ragdoll** by default, and a button that shows the joint to its parent with the joint handles. The bin removes the ragdoll's bodies and joints. Bodies and joints are ordinary ones, so selecting a body shows its collider and its joints in the usual panels.

A worked example: add the Courier model, select it, press **Build ragdoll**, then **Knock down**, and press Play. The body falls and its capsules and boxes follow it in the viewport. Stop, press **Get up**, and Play again: the actor plays its clip.

## Capsule limbs, measured

`physicsBenchmark` has two scenes of limp figures of eleven bodies: `ragdolls` heaps eight of them, `crowd` lays thirty-two out apart. `"limbs":"capsule"` gives their upper arms, forearms, thighs and shins capsules of the same length and the mean radius; without it they keep the boxes they were first measured with.

```sh
.build/release/meridian call physicsBenchmark '{"scene":"ragdolls","ticks":600,"limbs":"capsule"}'
```

Release build, Apple M5 Ultra, 14 December 2026, 600 ticks, default solver settings, one thread. Times are single runs on a shared machine and vary by about 10%; everything else is the same on every run.

| Scene | Limbs | Rest tick | Penetration, mm | Joint error, mm | Asleep at 600 | ms per solved tick | Checksum |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| ragdolls | box | 255 | 0.22 | 0.34 | 88 of 88 | 2.96 | `2f66ee01a286b469` |
| ragdolls | capsule | 1764 | 0.54 | 0.34 | 33 of 88 | 2.73 | `4683496e71939771` |
| crowd | box | 94 | 0.21 | 0.19 | 352 of 352 | 8.30 | `39e949827698a1c3` |
| crowd | capsule | 95 | 0.21 | 0.47 | 352 of 352 | 6.77 | `b22b7bc4c7dc08b6` |

- **Laid out apart, a capsule figure settles as a box one does**: asleep at tick 95 against 94, with the same residual overlap. A tick costs about a sixth less, 6.8 ms against 8.3; where the saving comes from was not measured.
- **Joint error** is the farthest any anchor is from its partner at the end. For the crowd it is 0.47 mm with capsules and 0.19 mm with boxes; in the heap it is 0.34 mm either way.
- **A heap of capsule figures takes much longer to fall asleep**: tick 1764, twenty-nine seconds, against 255. At 600 ticks 33 of its 88 bodies are asleep, three still move faster than 1 cm/s, and the deepest overlap is 0.54 mm; at 2,400 ticks all are asleep and it is 0.22 mm. The heap is still to the eye long before.
- **Since then** the solver has been corrected in ways that move all four rows, and the cause below was found and fixed; the table after this list has the present figures.
- **Why**, as far as it was traced then. A limb that rests on a rigid hinge stop does not come quite to rest: its velocity changes by about 16 mm/s from tick to tick, where a jointed body must hold within 0.5 mm/s to count as still. The box heap does the same, on one forearm between ticks 450 and 490, and it dies out. In the capsule heap, forearms and shins of four figures kept it going. That was traced before sweeps followed rotation, when the capsule heap was still awake at 2,400 ticks with 77 of 88 bodies and the box heap slept at 573; `"sweeps":"travel"` gives those runs again. The joint solver was not changed for it, since that would move every jointed scene.
- The ragdolls rows are from after sweeps began to follow rotation, which moved that scene ([Islands.md](Islands.md)). The crowd's two checksums are the same before and after.

| Scene, now | Limbs | Rest tick | Penetration, mm | Joint error, mm | Asleep at 600 | ms per solved tick | Checksum |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| ragdolls | box | 169 | 0.21 | 0.36 | 88 of 88 | 3.04 | `d2719d6bdba58afc` |
| ragdolls | capsule | 255 | 0.21 | 0.59 | 88 of 88 | 3.18 | `e61060ea84624e07` |
| crowd | box | 97 | 0.21 | 0.19 | 352 of 352 | 9.33 | `e14b6989ed3f8418` |
| crowd | capsule | 94 | 0.21 | 0.47 | 352 of 352 | 7.60 | `3bfbd824e7db8a11` |

- **The chatter at a hinge stop is fixed.** A stop and the friction on the same hinge each saw the other's push four times too large within an iteration, because the joint's locks answered only at its end. They now answer each row at once ([Settling.md](Settling.md)), and the box heap sleeps at tick 169 in place of 255; without that change it sleeps at 531.
- **The capsule heap sleeps**, at tick 255 at the default four substeps and at 154, 205, 166 and 175 at two, three, six and eight. At four it had not been asleep at 3,000 ticks. That was a different fault from the one above, and not at a hinge stop: a shin lying over the edge of another figure's torso had its one contact point measured deeper than the two overlapped, the position pass moved them apart by more than the overlap, and the shin fell for a substep and struck again, every other substep for good. No point is now deeper than its pair ([Settling.md](Settling.md)).
- A figure hung by one forearm and flung at 4 m/s, which loads the elbow stop to 600–750 N·m, passes the stop by at most 0.009 rad, before and after.
- `"without":"all"` gives the four rows of the first table again.

On the Courier, a limp figure built with the preset lies on the floor with every body resting on it and falls asleep within 1,500 ticks; `RagdollCapsuleTests` holds that, the fitted sizes, the capsules' mass properties and that a knee still folds one way.

## Limits

- A capsule has one radius. A limb much wider than it is deep, or the reverse, gets the mean, so it is rounder than its skin: narrower one way and thicker the other.
- Hips, spine, shoulders, hands and feet are boxes. A box and a capsule of one ragdoll never touch each other, but a heap of figures rests box edges on round limbs, and takes longer to fall asleep than boxes on boxes: tick 255 against 169.
- A scene saved with box limbs keeps them until the ragdoll is built again.
- Passive powered joints have no root drive. Their get-up uses the weight blend, and following leaves the actor's yaw alone. Enable active balance for physical recovery.
- Nothing releases a ragdoll by itself when it is hit. Game logic sets the weight.
- The player's avatar cannot have a ragdoll, and the actor cannot be parented.
