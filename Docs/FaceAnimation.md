# Face animation

A character owns a reusable `faceMap`. A take writes ordinary morph and joint keys to a named skeletal clip at 60 Hz. The scene keeps the map on the entity and the editable curves in `poseClips`. The source JSON and the optional guide recording are unnecessary for runtime playback. Clips are shared, so duplicate a performance before giving another actor a different line.

## Studio

1. Select a skinned character, enter Pose mode, open Clips and select an authored body performance. Convert an imported animation or make a new clip if needed. Duplicate the clip before a new version. For the two-line example, allow at least 126 ticks and turn off looping.
2. Open **Face**. Enter a control name and use **Bind** to choose a named shape key, mesh node plus target, or a jaw or eye joint and axis. Adjust gain in morph weights or radians. Repeat a name for a compound expression. For example, bind `blink` to both lids and `look` to both eyes' yaw. Use a negative gain to reverse a control. Copy another character's map when the targets match.
3. **Import take…** reads [a two-line example](../Examples/FaceDialogue.json) with hand-authored mouth cues for “Mama” and “Uma”, a pause, a blink, a glance and a smile. Map `M`, `AA`, `OO`, `blink`, `look` and `smile` to the model's real outputs. There is no bundled voice. Missing inputs appear below the controls. If Studio reports a shape override, release that value first. An existing property track or driver may also need editing.
4. Adjust offset, blend, smoothing and gain, then **Bake**. The clip opens at the start of the take. Select a registered dialogue stem, set its start tick relative to the clip and **Play with dialogue**. The guide follows the clip transport and stays local to this preview. Place the actual recording on the project's regular audio timeline for the final mix. If the guide and timing JSON share time zero, use the same signed offset for both.
5. Select any expression. **Key** inserts the amount at the playhead. **Blink** puts a short close/open pulse on the selected control. Use negative amounts for signed gaze. Refine, retime or delete morph and joint keys on the normal clip timeline. Each mapping edit and bake is undoable. Save and reopen the project normally. A portable copy needs the project model and any sound assets used by the scene.
6. For an unaligned dialogue recording, bind `jawOpen` and load the level preview. It follows stereo RMS loudness only. It cannot recognize sounds or distinguish vowel shapes. Use an isolated speech stem and check pauses by hand.

## Agent

Given a rigged actor `Ada` displaying model `actor` and an authored clip `Reply`, inspect available outputs first. Replace the illustrative names with those on that actor.

```jsonl
{"op":"faceMap","entity":"Ada"}
{"op":"faceMap","entity":"Ada","bindings":[{"control":"AA","shape":"mouthOpen"},{"control":"AA","joint":"Jaw","axis":"pitch","gain":0.32},{"control":"M","shape":"lipsTogether"},{"control":"OO","shape":"round"},{"control":"blink","shape":"blink.L"},{"control":"blink","shape":"blink.R"},{"control":"look","joint":"Eye.L","axis":"yaw","gain":0.4},{"control":"look","joint":"Eye.R","axis":"yaw","gain":0.4},{"control":"smile","shape":"smile"}]}
{"op":"faceTake","entity":"Ada","clip":"Reply","path":"Examples/FaceDialogue.json","preview":true}
{"op":"faceTake","entity":"Ada","clip":"Reply","path":"Examples/FaceDialogue.json"}
{"op":"faceTake","entity":"Ada","clip":"Reply","take":{"offset":88,"samples":[{"time":0,"weights":{"smile":0.62}}]}}
{"op":"poseClip","name":"Reply"}
```

- A shape binding drives every mesh carrying that shape name. An explicit `{"control":"OO","node":"Head","target":3}` selects one zero-based index, including an unnamed target on a named node. Use the named form for changing rigs. A joint binding takes yaw, pitch or roll in the joint's local axes. Gains add for controls sharing one output. Morph weights respect bound key ranges. Fixed entity shape overrides take priority in playback, so a take touching one fails before editing.
- Omit bindings to inspect the actor's mapping, targets, joint names and entity overrides. Set `bindings: []` to clear. Use the returned array on another actor to transfer the map. New targets must resolve on its rig.
- Give exactly one source per `faceTake`. Use an inline `take`, a project-relative JSON `path`, or `"envelope":"DialogueAssetKey"` to drive a mapped `jawOpen` from levels. The take settings can also be overridden at the command level. Preview returns the proposed clip without changing the library. Inspect the receipt for driven controls and unmapped labels. Invalid input, no mapped controls and takes entirely outside the clip fail atomically.
- Use `poseClip` to get the original before baking. Send it back in `clip` to undo the pass, or restore the previous `faceMap` bindings to undo a map edit. Use the usual `save` and `load` commands. GLB export carries motion, while the editable mapping belongs to the scene.

## Input format and timing

Both streams use **seconds from source zero**. Labels are case-sensitive. The optional take settings use **60 Hz clip ticks**.

- `cues` contains ordered, non-overlapping `{start,end,control,strength?}` intervals. Supply phoneme names directly, or label visemes, the mouth shapes shared by similar sounds. Cue strength is 0…1. `sil` and gaps release speech to rest. Adjacent mapped intervals crossfade over at most two times `blend` ticks, bounded by each interval's length. `blend` defaults to 2. Zero gives hard changes at simulation ticks.
- `samples` contains strictly increasing `{time,weights}` frames. Values run from −1 to 1. Each label interpolates between its own samples. Key zero explicitly for neutral. A label absent from the entire take leaves that output alone unless another mapped control drives it. Use separate names for speech and sampled expressions. A single frame places an expression key.
- `offset` delays the take by that many ticks. Negative values trim the head. `strength` multiplies activation by 0…2. `smoothing` averages over up to 12 ticks on either side of each sample. Both ends are cropped to the clip without extending, wrapping or retiming the body.
- Baking replaces the mapped output in its source interval, adding one guard tick to either side to preserve adjacent dialogue. Other curves, body translations, root motion and clip settings remain in place. Reimporting the same interval overwrites manual corrections within that interval. Rotations use synchronized keys and share orientation interpolation. The normal 4,096-key limit applies per curve. Split a long, noisy recording if necessary.
