# Ragdolls

Read this when a skinned character must fall, be knocked down, go limp, or react with its upper body while its legs keep playing a clip. A ragdoll needs a skinned model: an imported glTF with a skeleton, or a `shape` bound to a `skeleton` with `bind`.

## How it works

- `ragdoll` with `preset:"humanoid"` fits one hidden body to each bone it finds by name (hips, spine, neck, head, arms, legs, Mixamo or Biped names) and joins them with cone-twist and hinge joints. It needs at least the hips.
- Each body is an ordinary root entity named `<actor>.<joint>`, for example `Courier.mixamorig:Hips`. Each link is a `bodyJoint` of the same name, so `put`, `impulse`, `jointReport`, `inspect` and `assert` work on them.
- `weight` 0 plays the clip and carries the bodies as kinematic colliders. Above 0 they simulate. At 1 the skeleton shows the bodies alone.
- `mode` per ragdoll and `modes` per bone: `animated` stays on the clip, `powered` simulates with a drive back to the clip's pose, `limp` simulates freely. `power` 0 to 1 scales every drive.
- `weightKeys` and `powerKeys` are curves in ticks on the world clock, or on a sequence named by `sequence`. Key the weight down over several ticks to blend back to the clip; dropping it to 0 in one tick snaps the pose.
- `follow` (default true) moves the actor under the fallen hips while the weight is 1, so the clip resumes where the body lies.
- The bodies of one ragdoll never collide with each other. They collide with everything else.

## Knock a character down and stand it back up

The first block builds a 16-bone mannequin from shapes, so it runs in an empty project. With an imported character, skip to the `put` of the actor and use its model key.

