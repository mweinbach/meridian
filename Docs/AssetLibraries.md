# Linked asset libraries

Use a saved Meridian scene as a library. Give each reusable object a stable entity ID. Put the scene under the consumer's asset root, or put a complete Meridian project in a subfolder and select its directory, manifest or a specific scene. Paths are relative to the consuming project. A nested project resolves its own files. Absolute paths, traversal and symbolic links are rejected.

## Studio

1. Save the source. In a consumer scene open **Asset Browser → Libraries**. Enter a path such as `Scenes/Props.scene.json` or `Libraries/Street`, click **Read Library**, choose an object and click **Link**.
2. Move, rotate, scale or hide the instance, assign a local material, or edit its private visual material. These are ordinary inspector edits. Save the consumer.
3. After editing and saving the source, select a **Scene instance** in Libraries. **Check Source** reads its current source revision and compares the installed data. Review any overrides, missing dependencies or conflicts. **Refresh** updates this instance only. Each browser action is undoable, including refresh after the library has changed again.
4. For a moved source, read the replacement library and choose its object before **Relink**. **Make Unique** keeps the current private assets and local values, then removes the reference. It works offline. Undo reattaches the last saved link state.

The unit of reuse is one object with its mesh and asset dependencies. It starts unparented with the object's authored local transform. Child objects, collections, mission logic and timelines stay in their source scene. Use a glTF model for a multi-part rigged prop. Objects with external scene constraints need a standalone library version.

## Agent

Run [LinkedLibrary.jsonl](../Examples/LinkedLibrary.jsonl) once against a fresh blank project using the default folders. All output goes inside the new project.

```sh
ws="$(mktemp -d)"
meridian project create Dock --workspace "$ws"
meridian run Examples/LinkedLibrary.jsonl --workspace "$ws" --project Dock
```

| Command | Arguments and effect |
| --- | --- |
| `libraryEntities` | Give `source` to list entity IDs. The agent accepts folder aliases such as `@scenes/Props.scene.json`. |
| `linkAsset` | Give `source`, `entity` and a free local `name`. The result includes a persistent instance UUID, the source ID, revision and files. |
| `assetLinks` | Omit `name` for all instances. Reports `current`, `changed`, `missing`, `cycle`, `conflict` or `invalid`, plus the saved revision, file dependencies and local overrides. |
| `refreshAsset` | Give `name` to fetch and validate a new revision. |
| `relinkAsset` | Give `name` and `source`, optionally a replacement `entity`. Keeps the instance UUID. |
| `makeAssetUnique` | Give `name` to detach it. Future refreshes of other instances leave it alone. |

Save edits explicitly. Linking, refreshing and relinking can stage files, so run those commands outside `editScene`. A compact MCP listing can discover the same operations by name.

## What travels with the scene

Each link stores its last source values and references private scene resources. Checking the source hashes the selected entity, its reachable asset definitions and file bytes, including external glTF buffers and images. Unrelated scene edits do not trigger refresh. A linked source object may itself be linked. Refresh from the innermost library outward. A cycle, missing file, invalid replacement or failed validation leaves the existing instance intact.

Refresh compares each entity field and named visual material field to its last imported value. Edited fields win locally, including visibility, a cleared optional binding and the whole rotation. Untouched fields follow the source. Restore a field to its last imported value to let it follow again. Geometry or file edits in a linked instance block refresh, as does removing a locally edited source material. Use **Make Unique** to keep that work. External references to removed resources must be resolved before refresh can succeed.

Reopening or playing a saved scene uses the last accepted revision without reading the source. File-backed assets live under `LinkedAssets/` in the consumer's asset root. Keep the files referenced by saved scenes and undo history. Each instance has its own copy, so editing a unique instance cannot change the library. Moving a project with this folder preserves the cache. If a library moves separately, use **Relink**. Deployment packages include only the resolved local resources and discard authoring links. Packaging leaves the editable scene linked.
