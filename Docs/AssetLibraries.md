# Linked asset libraries

Use a saved Meridian scene as a library. Give each reusable object a stable entity ID. Put the scene under the consumer's asset root, or put a complete Meridian project in a subfolder and select its directory, manifest or a specific scene. Paths are relative to the consuming project. A nested project resolves its own files. Absolute paths, traversal and symbolic links are rejected.

## Studio

1. Save the source. In the receiving scene open **Asset Browser → Libraries**. Choose **Hierarchy**, **Collection** or **Entity only**. Enter a path such as `Scenes/Props.scene.json` or `Libraries/Street`, click **Read Library**, choose a source and click **Link**.
2. Move, rotate, scale or hide the instance, assign a local material, or edit its private visual material. These are ordinary inspector edits. Save the consumer.
3. After editing and saving the source, select a **Scene instance** in Libraries. **Check Source** reads its current source revision and compares the installed data. Review any overrides, missing dependencies or conflicts. **Refresh** updates this instance only. Each browser action is undoable, including refresh after the library has changed again.
4. For a moved source, read the replacement library and choose its object before **Relink**. **Make Unique** keeps the current private assets and local values, then removes the reference. It works offline. Undo reattaches the last saved link state.

**Hierarchy** follows children recursively, including joint attachments. **Collection** includes nested collections, their members and transform descendants. Independent roots keep their authored transforms. The first root in ID order gets the local instance name and serves as the handle across refreshes. Choose any member in Studio to find the whole instance. **Entity only** keeps the original single-object behavior, including clearing its parent and joint. Old saved links retain that behavior.

Parents, bone attachments, pose targets and poles, camera focus, deformable pins, joint endpoints, couplings, ragdolls, drivers and loop tracks are remapped into the copy. Materials, meshes, skin bindings, skeletons and authored clips are private to it. Mission logic, shots, world settings and unrelated objects stay in the library.

If the selection depends on an external entity, include it or use **External bindings**. Enter its exact source ID, select an existing destination in the current scene, and click **Bind** before linking. A matching spelling alone never connects them. Use **Relink** to change bindings or point the instance at a moved library. Include the relevant collection when importing collection-linked lights.

## Agent

Run [LinkedLibrary.jsonl](../Examples/LinkedLibrary.jsonl) once against a fresh blank project using the default folders. All output goes inside the new project.

```sh
ws="$(mktemp -d)"
meridian project create Dock --workspace "$ws"
meridian run Examples/LinkedLibrary.jsonl --workspace "$ws" --project Dock
```

| Command | Arguments and effect |
| --- | --- |
| `libraryEntities` | Give `source` to list entity IDs, or add `"scope":"collection"` to list collection names. |
| `linkAsset` | Give `source`, `entity`, a free local `name`, optional `scope` (hierarchy, collection, entity), and optional `bindings`. Use a collection name as `entity` when linking a collection. |
| `assetLinks` | Omit `name` for all instances. Reports `current`, `changed`, `missing`, `cycle`, `conflict` or `invalid`, plus the saved revision, file dependencies and local overrides. |
| `refreshAsset` | Give `name` to fetch and validate a new revision. To accept the deletion of edited members, pass only their source IDs as `discardRemoved`. |
| `relinkAsset` | Give `name` and `source`, optionally a replacement `entity` or `bindings` map. Keeps the instance UUID and scope. |
| `makeAssetUnique` | Give `name` to detach it. Future refreshes of other instances leave it alone. |

Save edits explicitly. Linking, refreshing and relinking can stage files, so run those commands outside `editScene`. A compact MCP listing can discover the same operations by name.

For example, save a library with a `Frame` parent, `Panel` child and `Knob` grandchild. Import two copies, then change the panel in the source file. The second copy stays on its previous revision.

```jsonl
{"op":"linkAsset","source":"@scenes/Door.scene.json","entity":"Frame","name":"Left","scope":"hierarchy"}
{"op":"linkAsset","source":"@scenes/Door.scene.json","entity":"Frame","name":"Right","scope":"hierarchy"}
{"op":"put","name":"Left","position":[3,0,1]}
{"op":"assetLinks","name":"Left"}
{"op":"refreshAsset","name":"Left"}
{"op":"save"}
```

Use the `members` map in `assetLinks` to look up local IDs by source ID. For a camera named `Lens` that focuses on an external `Performer`, add `"bindings":{"Performer":"Lead"}` to `linkAsset` after creating the local `Lead`.

## What travels with the scene

Each link stores its last source values and references private scene resources. **Check Source** hashes the selected members, their relationships, reachable asset definitions and file bytes, including external glTF buffers and images. Unrelated scene edits do not trigger refresh. A selection can contain other links. Checking and refreshing follow them recursively and merge their saved local overrides without modifying intermediate scenes. A cycle, missing file, invalid replacement or failed validation leaves the existing instance intact.

Member IDs stay stable across additions, edits and relinks while source IDs stay the same. Renaming a source ID counts as removal and addition. Refresh removes untouched members that disappeared upstream. When a removed member has local edits, **Check Source** lists it in `removedOverrides` and reports a conflict. Choose **Make Unique** to keep the entire assembly offline or **Discard removed members and refresh** to accept the listed deletions. References from other objects still need to be resolved. A structural edit to an imported constraint or group blocks refresh until undone or detached.

Refresh compares each entity field and named visual material field to its last imported value. Edited fields win locally, including visibility, a cleared optional binding and the whole rotation. Untouched fields follow the source. Restore a field to its last imported value to let it follow again. Geometry or file edits in a linked instance block refresh, as does removing a locally edited source material. Use **Make Unique** to keep that work. External references to removed resources must be resolved before refresh can succeed.

Reopening or playing a saved scene uses the last accepted revision without reading the source. File-backed assets live under `LinkedAssets/` in the consumer's asset root. Keep the files referenced by saved scenes and undo history. Each instance has its own copy, so editing a unique instance cannot change the library. Moving a project with this folder preserves the cache. If a library moves separately, use **Relink**. Deployment packages include only the resolved local resources and discard authoring links. Packaging leaves the editable scene linked.
