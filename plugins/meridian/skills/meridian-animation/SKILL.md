---
name: meridian-animation
description: Animate in Meridian. Covers keyframes, property tracks and curves, looping scene animation, property drivers with expressions, generateTrack, skeletons, skinning and weights, shape keys, pose clips, IK, aim, childOf space switching and rig constraints, walk and run cycles, routes with planted feet, retargeting, and baking physics or ragdolls to keys. Use when the user wants something to move, a character rigged, a property driven by an expression or bone angle, walking, waving, reaching or falling, or a rig exported as an animated GLB.
---

# Meridian animation

Animation in Meridian is keys. Every generator writes ordinary tracks and clips that you can edit, retime and save. Read the `meridian` skill first for projects, the render loop and units.

## Which operation for which job

| Job | Operation |
| --- | --- |
| Key one property by hand (position, rotation, color, light, camera, material) | `track`, `trackKey`, check with `sampleTrack` |
| List what a target can animate | `animatable` |
| A loop that runs on the world clock outside any sequence | `sceneLoop`, or `generateTrack` with `loop` and `duration` |
| Waves, noise, flicker, springs, bounces, paths, orbits, look-at, camera framing | `generateTrack` with a `recipe` (field list in [track recipes](references/recipes.md)) |
| Drive a property, shape key or rig joint (`rotX/Y/Z`, `posX/Y/Z`) from an expression, bone angle or distance | `setDriver`, `removeDriver`, `listDrivers`, `evaluateDrivers` |
| A skeleton for a modelled shape | `skeleton`, `editSkeleton` (`mirror` copies `.L` joints to `.R`; `rename` rewrites references by default) |
| Skin a shape to it | `bind`, then `weights` to read and `editWeights` to fix |
| Blend shapes (breathing, bulges, faces) | `shapeKey`, animated on path `shapeKey.<name>` |
| A walk, jog, run, sneak, idle or gesture clip | `generateClip` |
| A character walking a route, over steps, with turns and stops | `generateTravel` |
| Hand-key joints | `poseClip`, `jointKey`, `capturePose` |
| Layers, IK, aim, `childOf`, `copyLocation`, `copyRotation`, `copyScale`, limits, `limitDistance`, `floor`, `followPath`, `splineIK`, `stretchTo`, `dampedTrack` | `poseStack` with `layers` and `constraints`, `setConstraintInverse`, `switchSpace`, then `bakePose` |
| Sample a 3D motion path for an entity or rig joint | `sampleMotionPath` |
| Mirror, trim, retime, loop-match a clip | `mirrorClip`, `editClip`, `convertClip` for imported clips |
| Play one rig's clip on another | `put` with `retarget` |
| Turn a physics take or a ragdoll fall into keys | `bakeMotion` |
| Write the rig and its clips for Blender | `exportAnimatedModel` |

## How animation plays

- Animation changes only what is **presented**. Physics, `world` and colliders never see it. Read the posed result with `presented`, `joints` or `weights` with an `entity`.
- A **sequence** (`cutscene`) has its own clock from tick 0. Its tracks live in `timeline.tracks`, and clips you want it to drive go in `timeline.clips`. `render` with `sequence` and `ticks` plays it on a copy.
- A **scene loop** repeats on the world clock forever. `put` with `animation` also plays on the world clock.
- Position and rotation tracks cannot move an entity that has a collider, or any parent of one. Animate a visual child, or bake the body with `bakeMotion`.
- Rotation is three channels, yaw, pitch and roll, that must share key ticks.
- The rig built below faces **+Z in model space**. Move it along +Z, or turn the entity with `yaw`.

## Recipes

The blocks below run in order as one script in an empty project. They build every rig from shapes, so they need no files. Renders are small. Raise `width`, `height` and add `"backend":"metal"` for final frames.

### A stage, a swinging lantern and a hand-keyed gate

