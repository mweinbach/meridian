# Authored pose animation

Skinned characters can be animated inside Meridian, not only with clips imported from glTF. There are four layers:

- **Pose clips** live in the scene's asset library (`Game.poseClips`, saved as `poseClips`). A clip holds per-joint rotation, translation and scale curves and morph-weight curves. It plays anywhere an imported clip name does: `put.animation`, animation keys, avatar bindings, retarget sources, foot grounding and pose layers.
- **Pose stacks** add layers, joint keys and constraints over an actor's clip. An entity's stack (`Entity.poseStack`) plays on the world clock. A sequence's stack (`Cutscene.poses[id]`) plays on the sequence clock.
- **Constraints** cover N-bone chain IK with a pole and joint limits, aim, copy-transform, limit-rotation, `childOf` (with zero-pop space switching), `copyScale`, `limitLocation`, `limitScale`, `floor`, `followPath`, `splineIK`, `stretchTo`, `dampedTrack`, `limitDistance`, `copyLocation` and `copyRotation`. Each one has a keyable influence.
- **Tools** capture the presented pose as keys, convert an imported clip to an editable one, bake constraints to keys, mirror left and right, retime, trim and loop-match clips, and export everything as GLB.

Curves are the [animation curves](AnimationCurves.md): 60 Hz ticks, `constant`, `linear` or `bezier` keys, easing presets and extrapolation. Rotation is three channels of yaw, pitch and roll that must share key ticks. It is interpolated on the sphere: slerp for linear keys and squad for Bézier keys.

Like property tracks, everything here changes only what is presented and what joint-attached children follow. Physics colliders, `worldEntity` and the gameplay clock never see it.

For mouth cues, blink and gaze, see [Face animation](FaceAnimation.md). The bake lands in this same clip library and can be edited on the same timeline.

## A reach on the example rig

Paste these commands into `.build/release/meridian serve`, run from the repository root. You can also send them over MCP, using each `op` as the tool name. The rig is `Examples/Models/Courier.gltf`, which uses Mixamo joint names.

```jsonl
{"op":"reset","terrain":false}
{"op":"asset","name":"courier","kind":"model","path":"Examples/Models/Courier.gltf"}
{"op":"put","name":"Courier","mesh":"courier","position":[0,0,0]}
{"op":"put","name":"Lamp","mesh":"sphere","position":[0.35,1.25,0.45],"scale":[0.1,0.1,0.1]}
{"op":"poseClip","name":"Point","clip":{"model":"courier","duration":60,"joints":[{"joint":"mixamorig:RightArm","rotation":[{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":0.3}]},{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":0.9}]},{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":0}]}]}]}}
{"op":"put","name":"Courier","animation":"Stride"}
{"op":"poseStack","entity":"Courier","stack":{"layers":[{"clip":"Point","blend":"override","mask":{"include":["mixamorig:RightArm"]}}],"constraints":[{"kind":"aim","joint":"mixamorig:Head","target":{"entity":"Lamp"}}]}}
{"op":"cutscene","name":"Reach","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,1.5,4]}]}}
{"op":"poseStack","entity":"Courier","sequence":"Reach","stack":{"constraints":[{"kind":"chain","joint":"mixamorig:LeftHand","root":"mixamorig:Spine1","target":{"entity":"Lamp"},"pole":{"joint":"mixamorig:Spine1","offset":[0,-1,-1]},"influence":{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":1}]}}]}}
{"op":"joints","entity":"Courier","sequence":"Reach","tick":90}
{"op":"bakePose","entity":"Courier","sequence":"Reach","tolerance":{"rotation":0.003}}
{"op":"joints","entity":"Courier","sequence":"Reach","tick":90}
{"op":"capturePose","entity":"Courier","sequence":"Reach","tick":90,"joints":["mixamorig:LeftArm","mixamorig:LeftForeArm"],"mirror":true,"into":"clip:Point","at":60}
{"op":"convertClip","model":"courier","clip":"Wave","name":"WaveEdit","tolerance":{"rotation":0.004,"translation":0.001}}
{"op":"mirrorClip","clip":"WaveEdit","name":"WaveLeft"}
{"op":"editClip","clip":"WaveLeft","trimFrom":0,"trimTo":30,"retime":1.5,"loopMatch":8}
{"op":"exportAnimatedModel","model":"courier","path":"pose-demo/courier-animated.glb","overwrite":true}
```

