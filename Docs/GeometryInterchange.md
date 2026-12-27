# FBX and Alembic

Studio's File menu offers **Import FBX…**, **Import Alembic…**, **Export FBX Snapshot…**, **Export Animated FBX…** and **Export Alembic…**. An import creates one entity and one project model. The inspector's mesh key points to the complete model, including its parts. Give the import a fresh name. If you attach it to a selected entity, the imported coordinates are local to that parent. Leave the parent unset to preserve world placement.

The same operations are available to the CLI, JSONL scripts and MCP. Run [GeometryInterchange.jsonl](../Examples/GeometryInterchange.jsonl) in a fresh workspace. It exports a buoy as a static pose and a falling mesh, then opens both in a second project.

```sh
.build/debug/meridian run Examples/GeometryInterchange.jsonl --workspace "$(mktemp -d)"
```

## FBX

```jsonl
{"op":"importFBX","source":"Incoming/robot.fbx","name":"Robot","clip":"Walk"}
{"op":"exportFBX","root":"Robot","path":"@builds/pose.fbx"}
{"op":"exportFBX","mode":"animated","root":"Robot","path":"@builds/library.fbx"}
{"op":"exportFBX","mode":"animated","root":"Robot","clip":"Walk","path":"@builds/walk.fbx"}
{"op":"exportFBX","mode":"animated","ticks":120,"stride":2,"path":"@builds/scene.fbx"}
```

The importer reads ASCII and binary FBX. It converts authored axes and units to right-handed Y-up metres. A missing unit declaration uses FBX's conventional centimetres. Pivots, geometric offsets, parent scale inheritance and mesh instances become nodes inside a single self-contained GLB. The import writes it to the project's models folder as `Robot/Model.glb` and registers the key `Robot/Model`. The source FBX can move after import. A parent, if supplied, must already exist. An unused name and an unoccupied destination file are required.

* Polygons are triangulated by material slot. Parts carry the original node and material names, normals, the first UV set, base color, opacity, metalness and roughness. Embed a PNG or JPEG in the base color slot for a portable image. External files are never opened by the FBX reader. Extra maps and omitted resources appear in the warnings. JPEG decoding follows the platform capabilities of the existing model loader.
* Linear and rigid clusters become joint palettes with inverse bind matrices. All joint influences travel in sets of four and are normalized together. Multiple skins on a mesh, non-linear skinning, unweighted points and vertex caches are rejected.
* Blend channels become named morph targets. Sparse point deltas fan out across split UV and material corners. Import preserves the default weights and samples each take's animated weights. Progressive channels become individual targets with interpolated weights. External textures are reported and left unopened.
* Transform takes retain their own time origin. ufbx evaluates pivot and Euler conventions and bakes local translation, quaternion and scale tracks, resampling nonlinear curves at 60 Hz. Choose a take by name or omit `clip` for the first. Imports play in a loop. The result includes available clip names, durations in seconds, joints, triangle and part counts, material names, generated path and warnings.
* **Export FBX Snapshot…** remains the default for `exportFBX`. It writes the current visible world-space pose, with skin and deformation baked, and omits maps and motion.
* **Export Animated FBX…** or `Game.exportAnimatedFBX` writes ASCII 7.4 in metre units, Y up. It keeps actor and model node hierarchies, rest transforms, skin clusters, joint bind matrices, morph offsets and a portable base color PNG with a relative reference. A static model with no takes still has its hierarchy. When using a subtree, its top transform includes the placement of ancestors outside the export.
* In Studio leave **Bake scene performance** off to export all model takes or type one take name. An empty range in animated mode exports model clips, including authored clips. Models sharing a clip name play together. Shorter clips hold their last pose. Models without that take keep their rest pose. Use a selected subtree to isolate an actor. Turn the bake on to capture the staged performance, including actor placement, joint constraints, poses and morph controls. Choose the current state with a tick count, or select a sequence to start at tick zero. The final sample is included. Agent arguments `ticks` and `sequence` select scene sampling and cannot be combined with `clip`.
* Animation is sampled at 60 Hz by default. A larger `stride` drops intermediate keys. Local translations, unwrapped XYZ angles, scale and shape percentages are linear between samples. Rigs and shapes remain editable. Source control curves, constraints, camera and audio tracks, material animation, visibility switching and layered maps are outside this exchange. Dual quaternion rigs use linear skinning. Use Alembic for vertex simulation. The export result includes take names, sample count, combined duration and warnings. The geometry and animation budgets are 8M corners and 8M sampled scalar values.

## Alembic

```jsonl
{"op":"exportAlembic","root":"Robot","path":"@builds/walk.abc","ticks":120,"stride":2}
{"op":"importAlembic","source":"@builds/walk.abc","name":"WalkCache"}
```