```jsonl
{"op":"environment","sunDirection":[-0.45,0.75,0.5],"fogDensity":0}
{"op":"put","name":"Ground","mesh":"cube","position":[0,-0.05,0],"scale":[40,0.1,40],"color":[0.22,0.23,0.21],"roughness":0.95,"solid":true}
{"op":"shape","name":"rod","kind":"cylinder","radius":0.012,"height":0.6,"segments":8}
{"op":"put","name":"Beam","mesh":"cube","position":[-4,2.25,0],"scale":[1.6,0.1,0.1],"color":[0.25,0.17,0.1]}
{"op":"put","name":"Pivot","mesh":"rod","position":[-4.4,1.9,0],"color":[0.08,0.08,0.08],"metallic":1,"roughness":0.4}
{"op":"put","name":"Lantern","parent":"Pivot","mesh":"sphere","position":[0,-0.42,0],"scale":[0.22,0.3,0.22],"color":[1,0.85,0.6],"emission":[1.6,1.1,0.45],"light":{"position":[0,0,0],"color":[1,0.7,0.35],"intensity":6,"radius":5}}
{"op":"generateTrack","loop":"Sway","duration":120,"target":"entity:Pivot","path":"roll","recipe":{"kind":"wave","amplitude":0.3,"period":2}}
{"op":"generateTrack","loop":"Sway","target":"entity:Lantern","path":"light.intensity","recipe":{"kind":"flicker","amplitude":0.4}}
{"op":"put","name":"Hinge","mesh":"rod","position":[-3.4,0.3,0.6],"color":[0.08,0.08,0.08]}
{"op":"put","name":"Gate","parent":"Hinge","mesh":"cube","position":[0.4,0,0],"scale":[0.8,0.55,0.05],"color":[0.45,0.3,0.18]}
{"op":"cutscene","name":"Yard","timeline":{"duration":120,"cameras":[{"tick":0,"position":[-1.6,1.4,4.2],"target":"Beam","aimOffset":[0.3,-1.2,0],"fovY":0.75}]}}
{"op":"track","sequence":"Yard","target":"entity:Hinge","path":"yaw","channels":[{"keys":[{"tick":20,"value":0,"interpolation":"linear","easing":"easeOut"},{"tick":70,"value":1.4}]}]}
{"op":"trackKey","sequence":"Yard","target":"entity:Hinge","path":"yaw","tick":100,"value":1.2}
{"op":"sampleTrack","sequence":"Yard","target":"entity:Hinge","path":"yaw","from":0,"to":100,"step":25}
{"op":"assert","path":"/animations/Sway/duration","equals":120}
{"op":"render","sequence":"Yard","ticks":30,"width":480,"height":270,"png":"@renders/yard-030.png"}
```

The wave period (2 s) equals the loop's 120 ticks, so the swing repeats without a jump. The gate holds closed until tick 20, eases open by tick 70, then settles back to 1.2 rad. Rotate a parent placed on the hinge line; rotating the panel itself would spin it about its centre. Keep such pivots at scale 1, because a parent's scale also scales its children's offsets.

### A rig built from shapes