What happens:

1. `Point` is an authored clip that raises the right arm over one second.
2. The entity's world-clock stack plays it as an override layer, masked to the right arm's subtree, over the imported `Stride` walk. It also aims the head at the lamp.
3. The `Reach` sequence adds a chain constraint from the chest to the left hand. The influence ramps from 0 to 1 over the first second. The pole is a point in the chest's own frame, so the elbow bends down and back.
4. `joints` at tick 90 reports the left hand's world position as (0.35000020, 1.25000024, 0.45000046). That is the lamp's centre to within 5e-7 m.
5. `bakePose` records the chain as editable override keys on `Spine1`, `LeftArm`, `LeftForeArm` and `LeftHand`. After the bake, the hand reads (0.35000011, 1.25000012, 0.45000044).
6. `capturePose` mirrors the left-arm reach onto the right arm and keys it into `Point` at tick 60.
7. `convertClip` turns the imported 145-tick `Wave` into an editable clip. It keeps 70 rotation and translation keys across 7 joints, down from 146 samples per channel.
8. `mirrorClip` makes a left-handed copy of the converted wave.
9. `editClip` keeps that copy's first 30 ticks, slows it to 45 ticks and eases the last 8 ticks back into the first frame.
10. `exportAnimatedModel` writes a 102 KB GLB. It holds the rig and all four authored clips next to `Wave` and `Stride`.

## Pose clips

`poseClip` with `clip` sets or replaces a clip. With `clip: null` it removes the clip. With neither, it returns the clip. A clip is:

| Field | Meaning |
| --- | --- |
| `model` | Model asset key whose rig the joint names refer to. |
| `duration` | Length in ticks, 1...216000. Keys lie in 0...duration. |
| `loop` | Default true. A clip that does not loop holds its last frame. |
| `joints` | `{joint, rotation?, translation?, scale?}`. Each channel set is three curves. |
| `morphs` | `{node, target, curve}`: a morph weight on a named mesh node, in -100...100. |
| `rootMotion` | `{joint, mode}`. `inPlace` removes the joint's horizontal travel. `accumulate` carries each completed loop's travel forward. |

All channels are offsets from the rest pose:

- **rotation** turns the joint in its own axes, in radians within ±1000.
- **translation** is meters added to the rest offset, in the parent's space, within ±1e4.
- **scale** multiplies the rest scale, in 1e-4...1e4.

Omitted joints and channels stay at rest, so a clip only lists what it moves.

A clip's name must not clash with an imported clip on the same model. Joints driven by a fixed glTF matrix can't be keyed. Editing or removing a clip first re-validates every entity, sequence, route and avatar binding that plays it. Removing a clip that is in use fails. A clip edited under the same name refreshes the pose cache at once.

## Pose stacks

`poseStack` gets, sets or clears (`stack: null`) a stack. Give `sequence` for a sequence's stack. Every stack is evaluated in a fixed order after the base clip, cross-fade and retarget:

1. **Layers**, in order. Each plays a clip with its own `start` tick, `speed`, `offset` seconds and `loop`.
   - `override` (the default) blends towards the clip.
   - `additive` adds the clip's offset from rest.
   - `mask.include` and `mask.exclude` name subtree roots. The deeper one wins.
   - `mask.weights` scales single joints.
   - `weight` is a 0...1 curve on the owner's clock.
2. **Joint keys**, in order: at most one track per joint.
   - An `override` track replaces only its keyed channels.
   - An `additive` track turns, moves and scales on top of the pose below.
3. **Reach tracks** from the sequence, using the sequence's fractional tick for reach weight.
4. **Constraints**, in order, each blended by its `influence` curve.

When an entity has its own stack and also a stack in the active sequence, the entity's stack runs first.

Limits:

- 16 layers;
- 256 joint tracks;
- 64 baked takes, each with up to 256 joint tracks;
- 32 constraints.

Sequence stack keys lie within the sequence's duration.

### Clip strips