```jsonl
{"op":"reset","terrain":false,"seed":3}
{"op":"environment","sunDirection":[-0.45,0.75,0.5],"fogDensity":0}
{"op":"skeleton","name":"mannequin","skeleton":{"joints":[{"name":"mixamorig:Hips","position":[0,0.92,0]},{"name":"mixamorig:Spine","position":[0,0.091,0],"parent":"mixamorig:Hips"},{"name":"mixamorig:Spine1","position":[0,0.187,0],"parent":"mixamorig:Spine"},{"name":"mixamorig:Head","position":[0,0.252,0],"parent":"mixamorig:Spine1","tail":[0,0.25,0]},{"name":"mixamorig:LeftArm","position":[0.287,0.227,0],"parent":"mixamorig:Spine1"},{"name":"mixamorig:LeftForeArm","position":[0.046,-0.285,0],"parent":"mixamorig:LeftArm"},{"name":"mixamorig:LeftHand","position":[0.008,-0.242,0.042],"parent":"mixamorig:LeftForeArm","tail":[0,-0.15,0]},{"name":"mixamorig:LeftUpLeg","position":[0.122,-0.015,0],"parent":"mixamorig:Hips"},{"name":"mixamorig:LeftLeg","position":[0,-0.395,0],"parent":"mixamorig:LeftUpLeg"},{"name":"mixamorig:LeftFoot","position":[0,-0.41,0],"parent":"mixamorig:LeftLeg","tail":[0,-0.06,0.16]},{"name":"mixamorig:RightArm","position":[-0.287,0.227,0],"parent":"mixamorig:Spine1"},{"name":"mixamorig:RightForeArm","position":[-0.046,-0.285,0],"parent":"mixamorig:RightArm"},{"name":"mixamorig:RightHand","position":[-0.008,-0.242,0.042],"parent":"mixamorig:RightForeArm","tail":[0,-0.15,0]},{"name":"mixamorig:RightUpLeg","position":[-0.122,-0.015,0],"parent":"mixamorig:Hips"},{"name":"mixamorig:RightLeg","position":[0,-0.395,0],"parent":"mixamorig:RightUpLeg"},{"name":"mixamorig:RightFoot","position":[0,-0.41,0],"parent":"mixamorig:RightLeg","tail":[0,-0.06,0.16]}]}}
{"op":"shape","name":"mqHead","kind":"sweep","segments":12,"spine":[[0,1.42,0],[0,1.5,0],[0,1.56,0.01],[0,1.66,0.02],[0,1.76,0.01],[0,1.8,0]],"radii":[0.05,0.05,0.085,0.105,0.09,0.02]}
{"op":"shape","name":"mqLegL","kind":"sweep","segments":10,"spine":[[0.11,0.95,0],[0.122,0.88,0],[0.122,0.7,0],[0.122,0.51,0.01],[0.122,0.3,0],[0.122,0.1,0]],"radii":[0.085,0.08,0.07,0.055,0.05,0.04]}
{"op":"shape","name":"mqFootL","kind":"sweep","segments":10,"spine":[[0.122,0.05,-0.06],[0.122,0.045,0.02],[0.122,0.04,0.12],[0.122,0.035,0.17]],"radii":[0.05,0.045,0.04,0.03]}
{"op":"shape","name":"mqArmL","kind":"sweep","segments":10,"spine":[[0.2,1.4,0],[0.287,1.42,0],[0.31,1.28,0],[0.333,1.14,0],[0.34,0.98,0.02],[0.341,0.9,0.04],[0.345,0.79,0.05]],"radii":[0.06,0.058,0.05,0.042,0.038,0.035,0.03]}
{"op":"shape","name":"mqLegR","kind":"sweep","segments":10,"spine":[[-0.11,0.95,0],[-0.122,0.88,0],[-0.122,0.7,0],[-0.122,0.51,0.01],[-0.122,0.3,0],[-0.122,0.1,0]],"radii":[0.085,0.08,0.07,0.055,0.05,0.04]}
{"op":"shape","name":"mqFootR","kind":"sweep","segments":10,"spine":[[-0.122,0.05,-0.06],[-0.122,0.045,0.02],[-0.122,0.04,0.12],[-0.122,0.035,0.17]],"radii":[0.05,0.045,0.04,0.03]}
{"op":"shape","name":"mqArmR","kind":"sweep","segments":10,"spine":[[-0.2,1.4,0],[-0.287,1.42,0],[-0.31,1.28,0],[-0.333,1.14,0],[-0.34,0.98,0.02],[-0.341,0.9,0.04],[-0.345,0.79,0.05]],"radii":[0.06,0.058,0.05,0.042,0.038,0.035,0.03]}
{"op":"shape","name":"mqBody","kind":"sweep","segments":14,"spine":[[0,0.84,0],[0,0.92,0],[0,1.02,0],[0,1.12,0],[0,1.26,0],[0,1.38,0],[0,1.45,0]],"radii":[0.12,0.15,0.14,0.135,0.16,0.15,0.06],"edits":[{"kind":"boolean","mode":"union","operand":"mqHead"},{"kind":"boolean","mode":"union","operand":"mqLegL"},{"kind":"boolean","mode":"union","operand":"mqFootL"},{"kind":"boolean","mode":"union","operand":"mqArmL"},{"kind":"boolean","mode":"union","operand":"mqLegR"},{"kind":"boolean","mode":"union","operand":"mqFootR"},{"kind":"boolean","mode":"union","operand":"mqArmR"}]}
{"op":"bind","name":"mannequin","shape":"mqBody","skeleton":"mannequin","weights":"heat"}
{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[30,1,30],"color":[0.42,0.44,0.4]}
{"op":"generateClip","model":"mannequin","name":"Idle","recipe":{"kind":"idle"}}
{"op":"put","name":"Courier","mesh":"mannequin","color":[0.72,0.52,0.38],"animation":"Idle"}
{"op":"ragdoll","entity":"Courier","preset":"humanoid","power":0.25}
{"op":"step","ticks":20}
{"op":"assert","path":"/entities/Courier.mixamorig:Hips/position/1","min":0.8,"max":1}
```

Now throw a 12 kg ball at the chest, switch to simulation, and key the weight back to the clip from tick 170 to 215.