```jsonl
{"op":"skeleton","name":"body","skeleton":{"joints":[{"name":"hips","position":[0,0.92,0]},{"name":"spine","parent":"hips","position":[0,0.091,0]},{"name":"chest","parent":"spine","position":[0,0.187,0]},{"name":"head","parent":"chest","position":[0,0.252,0],"tail":[0,0.25,0]},{"name":"upperarm.L","parent":"chest","position":[0.287,0.227,0]},{"name":"forearm.L","parent":"upperarm.L","position":[0.046,-0.285,0]},{"name":"hand.L","parent":"forearm.L","position":[0.008,-0.242,0.042],"tail":[0,-0.15,0]},{"name":"thigh.L","parent":"hips","position":[0.122,-0.015,0]},{"name":"shin.L","parent":"thigh.L","position":[0,-0.395,0]},{"name":"foot.L","parent":"shin.L","position":[0,-0.41,0],"tail":[0,-0.06,0.16]}]}}
{"op":"editSkeleton","skeleton":"body","action":"mirror","joint":"upperarm.L"}
{"op":"editSkeleton","skeleton":"body","action":"mirror","joint":"thigh.L"}
{"op":"shape","name":"headPart","kind":"sweep","segments":12,"spine":[[0,1.42,0],[0,1.5,0],[0,1.56,0.01],[0,1.66,0.02],[0,1.76,0.01],[0,1.8,0]],"radii":[0.05,0.05,0.085,0.105,0.09,0.02]}
{"op":"shape","name":"nose","kind":"sweep","segments":8,"spine":[[0,1.62,0.07],[0,1.615,0.125],[0,1.61,0.14]],"radii":[0.03,0.022,0.01]}
{"op":"shape","name":"legL","kind":"sweep","segments":10,"spine":[[0.11,0.95,0],[0.122,0.88,0],[0.122,0.7,0],[0.122,0.51,0.01],[0.122,0.3,0],[0.122,0.1,0]],"radii":[0.085,0.08,0.07,0.055,0.05,0.04]}
{"op":"shape","name":"footL","kind":"sweep","segments":10,"spine":[[0.122,0.05,-0.06],[0.122,0.045,0.02],[0.122,0.04,0.12],[0.122,0.035,0.17]],"radii":[0.05,0.045,0.04,0.03]}
{"op":"shape","name":"armL","kind":"sweep","segments":10,"spine":[[0.2,1.4,0],[0.287,1.42,0],[0.31,1.28,0],[0.333,1.14,0],[0.34,0.98,0.02],[0.341,0.9,0.04],[0.345,0.79,0.05]],"radii":[0.06,0.058,0.05,0.042,0.038,0.035,0.03]}
{"op":"shape","name":"legR","kind":"sweep","segments":10,"spine":[[-0.11,0.95,0],[-0.122,0.88,0],[-0.122,0.7,0],[-0.122,0.51,0.01],[-0.122,0.3,0],[-0.122,0.1,0]],"radii":[0.085,0.08,0.07,0.055,0.05,0.04]}
{"op":"shape","name":"footR","kind":"sweep","segments":10,"spine":[[-0.122,0.05,-0.06],[-0.122,0.045,0.02],[-0.122,0.04,0.12],[-0.122,0.035,0.17]],"radii":[0.05,0.045,0.04,0.03]}
{"op":"shape","name":"armR","kind":"sweep","segments":10,"spine":[[-0.2,1.4,0],[-0.287,1.42,0],[-0.31,1.28,0],[-0.333,1.14,0],[-0.34,0.98,0.02],[-0.341,0.9,0.04],[-0.345,0.79,0.05]],"radii":[0.06,0.058,0.05,0.042,0.038,0.035,0.03]}
{"op":"shape","name":"figure","kind":"sweep","segments":14,"spine":[[0,0.84,0],[0,0.92,0],[0,1.02,0],[0,1.12,0],[0,1.26,0],[0,1.38,0],[0,1.45,0]],"radii":[0.12,0.15,0.14,0.135,0.16,0.15,0.06],"edits":[{"kind":"boolean","mode":"union","operand":"headPart"},{"kind":"boolean","mode":"union","operand":"nose"},{"kind":"boolean","mode":"union","operand":"legL"},{"kind":"boolean","mode":"union","operand":"footL"},{"kind":"boolean","mode":"union","operand":"armL"},{"kind":"boolean","mode":"union","operand":"legR"},{"kind":"boolean","mode":"union","operand":"footR"},{"kind":"boolean","mode":"union","operand":"armR"}]}
{"op":"bind","name":"walker","shape":"figure","skeleton":"body","weights":"heat","skinning":"dualQuaternion"}
{"op":"assert","path":"/models/walker/jointNames/15","equals":"foot.R"}
```

Joints are rest transforms relative to the parent. A leaf with a `tail` weights as a bone of that length, so give hands, feet and the head one. Blender names (`thigh.L`), Mixamo names (`mixamorig:LeftUpLeg`) and plain English are all recognised by the generators. `bind` is a model asset: draw it with `put` `mesh`. Use `dualQuaternion` skinning; linear skinning pinches twisted joints. The nose is there so you can see which way the head faces.

### A walk cycle with planted feet