Open **Layers** in Studio pose mode. A new strip starts at the playhead and spans one source pass, limited by the end of the sequence. Each row on the ruler shows a layer and its fades. The engine applies the rows from top to bottom. Drag the middle of a strip to move it, including its source origin and weight keys. Drag an edge or type **In** and **Out** to change which owner ticks are visible while keeping the retained frames aligned. Each drag is one undo step.

Click or drag the sequence ruler to preview a tick. **To playhead** places an entire strip there. Use **Source in** and **Source out** to choose part of the clip without changing the library. Adjust **Speed** or **Offset s** to retime or slip that section. Duplicate, mute and reorder strips to compare takes. To crossfade two override strips, overlap them and set **Fade in** on the later layer. Leave the earlier one at full weight through the overlap. Fading both also reveals the base pose.

The diamonds key weight, influence and path offset at the current owner tick. Auto-key uses that same clock. A first key at tick 37 creates a single key at 37. Use the diamond again at another tick to begin interpolating between values.

Right-click a strip or open **Action** next to its range. **Split** creates two independently editable lanes referencing the same clip. The right lane owns the cut tick. Both halves keep source phase, speed, masks and the complete weight curve. A cut inside a fade retains its original slope. **Reuse** places another copy at the playhead on the chosen lane. **Blend into** extends the earlier action through the transition and fades in a later override lane. Put the playhead where the incoming lane should reach its authored weight. Each command is one undo step.

For the same edits via the agent, use `editPoseStrip` with `entity`, optional `sequence`, and zero-based `index`. The destination `lane` is the final index after the operation. These commands split an existing strip spanning ticks 20–80, blend its halves for six ticks and reuse the first action in lane 2. Each lane still references the saved clip.

```json
{"op":"editPoseStrip","entity":"Arm","sequence":"Flex","index":0,"action":"split","tick":40}
{"op":"editPoseStrip","entity":"Arm","sequence":"Flex","index":0,"action":"blend","lane":1,"ticks":6}
{"op":"editPoseStrip","entity":"Arm","sequence":"Flex","index":0,"action":"reuse","lane":2,"tick":85}
```

`trim` sets the visible owner window with `tick` and `through` while pinning the source time. `move` accepts a new `tick`, a destination `lane` or both. `remove` discards one strip. Moving and reusing carry the weight curve and fade positions. The owner must have room for the moved keys. A split stores `endExclusive` on the left and retains `fadeFrom` or `fadeTo` when a cut crosses a fade. Ordinary strips still include both endpoints.

Use the same fields in `poseStack` for entities or sequences. This example uses the arm in [RiggedArm.jsonl](../Examples/RiggedArm.jsonl). The second strip fades a shorter interval of Curl over the first one, then gives control back. Read the stack before replacing it so you keep unrelated tracks and constraints.

```json
{"op":"poseStack","entity":"Arm","sequence":"Flex","stack":{"layers":[{"clip":"Curl","inTick":20,"outTick":80,"loop":false},{"clip":"Curl","inTick":40,"outTick":70,"trimFrom":25,"trimTo":55,"blendIn":6,"blendOut":6,"loop":false}]}}
```

| Fields | Meaning |
| --- | --- |
| `inTick`, `outTick` | First and last active ticks, both inclusive. Supply both integers with in < out. Outside that window the layer contributes nothing. Omit both for the legacy unbounded behavior. |
| `start`, `speed`, `offset` | Source time origin on the owner's clock, multiplier (−16…16), and offset in seconds. Origin defaults to `inTick` for a strip or zero otherwise. An explicit `start` alone never gates a layer. |
| `trimFrom`, `trimTo` | Source ticks, including fractions. Defaults are zero and the clip duration. Keep at least 0.000001 tick. Before wrapping or clamping, the source tick is `trimFrom + (tick - origin) * speed + 60 * offset`. To reverse a one-shot, use negative speed and offset by the retained length in seconds. |
| `loop` | Missing means true, independently on clip and layer. Both must allow looping to wrap at the trimmed end. With looping off, playback holds the nearest end of the trim inside the active window. |
| `blendIn`, `blendOut` | Nonnegative integer fade lengths, default zero. Their sum must fit between the two owner bounds. Each ramp runs linearly between zero at its edge and one at its inner end, multiplying the weight curve before the mask and blend mode. |
| `muted` | True skips this layer and preserves its settings. |

