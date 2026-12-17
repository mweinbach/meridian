# Player avatar

Read this when the player needs a visible character: a body seen in third person, a shadow in first person, or feet that plant on steps. The avatar is a skinned model, imported or built from shapes, plus an idle and an in-place walk clip.

## How it works

- `avatar` binds a root actor with a skinned `mesh` to the player. The actor's own `position` stays where you put it; the engine draws it at the player's feet, turned to the player's heading.
- `idle` and `walk` are clip names on that model. They must be in place, not moving the hips forward. `walkStride` (default 1.36 m per cycle) sets how fast the walk plays against the ground speed; `run` and `runStride` add a sprint, `air` a jump pose.
- `leftFoot` and `rightFoot` name the foot joints, with the rig's full names. `groundFeet` uses them for two-bone IK so feet meet steps and slopes.
- `yawOffset` defaults to pi, for a model that faces +Z.
- `entity:null` unbinds it.

## A mannequin that walks in third person

This builds a 16-bone mannequin from shapes, so it runs in an empty project. With an imported glTF character, `importAsset` it, then start at `generateClip` with its model key and joint names.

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
{"op":"put","name":"Floor","solid":true,"surface":"stone","position":[0,-0.5,0],"scale":[30,1,30],"color":[0.42,0.44,0.4]}
{"op":"put","name":"Step","solid":true,"position":[0,0.1,-3],"scale":[2,0.2,1],"color":[0.5,0.45,0.4]}
{"op":"generateClip","model":"mannequin","name":"Walk","recipe":{"kind":"walk","speed":1.3}}
{"op":"generateClip","model":"mannequin","name":"Idle","recipe":{"kind":"idle"}}
{"op":"put","name":"Hero","mesh":"mannequin","color":[0.72,0.52,0.38]}
{"op":"avatar","entity":"Hero","idle":"Idle","walk":"Walk","leftFoot":"mixamorig:LeftFoot","rightFoot":"mixamorig:RightFoot","groundFeet":true}
{"op":"view","mode":"thirdPerson","feet":[0,0,0]}
{"op":"step","ticks":60,"move":[0,0,1.3]}
{"op":"assert","path":"/player/feet/2","min":-1.35,"max":-1.25}
{"op":"assert","path":"/player/mode","equals":"thirdPerson"}
{"op":"render","width":640,"height":360,"png":"@renders/avatar-walk.png"}
{"op":"step","ticks":90,"move":[0,0,1.3]}
{"op":"assert","path":"/player/feet/1","min":0.15,"max":0.25}
{"op":"assert","path":"/player/supportID","equals":"Step"}
```

A walk `speed` that matches the `move` speed, here 1.3 m/s, keeps the feet from sliding. `render` with no `viewpoint` in a player mode shows the gameplay camera, behind the shoulder in third person. The player steps up the 0.2 m block.

## Mistakes

| What you see | Cause and fix |
| --- | --- |
| `invalidEntity("Hero")` from `avatar` | One of: a clip name the model lacks, a foot joint name not in the rig (`LeftFoot` instead of `mixamorig:LeftFoot`), an entity without a skinned `mesh`, a `solid`, or an actor with a parent. Check clips with `assetInfo` and joint names with `joints`. |
| The character faces the wrong way | `yawOffset` defaults to pi, for a model whose front faces +Z. Use 0 for a model that faces -Z. |
| Feet slide over the ground | The clip's speed does not match the player's. Set `walkStride` to the metres one clip cycle covers, or generate the clip at the move speed. |

Full guides: `meridian docs Authoring`, `meridian docs GeneratedAnimation`. Clips and retargeting are in the `meridian-animation` skill.
