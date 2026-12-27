# Character controls

Select a skinned actor in Studio and enter Pose mode with **P**. In the inspector choose **Stored pose** for the world clock or **Sequence** for a shot. Open **Character controls → Map character**. In skeleton edit mode the shortcut below Tools takes you there after rest edits.

1. Review the suggested joints. The retargeter's name aliases cover Courier and common side prefixes and suffixes. Empty slots need a manual choice. Enable just the groups you need. An arm takes upper arm, elbow and wrist. A leg takes thigh, knee and foot. Each torso group takes one joint. The order matters. Missing joints, reused slots, zero spans and disconnected chains fail before the scene changes.
2. Apply the mapping. Pick a row to select its bones or click a single joint in the group. The eye hides a group, and the lock keeps visible bones and handles out of the selection. Neither changes animation. Mappings and groups belong to one actor on one clock. They add no bones to the model and leave bind matrices, mesh weights and rest transforms alone.
3. Select a torso control or limb. **Match FK** captures its evaluated pose at the current tick. Rotate or move a single selected joint with the existing gizmo or Bone fields. Use **Key FK** to hold a pose. Mirrored paste uses the same rest-frame corrections and keys active FK groups. Match an IK destination to FK before pasting onto it.
4. On an arm or leg, press **Match IK**. The wrist or foot retains its position, twist and tip orientation. Drag the circle for reach or the square for elbow or knee direction. Enter numerical values in the inspector for depth and tip rotation. Targets and poles are points in the actor's model space, so they follow the actor's scene transform. Out-of-range targets stop at the reach limit.
5. Move the playhead, then **Match FK** to hand the whole evaluated chain back to local rotations at that tick. Each limb has its own mode. Switching captures the current pose. Moving a control at the same tick deliberately edits the captured pose. **Unkey** removes a group key. Clearing the group restores its original animation. Mapping, visibility, locks, matching and each drag are undoable.

Clips, layers, joint tracks, reaches and joint constraints feed the control pass. A group leaves the incoming motion alone until its first key. Afterward its last key holds, with linear point interpolation and quaternion interpolation between keys of the same mode. Mode changes step on whole 60 Hz ticks. Splitting an animated segment may insert a hold at the preceding tick to preserve earlier frames. Solved pose bakes take priority in their range. Sequence controls play above stored controls. A physical ragdoll remains the final authority. Switch to a stored pose or sequence to edit controls while authoring clips.

## Agent example

With Courier loaded as entity `hero`, these commands suggest the slots, configure all complete groups, pose an elbow, match the arm into IK, adjust its pole, then return to FK. Use the same optional `sequence` on each operation for a staged performance.

```jsonl
{"op":"controlRig","entity":"hero","action":"suggest"}
{"op":"controlRig","entity":"hero","action":"setup"}
{"op":"controlKey","entity":"hero","part":"rightArm","mode":"fk","joint":"mixamorig:RightForeArm","rotation":[0.1,0.7,0],"tick":0}
{"op":"controlKey","entity":"hero","part":"rightArm","mode":"ik","tick":12}
{"op":"controlRig","entity":"hero","tick":12}
{"op":"controlKey","entity":"hero","part":"rightArm","mode":"ik","pole":[0.5,1.1,-0.4],"tick":20}
{"op":"controlKey","entity":"hero","part":"rightArm","mode":"fk","tick":26}
{"op":"joints","entity":"hero","tick":26}
```

For a custom setup, pass a complete list of desired groups on setup. Each group needs a part name and an ordered joints array. The optional visible and selectable flags default to true. Existing keys survive unchanged mappings. Clear the group's keys before replacing a keyed mapping.

```jsonl
{"op":"controlRig","entity":"hero","action":"setup","groups":[{"part":"rightArm","joints":["mixamorig:RightArm","mixamorig:RightForeArm","mixamorig:RightHand"]},{"part":"hips","joints":["mixamorig:Hips"]}]}
{"op":"controlKey","entity":"hero","part":"hips","mode":"fk","translation":[0,0.05,0],"tick":32}
{"op":"controlKey","entity":"hero","part":"rightArm","mode":"ik","target":[0.4,1.3,0.2],"rotation":[0,0.1,0],"tick":40}
{"op":"removeControlKey","entity":"hero","part":"rightArm","tick":40}
```

Agent rotation triples are yaw, pitch and roll in radians. IK tip turns are absolute in model space. FK turns and translations are relative to rest. The inspector displays degrees. A control rig can be removed independently from the rest of the pose stack. Renaming a bound joint rewrites its control references. Clear a mapping before deleting any bone it needs.
