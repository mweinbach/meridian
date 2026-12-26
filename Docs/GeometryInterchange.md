# FBX and Alembic

Use **Import FBX…**, **Import Alembic…**, **Export FBX Snapshot…** or **Export Alembic…** beside USD in the Studio File menu. An import creates one entity and one project model. The inspector's mesh key points to the complete model, including its parts. Give the import a fresh name. If you attach it to a selected entity, the imported coordinates are local to that parent. Leave the parent unset to preserve world placement.

The same operations are available to the CLI, JSONL scripts and MCP. Run [GeometryInterchange.jsonl](../Examples/GeometryInterchange.jsonl) in a fresh workspace. It exports a buoy as a static pose and a falling mesh, then opens both in a second project.

```sh
.build/debug/meridian run Examples/GeometryInterchange.jsonl --workspace "$(mktemp -d)"
```

## FBX

```jsonl
{"op":"importFBX","source":"Incoming/robot.fbx","name":"Robot","clip":"Walk"}
{"op":"exportFBX","root":"Robot","path":"@builds/pose.fbx"}
```

The importer reads ASCII and binary FBX. It converts authored axes and units to right-handed Y-up metres. A missing unit declaration uses FBX's conventional centimetres. Pivots, geometric offsets, parent scale inheritance and mesh instances become nodes inside a single self-contained GLB. The import writes it to the project's models folder as `Robot/Model.glb` and registers the key `Robot/Model`. The source FBX can move after import. A parent, if supplied, must already exist. An unused name and an unoccupied destination file are required.

* Polygons are triangulated by material slot. Parts carry the original node and material names, normals, the first UV set, base color, opacity, metalness and roughness. Embed a PNG or JPEG in the base color slot for a portable image. External files are never opened by the FBX reader. Extra maps and omitted resources appear in the warnings. JPEG decoding follows the platform capabilities of the existing model loader.
* Linear and rigid cluster skins become joint palettes with inverse bind matrices. The four strongest influences per corner are renormalized. Meridian's normal model rig APIs expose joint names, attachments, retargeting and clip sampling. The importer rejects multiple skins per mesh, non-linear skinning, unweighted vertices, blend shapes and vertex caches.
* Transform takes retain their own time origin. ufbx evaluates pivot and Euler conventions and bakes local translation, quaternion and scale tracks, resampling nonlinear curves at 60 Hz. Choose a take by name or omit `clip` for the first. Imports play in a loop. The result includes available clip names, durations in seconds, joints, triangle and part counts, material names, generated path and warnings.
* **FBX export is a snapshot** at the current pose. The ASCII 7.4 writer emits one mesh and model node per visible draw, with metre units, Y up, world placement, triangle normals, UVs and material factors. It flattens parent placement and bakes skinning and deformation. It omits the rig, motion curves, texture files, lights and cameras. To return animated geometry, use Alembic. To keep an authored rig, keep the imported GLB. Select a single subtree with `root` or export the scene.

## Alembic

```jsonl
{"op":"exportAlembic","root":"Robot","path":"@builds/walk.abc","ticks":120,"stride":2}
{"op":"importAlembic","source":"@builds/walk.abc","name":"WalkCache"}
```

Export writes a frozen Ogawa 1 archive of world-space PolyMesh objects in Y-up metres, one per visible draw. Each track contains point positions, normals and bounds, plus constant triangles and UVs. Materials, rigs, cameras, lights, custom properties, simulation state and velocities are outside this cache. The timeline is measured in seconds on Meridian's 60 Hz clock. `ticks` is the number of ticks after the initial pose. The first and last samples are included even when the stride leaves a shorter final interval. The example stores 61 samples over two seconds. With `sequence` the named cutscene plays from its start on a private copy. Without a range or sequence the export is one still. Simulation never advances the displayed game. Changing visible mesh sets, point counts, indices or UVs stop the bake before publication.

Import copies the original `.abc` into the project. It reads nested PolyMesh objects, parent Xform stacks and sampled points from Ogawa archives. Author in Y-up metres, since Alembic does not specify a universal up axis or unit. Indices, face-varying UVs, UV seams, normals and n-gons are supported. Missing normals are rebuilt. Transforms are applied to the points, so a world-space cache belongs at the origin. An animated file plays the `Alembic` clip from its earliest animated sample on the entity clock. It interpolates positions and normals between stored poses and holds the final pose. Use an entity or sequence clip to change the speed, offset, or looping. A still has no clip. Cache poses share triangle topology, without per-frame entities or a physics replay.

HDF5, variable topology, animated UVs, projective transforms, animated inheritance and changing operation stacks are unsupported. Non-PolyMesh geometry is reported and omitted from mixed files. A file without polygon geometry is rejected. The cache ignores materials, visibility and arbitrary attributes. Cache import is eager, with an 8,388,608 sampled corner budget across tracks, at most 512 corners per face and 24 hours per take. Export shares that corner budget. A short range or a larger stride keeps cloth and character bakes small. Both imports limit source files to 512 MiB and resolve saved project paths using `SceneAsset.resolve`.

## Implementation and interoperability checks

FBX decoding uses [ufbx 0.23.1](https://github.com/ufbx/ufbx/tree/v0.23.1), vendored as C under its [MIT option](../Sources/CUFBX/LICENSE). It is compiled by SwiftPM, with no Autodesk SDK, external-file callbacks or system installation. FBX writing and the bounded Ogawa PolyMesh reader/writer are Swift. The latter follows [Alembic’s Ogawa layout](https://github.com/alembic/alembic/tree/1.8.8/lib/Alembic/AbcCoreOgawa) and [PolyMesh schema](https://github.com/alembic/alembic/blob/1.8.8/lib/Alembic/AbcGeom/OPolyMesh.cpp). No Alembic SDK, HDF5, DCC, Python, package manager or subprocess is a runtime dependency. Studio is macOS only. The engine and agent use the portable implementation.

[GeometryInterchangeTests](../Tests/MeridianTests/GeometryInterchangeTests.swift) uses [third-party inputs](../Tests/Fixtures/Interchange/README.md) as well as export/reload cases and corruption checks. [InterchangeCommandTests](../Tests/MeridianAgentTests/InterchangeCommandTests.swift) drives the same session as the CLI. With the Alembic command-line tools available, inspect the example's `Stage/Builds/fall.abc` with `abcecho` and `abcls -a`. Check for PolyMesh, the P and N channels, 11 samples spanning 0 to 0.5 s, and unchanged face indices. To inspect the FBX snapshot in another application use an ASCII-capable reader such as Assimp. Some applications only accept binary FBX.