```jsonl
{"op":"generateClip","model":"walker","name":"Walk","recipe":{"kind":"walk","speed":1.3}}
{"op":"put","name":"Walker","mesh":"walker","color":[0.72,0.52,0.38],"roughness":0.6,"position":[0,0,-2]}
{"op":"cutscene","name":"Stroll","timeline":{"duration":180,"cameras":[{"tick":0,"position":[4,1.2,0],"target":"Walker","fovY":0.7}],"clips":{"Walker":[{"tick":0,"clip":"Walk"}]}}}
{"op":"generateTrack","sequence":"Stroll","target":"entity:Walker","path":"position","recipe":{"kind":"tween","from":[0,0,-2],"to":[0,0,1.918],"easing":"linear"}}
{"op":"generateTrack","sequence":"Stroll","target":"camera","path":"position","recipe":{"kind":"frame","entity":"Walker","distance":0,"side":3.6,"elevation":0.1}}
{"op":"generateTrack","sequence":"Stroll","target":"camera","path":"aim","recipe":{"kind":"frame","entity":"Walker","height":0.85,"screen":[0.5,0.5]}}
{"op":"weights","binding":"walker","entity":"Walker","sequence":"Stroll","tick":10,"select":{"kind":"nearest","element":"vertex","point":[0.122,0.04,0.12]},"expect":[0.162,0.04,-1.448],"tolerance":0.002}
{"op":"weights","binding":"walker","entity":"Walker","sequence":"Stroll","tick":22,"select":{"kind":"nearest","element":"vertex","point":[0.122,0.04,0.12]},"expect":[0.162,0.04,-1.448],"tolerance":0.002}
{"op":"render","sequence":"Stroll","ticks":8,"width":480,"height":270,"png":"@renders/walk-008.png"}
{"op":"render","sequence":"Stroll","ticks":24,"width":480,"height":270,"png":"@renders/walk-024.png"}
```

The reply to `generateClip` gives `rootSpeed` (1.306 m/s here), `footSlide`, `loopSeam` and `kneeBackwards`. The clip walks in place, so move the entity at exactly `rootSpeed`: 1.306 m/s for 180 ticks is 3.918 m. The two `weights` checks prove the left toe stays on the same spot from tick 10 to 22. Key the clip in `timeline.clips` so it runs on the sequence clock; queries at a sequence tick then see the right pose. `walk`, `jog`, `run` and `sneak` take `speed`, `cadence`, `strideLength`, `stepHeight` and `mood` (`tired`, `proud`, `happy`, `sad`).

### A route with turns and steps

```jsonl
{"op":"put","name":"Step1","mesh":"cube","solid":true,"position":[9,0.085,4.6],"scale":[1.6,0.17,1.2],"color":[0.45,0.45,0.47]}
{"op":"put","name":"Step2","mesh":"cube","solid":true,"position":[9,0.17,5.6],"scale":[1.6,0.34,1.6],"color":[0.45,0.45,0.47]}
{"op":"put","name":"Hiker","mesh":"walker","color":[0.3,0.45,0.7],"roughness":0.6,"position":[6,0,0]}
{"op":"cutscene","name":"Route","timeline":{"duration":60,"cameras":[{"tick":0,"position":[13,2.4,1.5],"target":"Hiker","aimOffset":[0,0.8,0],"fovY":0.55}]}}
{"op":"generateTravel","entity":"Hiker","sequence":"Route","recipe":{"points":[[6,0,0],[6,0,2.5],[9,0,3.2],[9,0.34,5.8]],"speed":1.4}}
{"op":"assert","path":"/cutscenes/Route/duration","min":400,"max":600}
{"op":"render","sequence":"Route","ticks":180,"width":480,"height":270,"png":"@renders/route-180.png"}
{"op":"render","sequence":"Route","ticks":340,"width":480,"height":270,"png":"@renders/route-340.png","viewpoint":{"position":[11.5,0.8,5.2],"lookAt":[9,0.4,5.2],"fovY":0.8}}
```

`generateTravel` plans every footstep, lands feet on `solid` colliders (here the floor and both steps), rounds corners, starts from rest and stops with both feet down. The sequence grows to fit the take: 481 ticks here. Check the reply: `footSlide` per leg and `penetration` should be under a few millimetres, `float` near zero and `kneeBackwards` 0. Use `speeds` (`[[distance, speed], ...]`) to change pace and gait along the route, and `to` instead of `points` to path around obstacles.

### Hand keys, IK and aim