```jsonl
{"op":"put","name":"Ball","mesh":"sphere","collider":"sphere","body":"dynamic","mass":12,"position":[0,1.25,1.2],"scale":[0.3,0.3,0.3],"velocity":[0,0,-9]}
{"op":"ragdoll","entity":"Courier","weight":1,"weightKeys":{"keys":[{"tick":170,"value":1,"interpolation":"linear"},{"tick":215,"value":0,"interpolation":"linear"}]}}
{"op":"step","ticks":150}
{"op":"assert","path":"/entities/Courier.mixamorig:Hips/position/1","min":0.05,"max":0.35}
{"op":"assert","path":"/entities/Courier/position/2","min":-1.5,"max":-0.3}
{"op":"render","width":640,"height":360,"png":"@renders/ragdoll-down.png","viewpoint":{"position":[2.2,1,0.6],"lookAt":[0,0.2,-0.9],"fovY":0.75}}
{"op":"step","ticks":60}
{"op":"assert","path":"/entities/Courier.mixamorig:Hips/position/1","min":0.8,"max":1}
{"op":"jointReport","name":"Courier.mixamorig:LeftLeg"}
{"op":"render","width":640,"height":360,"png":"@renders/ragdoll-up.png","viewpoint":{"position":[2.6,1.2,0.8],"lookAt":[0,0.8,-0.9],"fovY":0.75}}
```

At tick 170 the hips lie under 0.35 m and the actor has followed them about a metre back. At tick 230 the weight is 0 again and the hips stand at the clip's height.

## Upper body only

Keep the hips and legs on the clip and let the rest react. Set `follow` to false here: with animated hips and `follow` true the actor drifts sideways about 1.5 m/s.

```jsonl
{"op":"ragdoll","entity":"Courier","weight":1,"weightKeys":null,"follow":false,"mode":"powered","power":1,"modes":{"mixamorig:Hips":"animated","mixamorig:LeftUpLeg":"animated","mixamorig:LeftLeg":"animated","mixamorig:LeftFoot":"animated","mixamorig:RightUpLeg":"animated","mixamorig:RightLeg":"animated","mixamorig:RightFoot":"animated"}}
{"op":"step","ticks":2}
{"op":"impulse","name":"Courier.mixamorig:Spine1","impulse":[0,0,-30]}
{"op":"step","ticks":90}
{"op":"assert","path":"/entities/Courier.mixamorig:Hips/position/1","min":0.8,"max":1}
{"op":"assert","path":"/entities/Courier.mixamorig:Head/position/1","min":1.4,"max":1.7}
{"op":"assert","path":"/entities/Courier/position/0","min":-0.3,"max":0.3}
```

`ragdollPreset` with `model` returns the preset's description: bone list, `shape`, `kind`, `twist`, `swing`, hinge `bend` and `range`, and mass shares. Edit it and pass it to `ragdoll` as `description`. To keep a fall as animation, `bakeMotion` with `ragdoll` and `ticks` writes it as a pose clip; read the `meridian-animation` skill for clips.

## Mistakes

| What you see | Cause and fix |
| --- | --- |
| `Floor has no skinned model` | `entity` must be an actor whose `mesh` is a skinned model or a `bind` result. |
| `Ragdoll Kid: Kid has a parent; a ragdoll's actor stands at the root of the scene` | Unparent the actor. |
| `modes: no bone on joint Hips; the bones are mixamorig:Hips, ...` | Use the rig's full joint names, as the message lists them. |
| The character collapses on the spot | `weight` above 0 with no animated bones. Even `powered` at `power` 1 falls (hips at 0.15 m after 120 ticks). Keep the hips and legs `animated`. |
| The body pops back to standing in one frame | The weight went from 1 to 0 at once. Key it down over 30 to 60 ticks. |
| `invalidEntity("Courier.mixamorig:Spine1")` from `impulse` | The weight is 0, so the bone bodies are kinematic. Raise the weight first, or hit them with a dynamic body. |
| The actor slides away while its upper body reacts | `follow` is true with animated hips. Pass `"follow":false`. |

Full guide: `meridian docs Ragdolls`.
