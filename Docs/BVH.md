# Import a BVH body take

In Studio, select a skinned actor and enter Pose mode. In **Clips**, choose **Import BVH…**. Pick a UTF-8 BVH file, check the match beside each source joint, and open a row to override it or skip it. **Preview take** bakes a temporary clip. Scrub the front and side views, inspect the contact errors and adjust the map, reference, filters or locks. Preview again after edits. **Import clip** adds the preview to the target model's clip library and opens it for editing in one undo step.

The saved document contains ordinary pose curves. The BVH file and the import settings are unnecessary for playback. Trim, retime, layer, export or key the result like any other pose clip.

## Reproduce a landing

With the checkout as the agent workspace, send these commands in order. The [six-frame take](../Tests/Fixtures/Interchange/Landing.bvh) is a synthetic 30 Hz left-leg landing with deliberate foot drift. The interval starts at tick 2 on the project's 60 Hz clock.

~~~jsonl
{"op":"reset","terrain":false}
{"op":"asset","name":"courier","kind":"model","path":"Examples/Models/Courier.gltf"}
{"op":"importBVH","model":"courier","path":"Tests/Fixtures/Interchange/Landing.bvh","preview":true}
{"op":"importBVH","model":"courier","path":"Tests/Fixtures/Interchange/Landing.bvh","name":"Land","locks":[{"foot":"mixamorig:LeftFoot","from":2,"through":8}]}
{"op":"put","name":"Actor","mesh":"courier","position":[0,0,0],"animation":"Land"}
{"op":"editClip","clip":"Land","name":"Contact","trimFrom":2,"trimTo":8}
~~~

Give a project-relative or workspace-relative .bvh path, or put BVH text in the bvh field. A preview lists the source and target joints, matched bones, unmatched names, warnings and any blocking problem. Use bones to override pairs, for example {"WaistMarker":"mixamorig:Hips"}, and ignore to skip source names. Overrides take priority over exact names and unambiguous humanoid aliases. Skipping a helper leaves its motion on its mapped descendants. Duplicate destinations, crossed ancestry, fixed-matrix destinations and empty matches prevent baking.

## Settings

| Field | Default | Effect |
| --- | --- | --- |
| metersPerUnit | 0.01 | Centimeters. Use 1 for meters or 0.0254 for inches. This scales offsets and motion. The target keeps its own limb lengths. |
| up, handedness | y, right | Use z to bring source +Z to +Y. Use left to reflect model depth after changing up. |
| rest | offsets | The hierarchy with all channels zero is the reference. Choose firstFrame for a recorded reference pose that should coincide with the target rest pose. |
| root | travel | Keep displacement from the first root sample. inPlace suppresses horizontal travel at playback. accumulate loops and adds each completed stride. |
| smoothing | 0 | Blend toward neighbouring midpoints over one tick on either side, up to 1. Endpoints stay fixed. Correction is capped at 2 cm of local translation and 5° per joint sample. |
| detectContacts | false | Suggest and solve contacts on mapped left/right legs. The ankle must stay within 4 cm of its lowest sample and move at most 0.30 m/s for six ticks. |
| locks | [] | Manual plants replace detection on the named target foot. Each uses inclusive integer from and through ticks, anchoring ankle position and orientation at landing. Intervals on one foot must be disjoint. |

Time spans cover the intervals between samples, rounded to the nearest project tick with a one-tick minimum. The importer reads each joint's declared channel order, then interpolates orientations on the shortest quaternion arc. Use one motion row per frame, unique joint names and finite values. File limits are 64 MiB, 512 joints, two million source joint samples and two million mapped project samples. The ordinary pose clip and curve limits still apply.

Contact cleanup uses model-space leg IK with a three-tick transition on each side. It can lower the pelvis up to 8 cm. The report compares peak ankle displacement in meters before solving with playback of the reduced keys. Inspect warnings over 1 mm and shorten unreachable locks. Measurements use the travelling frame even for in-place playback. This offline step does not sample scene terrain or apply runtime constraints.