During shutter sampling, the world and sequence clocks include the presentation fraction. Bounds, fades, clip time, joint curves, weights, constraint influence and path offsets all use that time, including when the renderer chooses the nearer integer tick and the fraction is negative.

### Constraints

| Kind | Effect |
| --- | --- |
| `chain` | FABRIK IK from `root` to `joint`, at most 32 links. Bone lengths are kept, and the tip keeps its orientation. `pole` turns each interior joint about the root-to-tip axis towards a point. `limits` clamp each joint's yaw, pitch and roll from rest. When limits are given, the solver runs four solve-and-clamp passes. `iterations` is 1...64, default 16. |
| `aim` | Turns `joint` so its `axis` points at the target. The default axis is whichever local axis points along the model's +Z at rest. With `up`, the twist is kept so that axis stays near world up. |
| `copyTransform` | Copies the target's `position` and `rotation` onto `joint`, or onto the whole entity when no joint is named, as with a prop held in a hand. Set `rotation: false` for copy-location only, or `position: false` for copy-rotation only. Whole-entity copies need an unparented entity without a collider. |
| `limitRotation` | Clamps each listed joint to its `limits`. |
| `childOf` | Parents `joint` (or the whole unparented, non-colliding entity) to `target` using an optional saved `inverse` offset (`{offset?, turn?, scale?}`): `childWorld = parentWorld * inverse`. Optional `position`, `rotation` and `scale` toggles default to `true`. |
| `copyScale` | Copies `target`'s scale onto `joint` or the whole entity. Optional `axes` (`[x, y, z]` booleans, default `[true, true, true]`, at least one `true`). |
| `limitLocation` | Clamps a joint's local translation offset from rest (or a whole entity's local position) with optional `min` and `max` `[x, y, z]` arrays (`min ≤ max`). |
| `limitScale` | Clamps a joint's scale factor from rest (or a whole entity's local scale) with optional `min` and `max` `[x, y, z]` arrays (`> 0`, `min ≤ max`). |
| `floor` | Keeps `joint` or the whole entity on the positive side of a plane through `target` (or world origin when `target` is omitted). `axis` sets the plane normal (`[x, y, z]` or `"+X"`, `"-X"`, `"+Y"`, `"-Y"`, `"+Z"`, `"-Z"`; default `+Y`). Optional `floorOffset` shifts the plane along `axis` (default `0`). |
| `followPath` | Places `joint` or the whole entity along a named `curve` shape asset (`Game.shapes[curve].curve.splines[0]`). `offset` is a keyable normalized arc-length `Curve` (`0...1` when `loop` is `false`, default `0`; any finite value wrapped modulo 1 when `loop: true`). Optional `followCurve` (default `true`) aligns `axis` (default `+Z`) with the spline tangent keeping `up` (default `+Y`) near world up. Optional `target` anchors the spline in another entity's or joint's frame. |
| `splineIK` | Aligns a joint chain ending at `joint` along a named `curve` shape asset. `chainLength` (`1...64`, default `1`) must not exceed the ancestor depth of `joint`. Optional `evenDivisions` (default `false`) spaces joints evenly along arc length instead of using rest bone proportions. `yScaleMode` is `fitCurve` (default), `none` (keep rest length) or `boneOriginal` (keep pre-constraint Y scale). Joint-only. |
| `stretchTo` | Swings `+Y` toward `target` and scales along `+Y` to match distance. Optional `restLength` (`> 0`) defaults to the bone's rest length (or `1` on a whole entity). `volumeMode` is `xz` (default), `x`, `z` or `none`; `volumeVariation` (`0...100`, default `1`) sets the squash-stretch exponent (`ratio^(-v/2)` for `xz`, `ratio^(-v)` for `x`/`z`). Optional `bulgeMin` and `bulgeMax` (`> 0`, `bulgeMin <= bulgeMax`) clamp the bulge factor. |
| `dampedTrack` | Applies the minimal-rotation swing taking `trackAxis` (`+X`, `-X`, `+Y`, `-Y`, `+Z`, `-Z`; default `+Y`) onto the direction to `target`, with a deterministic 180-degree orthogonal fallback and no twist roll. |
| `limitDistance` | Clamps the world-meter distance between `joint` (or the whole entity) and `target` against `distance` (`>= 0`). `limitMode` is `inside` (default), `outside` or `onSurface`. When coincident with `target`, uses a deterministic `+Y` push direction. |
| `copyLocation` | Copies `target`'s translation onto `joint` or the whole entity. Optional `useX`/`useY`/`useZ` (default `true`, at least one `true`), `invertX`/`invertY`/`invertZ` (default `false`), `useOffset` (default `false`; JSON also accepts `offset` as a boolean), and `ownerSpace`/`targetSpace` (`world` default, or `local`). |
| `copyRotation` | Copies `target`'s orientation onto `joint` or the whole entity. Uses the same `useX`/`useY`/`useZ` (pitch/yaw/roll), `invertX`/`invertY`/`invertZ`, `useOffset` (default `false`; JSON also accepts `offset` as a boolean), and `ownerSpace`/`targetSpace` (`world` default, or `local`) controls as `copyLocation`. |