```jsonl
{"op":"generateClip","model":"walker","name":"Hello","recipe":{"kind":"wave","side":"right","count":3}}
{"op":"poseClip","name":"Bow","clip":{"model":"walker","duration":90,"loop":false,"joints":[{"joint":"spine","rotation":[{"keys":[{"tick":0,"value":0},{"tick":30,"value":0},{"tick":90,"value":0}]},{"keys":[{"tick":0,"value":0},{"tick":30,"value":0.5},{"tick":90,"value":0}]},{"keys":[{"tick":0,"value":0},{"tick":30,"value":0},{"tick":90,"value":0}]}]}]}}
{"op":"jointKey","clip":"Bow","joint":"chest","tick":30,"rotation":[0,0.3,0]}
{"op":"put","name":"Fig","mesh":"walker","color":[0.72,0.52,0.38],"roughness":0.6,"position":[-3,0,6]}
{"op":"put","name":"Post","mesh":"cube","position":[-3.45,0.6,6.4],"scale":[0.06,1.2,0.06],"color":[0.25,0.18,0.12]}
{"op":"put","name":"Lamp","mesh":"sphere","position":[-3.45,1.26,6.4],"scale":[0.12,0.12,0.12],"color":[1,0.8,0.5],"emission":[2,1.4,0.6]}
{"op":"cutscene","name":"Reach","timeline":{"duration":120,"cameras":[{"tick":0,"position":[-1.4,1.5,8.6],"target":"Fig","aimOffset":[-0.2,1.1,0],"fovY":0.7}]}}
{"op":"poseStack","entity":"Fig","sequence":"Reach","stack":{"constraints":[{"kind":"chain","root":"upperarm.R","joint":"hand.R","target":{"entity":"Lamp","offset":[0.05,0.02,-0.1]},"pole":{"joint":"chest","offset":[-0.5,-0.6,-0.6]},"influence":{"keys":[{"tick":0,"value":0},{"tick":60,"value":1}]}},{"kind":"aim","joint":"head","target":{"entity":"Lamp"},"influence":{"keys":[{"tick":0,"value":0},{"tick":40,"value":1}]}}]}}
{"op":"weights","binding":"walker","entity":"Fig","sequence":"Reach","tick":90,"select":{"kind":"nearest","element":"vertex","point":[-0.341,0.898,0.042]},"expect":[-3.4,1.28,6.3],"tolerance":0.05}
{"op":"render","sequence":"Reach","ticks":90,"width":400,"height":300,"png":"@renders/reach-090.png"}
{"op":"bakePose","entity":"Fig","sequence":"Reach"}
{"op":"mirrorClip","clip":"Hello","name":"HelloLeft"}
{"op":"editClip","clip":"Bow","retime":1.5}
{"op":"assert","path":"/models/walker/animationDurations/Bow","equals":2.25}
```

- A clip channel set is three curves: yaw, pitch, roll in radians, offsets from rest, all keyed at the same ticks. `jointKey` adds or changes one key without rewriting the clip.
- Signs depend on the joint's rest axes, so test with `joints` before keying a whole clip. On this rig positive pitch tips the spine forward, but on a hanging arm it swings the hand backward: bend an elbow with negative pitch on `forearm.*`.
- A `chain` constraint is IK from `root` to `joint`. The `pole` sets which way the elbow or knee points; a point in the `chest` frame moves with the body. Aim the wrist a little short of the object so the hand does not sink into it. `influence` is a curve, so the reach blends in.
- `bakePose` turns the constraints into ordinary joint keys, for export or hand cleanup.

### Weights and shape keys

```jsonl
{"op":"weights","binding":"walker","select":{"kind":"nearest","element":"vertex","point":[0.2,1.4,0]},"limit":1}
{"op":"editWeights","binding":"walker","edits":[{"kind":"smooth","count":2,"amount":0.5,"select":{"kind":"box","element":"vertex","low":[-0.4,1.3,-0.2],"high":[0.4,1.5,0.2]}},{"kind":"prune","amount":0.02},{"kind":"limit","count":3}]}
{"op":"shapeKey","binding":"walker","action":"set","name":"inhale","edits":[{"kind":"transform","select":{"kind":"nearest","element":"vertex","point":[0,1.26,0.16]},"offset":[0,0.01,0.035],"radius":0.22,"falloff":"smooth"}]}
{"op":"shapeKey","binding":"walker","action":"value","name":"inhale","value":0,"entity":"Fig"}
{"op":"generateTrack","loop":"Breath","duration":240,"target":"entity:Fig","path":"shapeKey.inhale","recipe":{"kind":"wave","amplitude":0.5,"offset":0.5,"period":4}}
{"op":"assert","path":"/entities/Fig/shapeKeys/inhale","equals":0}
```