Export writes an Ogawa 1 archive of world-space PolyMesh objects in Y-up metres. Each track carries positions, normals, bounds, polygon indices, counts and UVs. Constant connectivity and UVs use one sample. Positions, connectivity and UVs may all change at once. Wall pieces and their released debris share a path through a fracture. Other visible objects must maintain stable part identities. Materials, rigs, cameras, lights, arbitrary properties, simulation state and velocities are omitted. `ticks` counts 60 Hz steps after the initial pose. A final partial stride still writes the end pose. With `sequence` the named cutscene plays from its start on a private copy. Without a range or sequence the export is one still. Simulation never advances the displayed game.

Import copies the original `.abc` into the project and reads nested PolyMesh objects and parent Xform stacks. The reader combines sample times from points, polygon counts, indices, normals, UV values, UV indices and transforms. Indexed vertex and face-varying UVs can move independently. Missing normals are rebuilt. Author Y-up metres and leave world-space caches at the origin. The `Alembic` clip interpolates positions, normals and UVs within compatible spans. A change in point count, polygon boundaries, point order, handedness or UV indexing holds the old mesh until the new sample. This also applies during fades. Each cut is reported. The entity holds the final frame by default. Entity and sequence clips can change the speed, offset and looping.

HDF5, projective transforms, animated inheritance and changing operation stacks are unsupported. Non-PolyMesh geometry is reported and omitted from mixed files. A file without polygon geometry is rejected. The cache ignores materials, visibility and arbitrary attributes. Cache import is eager, with an 8,388,608 sampled corner budget across tracks, at most 512 corners per face and 24 hours per take. Export shares that corner budget. A short range or a larger stride keeps cloth and character bakes small. Both imports limit source files to 512 MiB and resolve saved project paths using `SceneAsset.resolve`.

## Implementation and interoperability checks

### Optional independent checks

1. Import [the hand-authored shape](../Tests/Fixtures/Interchange/smile.fbx) in Studio and export the selected entity with **Export Animated FBX…**, leaving scene baking off. In an ASCII FBX reader such as Assimp, inspect the `Speak` take, 0–1 seconds. The actor has a `Handle` parent and a `Smile` shape. At rest the right corner is at (4, 1.5, 0) metres. At 0, 0.5 and 0.75 seconds its Y is 1, 2 and 2.5 metres. For an independent skin check export a rig the same way and use `assimp info character.fbx -v` to inspect the joint tree and animation stacks. Tools with binary-only FBX support need ASCII conversion.
2. Export a cloth or fractured wall to Alembic at stride 1. With the Alembic SDK tools use `abcls -a cloth.abc` and `abcecho cloth.abc` to inspect sampled `.faceCounts`, `.faceIndices`, `P`, `N` and `uv`. For each sample the sum of polygon counts must equal the corner index count, every index must reference a current point and vertex UV count must equal point count. Scrub across the fracture in a DCC Alembic reader with frame blending disabled. Check the last intact frame and the first broken frame. In Meridian, also inspect a fractional time across the cut and verify the outgoing mesh holds.

[AlembicTopologyTests](../Tests/MeridianTests/AlembicTopologyTests.swift) builds independent face-varying data and exercises the real Ogawa bake, reload and rebake. The FBX coverage compares joint deformation against the independent Maya input at rest and at a subframe, then checks sparse morph weights against the hand-authored triangle.

FBX decoding uses [ufbx 0.23.1](https://github.com/ufbx/ufbx/tree/v0.23.1), vendored as C under its [MIT option](../Sources/CUFBX/LICENSE). It is compiled by SwiftPM, with no Autodesk SDK, external-file callbacks or system installation. FBX writing and the bounded Ogawa PolyMesh reader/writer are Swift. The latter follows [Alembic’s Ogawa layout](https://github.com/alembic/alembic/tree/1.8.8/lib/Alembic/AbcCoreOgawa) and [PolyMesh schema](https://github.com/alembic/alembic/blob/1.8.8/lib/Alembic/AbcGeom/OPolyMesh.cpp). No Alembic SDK, HDF5, DCC, Python, package manager or subprocess is a runtime dependency. Studio is macOS only. The engine and agent use the portable implementation.

[GeometryInterchangeTests](../Tests/MeridianTests/GeometryInterchangeTests.swift) uses [third-party inputs](../Tests/Fixtures/Interchange/README.md) as well as export/reload cases and corruption checks. [InterchangeCommandTests](../Tests/MeridianAgentTests/InterchangeCommandTests.swift) drives the same session as the CLI. With the Alembic command-line tools available, inspect the example's `Stage/Builds/fall.abc` with `abcecho` and `abcls -a`. Check for PolyMesh, the P and N channels, 11 samples spanning 0 to 0.5 s, and unchanged face indices. To inspect the FBX snapshot in another application use an ASCII-capable reader such as Assimp. Some applications only accept binary FBX.