A target, which can also serve as a `pole`, is one of:

- `{entity, joint?}`: another entity, or one of its joints as it is posed.
- `{joint}`: a joint of the actor itself, in model units.
- `{camera: true}`: the presented camera.
- `{offset}` alone: a world point.

`offset` is in meters along the target's axes, ignoring its scale. `turn` adds yaw, pitch and roll in the target's frame, for copied orientation.

Targets follow their own constraints recursively on the same clock. A cup can follow a hand that reaches for a handle that follows a moving door. If an evaluation would need a transform or skeleton already being solved on that path, it skips the request that closes the cycle. For example, querying the cup when the hand also copies the cup skips the hand's request for the cup. Other constraints on the hand still run. The next query starts with a fresh path.

Stacks that follow other entities, the camera or a sequence evaluate on the presentation clock. Removing an entity that a stack targets fails. Renaming one, including through Studio, updates every stack that names it.

## Tools

| Operation | Swift API | Effect |
| --- | --- | --- |
| `joints` | `jointNames(model:)`, `joints(of:sequence:tick:)` | Each joint's name and parent, with its rest transform (local and model space), its current local, model and world transforms, and its current offset from rest. |
| `capturePose` | `capturePose(of:sequence:tick:joints:)` | The presented pose as offsets from rest: the named joints, or every joint off rest. `mirror` swaps sides first. `into` keys the result into a clip or into the world or sequence stack at tick `at`. |
| `jointKey` | `keyPose(_:into:at:channels:interpolation:delete:)` | Sets or deletes one joint's keys in a clip or a stack. Only the given channels are written. |
| `convertClip` | `convertClip(_:model:as:tolerance:)` | Samples a clip at every tick into an authored clip. Douglas-Peucker reduction keeps linear keys within `tolerance`. Joints and morph weights that never leave rest are dropped. |
| `bakePose` | `bakePose(of:sequence:from:through:tolerance:name:joints:replace:)` | Records a named take over an inclusive range. Each joint gets reduced override curves. |
| `poseTake` | `PoseStack.bakeIndex(named:)` | Selects a take and returns its curves. Pass `muted` to toggle playback. |
| `removePoseBake` | `removePoseBake(of:sequence:named:)` | Discards one named take. Omitting its name requires exactly one take. |
| `editPoseStrip` | `PoseStack.editStrip(_:action:at:through:lane:ticks:)` | Split, trim, reuse, move, blend or remove a layer. |
| `mirrorClip` | `mirrorClip(_:as:)`, `mirroredPose(_:model:)` | Swaps left and right joint names: `Left`/`Right`, `.L`/`.R`, `_L`/`_R`, `L_`/`R_` and the like. Each key is reflected across the model's YZ plane. |
| `editClip` | `PoseClip.trimmed(from:through:)`, `retimed(by:)`, `loopMatched(blend:)` | Trims the clip, retimes it, then eases its end into its first frame. |
| `exportAnimatedModel` | `exportAnimatedModel(_:assetRoot:clips:)` | Writes a GLB that Blender and other tools can read. |
| `setConstraintInverse` | `setConstraintInverse(on:sequence:index:tick:keyInfluence:)` | Computes and stores `parentWorld⁻¹ * childWorld` on a `childOf` constraint (excluding that constraint while capturing) so enabling it causes zero pop. |
| `switchSpace` | `switchSpace(on:sequence:to:joint:tick:keyInfluence:)` | Switches the active `childOf` parent at `tick` with zero pop, optionally keying competing `childOf` influences on `tick - 1` and `tick` with `constant` interpolation. |
| `sampleMotionPath` | `sampleMotionPath(entity:joint:startTick:endTick:step:sequence:)` | Read-only. Samples an entity's or joint's world trajectory (`tick`, `time`, `position`, `velocity`, `isKeyframe`) on a forked copy without mutating the scene. Requires `step >= 1`, `endTick >= startTick`, and at most 4,096 samples. |
| (Swift API / Studio) | `sampleOnionSkin(entity:offsets:tick:sequence:)` | Samples ghosted skeleton bone segments at signed tick offsets (at most 16) relative to `tick` on a forked copy without mutating the scene. |