`weights` lists each selected cage vertex with its joints and weights, so read before you edit. `editWeights` applies all its edits as one change and normalises what it touches. A shape key is an offset of the cage, applied before skinning. The entity must carry a value for the key before a track can drive `shapeKey.<name>`.

### Retargeting a clip to another skeleton

```jsonl
{"op":"skeleton","name":"mixRig","skeleton":{"joints":[{"name":"mixamorig:Hips","position":[0,0.92,0]},{"name":"mixamorig:Spine","parent":"mixamorig:Hips","position":[0,0.091,0]},{"name":"mixamorig:Spine1","parent":"mixamorig:Spine","position":[0,0.187,0]},{"name":"mixamorig:Head","parent":"mixamorig:Spine1","position":[0,0.252,0],"tail":[0,0.25,0]},{"name":"mixamorig:LeftArm","parent":"mixamorig:Spine1","position":[0.287,0.227,0]},{"name":"mixamorig:LeftForeArm","parent":"mixamorig:LeftArm","position":[0.046,-0.285,0]},{"name":"mixamorig:LeftHand","parent":"mixamorig:LeftForeArm","position":[0.008,-0.242,0.042],"tail":[0,-0.15,0]},{"name":"mixamorig:LeftUpLeg","parent":"mixamorig:Hips","position":[0.122,-0.015,0]},{"name":"mixamorig:LeftLeg","parent":"mixamorig:LeftUpLeg","position":[0,-0.395,0]},{"name":"mixamorig:LeftFoot","parent":"mixamorig:LeftLeg","position":[0,-0.41,0],"tail":[0,-0.06,0.16]}]}}
{"op":"editSkeleton","skeleton":"mixRig","action":"mirror","joint":"mixamorig:LeftArm"}
{"op":"editSkeleton","skeleton":"mixRig","action":"mirror","joint":"mixamorig:LeftUpLeg"}
{"op":"bind","name":"twin","shape":"figure","skeleton":"mixRig","skinning":"dualQuaternion"}
{"op":"put","name":"Twin","mesh":"twin","position":[3,0,8],"color":[0.4,0.6,0.35],"retarget":{"source":"walker","clip":"Walk","rootMotion":true}}
{"op":"assert","path":"/entities/Twin/retarget/rootMotion","equals":true}
```

Joints are matched by role (`thigh.L` to `mixamorig:LeftUpLeg`). Pass `bones` (source name to target name) for rigs it cannot match. Without `rootMotion` the hips keep their vertical bob but not their travel or sway, so planted feet stay on the ground. Set `rootMotion: true` to carry the source's travel as well.

### Simulation baked to keys

```jsonl
{"op":"put","name":"Dummy","mesh":"walker","color":[0.72,0.52,0.38],"roughness":0.6,"position":[-8,0,-6]}
{"op":"ragdoll","entity":"Dummy","preset":"humanoid","mass":60,"weight":1,"mode":"limp"}
{"op":"put","name":"Crate","mesh":"cube","body":"dynamic","mass":4,"position":[-6.6,1.6,-5.4],"scale":[0.4,0.4,0.4],"yaw":0.5,"pitch":0.4,"color":[0.6,0.35,0.15]}
{"op":"step","ticks":1}
{"op":"impulse","name":"Dummy.chest","impulse":[0,0,-30]}
{"op":"cutscene","name":"Fall","timeline":{"duration":120,"cameras":[{"tick":0,"position":[-4.4,1.3,-7.4],"target":"Dummy","aimOffset":[0,0.4,-0.6],"fovY":0.75}]}}
{"op":"bakeMotion","sequence":"Fall","ticks":120,"ragdoll":"Dummy","clip":"Fall"}
{"op":"bakeMotion","sequence":"Fall","ticks":120,"bodies":["Crate"]}
{"op":"assert","path":"/entities/Crate/body","exists":false}
{"op":"render","sequence":"Fall","ticks":40,"width":480,"height":270,"png":"@renders/fall-040.png"}
{"op":"exportAnimatedModel","model":"walker"}
```