### Baking part of a performance

For example, run [RiggedArm](../Examples/RiggedArm.jsonl) through the Flex sequence setup, then run [the range bake](../Examples/RiggedArmBake.jsonl) in the same session. The second example replaces the clip layer with a chain and records ticks 10 through 50. Compare the forearm at ticks 0, 30 and 90 before and after baking. Moving the target later affects ticks 0 and 90 immediately. Tick 30 keeps the solved keys.

Open **Constraints → Bake to keys** in Studio. Enter a name, both endpoint ticks and optionally select **Selected bones only**. Click a take’s name to select its bones and sequence keys. Use its speaker button to compare against the live solve. The menu replaces just that take from the current live motion or removes it. Studio keeps each take’s curves on separate sequence rows, including repeated corrections of the same hand.

Each take owns just its listed joints on its owner’s clock. Ranges are closed, including a one-tick range. On the same stack a joint can have only one owner at any tick, even a shared endpoint. Muting reserves the range. Simultaneous edits of different limbs are allowed. The original actions, keys and constraints stay stored. A solver that only writes owned joints pauses. A mixed chain solves its free joints, then the take overrides the owned local offsets. Whole-entity constraints stay live. World overrides precede live sequence constraints and sequence takes.

`bakePose` defaults to all constrained joints. Pass exact joint names to include just one limb or to capture FK motion. A missing name generates Bake, Bake 2 and so on. With `replace:true`, the named take is excluded from sampling and its old range and joints are reused unless supplied. Overlap conflicts fail before storing the result. Bone edits and `jointKey` go to the active take for that joint and time. Outside it, or when muted, edits go to the source. Supplying `take` to `jointKey` requires an exact active owner.

For example, after the Flex setup, record two corrections and leave the second one live.

```json
{"op":"bakePose","entity":"Arm","sequence":"Flex","name":"Grip","from":10,"to":25}
{"op":"bakePose","entity":"Arm","sequence":"Flex","name":"Release","from":40,"to":50}
{"op":"poseTake","entity":"Arm","sequence":"Flex","name":"Release","muted":true}
{"op":"bakePose","entity":"Arm","sequence":"Flex","name":"Grip","replace":true}
{"op":"removePoseBake","entity":"Arm","sequence":"Flex","name":"Grip"}
```

`poseStack` reads the ordered `bakes` array. A single default take retains the `bake` field for existing clients. Old unnamed single-bake documents keep their original full-stack solver behavior, including their closed endpoints. The two fields are mutually exclusive.

How the tools work:

- **Key reduction.** Tolerances are rotation in radians (default 0.002), translation in meters (0.0005), a scale ratio (0.001) and a morph weight (0.001). Every dropped sample stays within its bound, because linear keys evaluate exactly as the reduction measured them.
- **Mirroring** is exact for any rig whose parents mirror to parents. For joint j and its mirror m, C = (S Wⱼ S)⁻¹ Wₘ, where S flips x and W is the rest orientation in model space. A turn δ in j's axes becomes C⁻¹ (S δ S) C in m's axes. Translations map through the parent's C. Mirroring twice returns the original clip.
- **Trimming** inserts keys at both ends, so the motion inside is unchanged.
- **Retiming** scales keys and their handles.
- **Loop matching** offsets the keys in the last `blend` ticks by a smoothstep share of the end-to-start gap. Rotation does this on the sphere.
- **Export** keeps the source file's meshes, skins, materials, imported clips and extensions as written. Images and external buffers are embedded. Authored clips are appended as glTF animations sampled at 60 Hz: absolute local TRS and morph weights with LINEAR interpolation. Tests re-import the file through Meridian's own glTF loader and compare poses.

## Space switching, path following and floor constraints

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"Hand","mesh":"cube","position":[0,1,0]}
{"op":"put","name":"Table","mesh":"cube","position":[2,0.5,0]}
{"op":"put","name":"Cup","mesh":"sphere","position":[0.2,1.1,0.1]}
{"op":"cutscene","name":"Pass","timeline":{"duration":90,"cameras":[{"tick":0,"position":[0,2,5]}],"tracks":[{"target":"entity:Hand","path":"position","channels":[{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":2,"interpolation":"linear"},{"tick":90,"value":0}]},{"keys":[{"tick":0,"value":1}]},{"keys":[{"tick":0,"value":0}]}]}]}}
{"op":"poseStack","entity":"Cup","sequence":"Pass","stack":{"constraints":[{"kind":"childOf","target":{"entity":"Hand"},"influence":{"keys":[{"tick":0,"value":0,"interpolation":"constant"}]}},{"kind":"childOf","target":{"entity":"Table"},"influence":{"keys":[{"tick":0,"value":0,"interpolation":"constant"}]}}]}}
{"op":"switchSpace","entity":"Cup","sequence":"Pass","index":0,"tick":30}
{"op":"switchSpace","entity":"Cup","sequence":"Pass","index":1,"tick":60}
{"op":"shape","name":"Rail","kind":"curve","curve":{"splines":[{"kind":"poly","points":[[0,0,0],[4,0,0]]}],"bevel":{"radius":0.02}}}
{"op":"put","name":"Orb","mesh":"sphere","position":[0,0,0]}
{"op":"poseStack","entity":"Orb","stack":{"constraints":[{"kind":"followPath","curve":"Rail","offset":{"keys":[{"tick":0,"value":0.5}]}}]}}
{"op":"put","name":"Ball","mesh":"sphere","position":[0,-2,0]}
{"op":"poseStack","entity":"Ball","stack":{"constraints":[{"kind":"floor","axis":"+Y","floorOffset":0.5}]}}
{"op":"presented","name":"Orb"}
{"op":"presented","name":"Ball"}
```

`Cup` switches from world space to `Hand` at tick 30 and from `Hand` to `Table` at tick 60 with `worldBefore` matching `worldAfter` (zero pop). `Orb` sits at the midpoint `[2, 0, 0]` of `Rail`, and `Ball` is clamped up to `y = 0.5`.

In Studio, `PoseConstraintPanel` exposes **Set Inverse** and **Switch Space Here** buttons on every `childOf` constraint calling the exact same `Game` methods. Note that editing a sequence's pose stack via `setConstraintInverse` or `switchSpace` delegates to `setPoseStack` / `setCutscene`, which stops active playback of that sequence if it was playing.

## Extended constraints, motion paths and onion skinning

```jsonl
{"op":"reset","terrain":false}
{"op":"asset","name":"courier","kind":"model","path":"Examples/Models/Courier.gltf"}
{"op":"put","name":"Courier","mesh":"courier","position":[0,0,0]}
{"op":"put","name":"Goal","mesh":"sphere","position":[2,0,0]}
{"op":"put","name":"Anchor","mesh":"cube","position":[0,0,0]}
{"op":"put","name":"Follower","mesh":"cube","position":[0,3,0]}
{"op":"poseStack","entity":"Follower","stack":{"constraints":[{"kind":"copyLocation","target":{"entity":"Goal"},"useX":true,"useY":false,"useZ":false,"invertX":true,"useOffset":false},{"kind":"limitDistance","target":{"entity":"Anchor"},"distance":2,"limitMode":"inside"}]}}
{"op":"presented","name":"Follower"}
{"op":"shape","name":"ArmArc","kind":"curve","curve":{"splines":[{"kind":"poly","points":[[0,1.2,0],[0.3,1.5,0.2],[0.7,1.4,0.4]]}],"bevel":{"radius":0.01}}}
{"op":"poseStack","entity":"Courier","stack":{"constraints":[{"kind":"splineIK","joint":"mixamorig:RightHand","curve":"ArmArc","chainLength":3,"evenDivisions":true,"yScaleMode":"fitCurve"}]}}
{"op":"bakePose","entity":"Courier","from":0,"to":0}
{"op":"cutscene","name":"Slide","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,2,6]}],"tracks":[{"target":"entity:Goal","path":"position","channels":[{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":6,"interpolation":"linear"}]},{"keys":[{"tick":0,"value":0}]},{"keys":[{"tick":0,"value":0}]}]}]}}
{"op":"sampleMotionPath","entity":"Goal","sequence":"Slide","startTick":0,"endTick":60,"step":15}
```

`Follower` copies the negated X of `Goal` (`-2`), keeps its Y (`3`), and is clamped inside radius `2` of `Anchor`. `Courier`'s right arm (`RightArm`, `RightForeArm`, `RightHand`) fits `ArmArc` and bakes cleanly into joint tracks. `sampleMotionPath` returns 5 deterministic samples at ticks `0, 15, 30, 45, 60` with constant velocity `[6, 0, 0]` m/s and `isKeyframe: true` at ticks `0` and `60`.

In Studio, `PoseBar` and `TimelinePanel` include compact session-only toggles for **Motion Path** (projected trajectory, cyan before and amber after the playhead, with diamond markers on keyframes) and **Onion Skin** (wireframe ghost skeletons, cyan before and green after, fading with distance), plus a popover for before/after range and tick step.

## Limits and performance

- `sampleMotionPath` caps requests at 4,096 samples (`(endTick - startTick) / step + 1`) and `sampleOnionSkin` caps at 16 offsets; both fork `Game` so the live scene and pose caches are untouched.
- `splineIK` requires `chainLength` in `1...64` within the joint's available ancestors, and `yScaleMode` scales along the bone's local `+Y` axis.
- `copyLocation` and `copyRotation` use `useOffset` in the MCP schema so `offset` remains strictly the `followPath` `Curve`; raw JSON also accepts a boolean `offset` for those two kinds.
- In Swift calls against optional `volumeMode` or `yScaleMode`, write `StretchVolumeMode.none` or `SplineYScaleMode.none` explicitly so Swift does not resolve `.none` to `Optional.none` (`nil`).
- **Measured release speed (Apple silicon):** `0.0180 ms/eval` for a 4-constraint joint stack (`splineIK` + `dampedTrack` + `stretchTo` + `limitDistance`, 500 evaluations in `PoseConstraintSixNewTests.testExtendedConstraintsReleaseSpeedBenchmark`); `0.218 ms` per 121-sample forked rig-joint motion path (20 runs in `MotionPathTests.testMotionPathReleaseSpeedBenchmark`).

## For a Studio pose mode

A pose editor needs only the public `Game` API:

- **Read the rig:** `jointNames(model:)` and `joints(of:sequence:tick:)`.
- **Pose with FK:** `keyPose([joint: JointOffset], into: .stack(entity:sequence:), at:)` for scene or sequence keys, or `.clip(name)` for a clip.
- **Edit clips:** `setPoseClip(_:named:)`, `poseClips`, and the `PoseClip` methods `trimmed`, `retimed` and `loopMatched`.
- **Rig controls:** `setPoseStack(_:on:)` and `setPoseStack(_:on:in:)`, with `PoseConstraint` values for IK handles, aim and props.
- **Bake and capture:** `capturePose`, `bakePose`, `mirroredPose`, `mirrorClip` and `convertClip`.
- **Export:** `exportAnimatedModel(_:assetRoot:clips:)`.

`JointOffset.rotation` is yaw, pitch and roll in the entity convention, so a gizmo can reuse the entity rotation widgets.

## Saved scenes

`poseClips`, `Entity.poseStack` and `Cutscene.poses` are optional. Scenes without them load and play exactly as before.

On load:

- clips install after models;
- clips and stacks are validated against their rigs;
- references to other entities are checked once every entity exists.