`bakeMotion` simulates on a copy and writes what happened: the ragdoll becomes the clip `Fall` keyed on the actor, the crate gets position and rotation tracks, and both stop simulating so the take replays exactly. `exportAnimatedModel` writes `@models/walker-animated.glb` with the skin and every authored clip.

## Check the motion

- Read the numbers in each generator's reply before you render. `footSlide` and `penetration` above 0.005 m, any `kneeBackwards`, or `loopSeam` above 0.01 rad means something is wrong.
- Render several ticks from a **fixed** `viewpoint` and compare them side by side. A tracking camera hides sliding feet.
- Look from the side for knees and elbows. They must bend forward and backward respectively, never sideways.
- `joints` with `entity`, `sequence` and `tick` gives world positions. `weights` with `expect` turns a posed position into an assertion.

## Mistakes and fixes

| You see | Cause and fix |
| --- | --- |
| `Tracks move Crate, which carries the collider Crate.` | Transform tracks cannot drive a body. Animate a child without a collider, or use `bakeMotion`. |
| `Rotation channels of entity:X.rotation must share key ticks, interpolation, easing and extrapolation` | Key all three channels at the same ticks. The same rule gives `Pose clip X: <joint>.rotation channels must share key ticks` in clips. |
| `entity:X.rotation conflicts with entity:X.yaw` | Use either `rotation` or `yaw`/`pitch`/`roll` on one target, not both. |
| `needs shape key 'inhale' set on Fig; give the entity a value for it first` | Run `shapeKey` `action: value` with the `entity` before keying `shapeKey.inhale`. |
| `Camera tracks play only inside a sequence` | `target: camera` works only with `sequence`, never `loop`. |
| `Loop Sway has no tracks` | `sceneLoop` refuses an empty loop. Create it with `generateTrack` or `trackKey` plus `duration`. |
| `Give recipe or recipes, not both` | `generateTrack` takes one `recipe`, or a `recipes` list to layer. Put every recipe in `recipes`. |
| `keys[0]: Unexpected field: ease` | The field is `easing`, and it applies only to `linear` keys. |
| `No four legs found; ...` or `A biped walks, jogs, runs or sneaks; gallop needs four legs` | The gait does not fit the rig. Two legs: `walk`, `jog`, `run`, `sneak`. Four: `trot`, `pace`, `canter`, `gallop`. |
| `constraint 0 (chain) names no joint 'hand'` | Use the rig's exact names. `inspect` `/models/<model>/jointNames` lists them. |
| `A mission, trigger, cutscene or joint references Fig` on `remove` | Remove the tracks, stacks or sequence that name it first. |
| `Transform tracks cannot drive a simulated body; bake bodies with release: true` | Leave `release` at its default when baking bodies. |
| Feet skate forward or back | The entity moves at a speed other than the clip's `rootSpeed`, or the tween runs against the model's facing (a moonwalk). Move along +Z for this rig, at `rootSpeed`. |
| `joints` or `weights` at a sequence tick shows a frozen pose | The clip was set with `put` `animation`, which plays on the world clock. Key it in `timeline.clips`. |
| Elbows or knees bend backward | Wrong pitch sign, or a `pole` on the wrong side. Check one key with `joints` first. |
| A loop jumps at its seam | The wave `period` does not divide the loop `duration`. Make them match. |
| The skin pinches or collapses at a twist | `bind` with `"skinning":"dualQuaternion"`. |

## More

`meridian docs AnimationCurves`, `meridian docs Drivers`, `meridian docs Rigging`, `meridian docs PoseAnimation`, `meridian docs GeneratedAnimation` and `meridian docs GeneratedTravel` print the full guides: every curve, driver, recipe, constraint and measurement.
