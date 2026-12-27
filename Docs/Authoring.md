# Authoring with Meridian

On Linux and Windows, [desktop Studio](PortableStudio.md) edits the same projects and scenes through SDL3 and OpenGL. Its guide covers building, opening a scene, viewport controls, inspector values, keyframes and isolated play. The native menus and shortcuts below apply to macOS Studio.

## A first scene

Studio works on the live engine model. Choose **File → New** or load a `.scene.json` project. Use the hierarchy to select an object, then edit its transform, material, animation or collision in the inspector. Select **Environment** to edit lighting, weather, audio levels and camera settings. A saved scene can include an opening sequence, mission progress, running animation, rigid bodies, damaged walls and a replay in progress.

The following example works in `meridian serve` or as a JSONL file. It builds a small stage, assigns a wood floor, defines a moving camera and starts a two-second shot.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"floor","position":[0,-0.5,0],"scale":[12,1,12],"solid":true,"surface":"wood","color":[0.34,0.18,0.08]}
{"op":"put","name":"orb","mesh":"sphere","position":[0,1,-2],"scale":[0.45,0.45,0.45],"metallic":0.68,"roughness":0.25}
{"op":"cutscene","name":"Approach","timeline":{"duration":120,"cameras":[{"tick":0,"position":[-2,2,2],"target":"orb","fovY":0.9,"interpolation":"smooth","lens":{"fStop":2}},{"tick":120,"position":[1,1.3,0.2],"target":"orb","fovY":0.7,"lens":{"fStop":2}}],"cues":[{"tick":10,"duration":92,"caption":"The signal is back."}]}}
{"op":"director","action":"play","name":"Approach"}
{"op":"step","ticks":60}
{"op":"render","width":640,"height":360,"hud":true,"png":"approach.png"}
{"op":"director","action":"stop"}
{"op":"view","mode":"firstPerson","feet":[0,0,3]}
{"op":"sound","path":"steps.wav","seconds":1.2,"simulate":true,"move":[0,0,3]}
{"op":"save","path":"stage.scene.json"}
```

Positions are in metres. The world uses +Y up, +X right and −Z forward. Angles in Swift and JSON use radians. Studio labels angles displayed in degrees. One tick is 1/60 s. World coordinates stay in Double precision until a draw becomes camera-relative.

## Recovering unsaved work

After a committed edit, Studio waits 10 seconds and takes a private recovery copy of the latest revision. More edits during that interval share one write. The copy lives under `~/Library/Application Support/Meridian Studio/Recovery/`. Studio keeps the last complete copy until its replacement is ready. It leaves your scene, sculpt files and unsaved-changes indicator alone. Edits made after the last completed copy can be lost in a crash.

After an unexpected exit, launch Studio again. **Recover** opens the copy as an edited document with an empty undo history. **Later** keeps it for a future launch. **Discard Recovery** deletes that copy. Saving successfully, undoing back to the saved version or choosing **Don’t Save** clears the current copy. Canceling a prompt and failed saves leave it available.

For example, if you imported a mesh into a new stage and sculpted it before the crash, choose **Recover**, then **Save** and pick a scene filename. Studio keeps temporary imports and sculpt surfaces, including multiresolution detail. A named scene still needs its project folder and ordinary files such as textures and models. If someone changed or removed the original scene, use **Save As** in a separate folder to keep both versions and their assets.

## Selection, snapping and undo

Studio selects a set of objects and lights. One member of the set is active. The inspector edits the active object, and the gizmo and Local orientation follow it.

- **Click** replaces the selection. **Shift-click** adds an object. Shift-click on a selected but inactive object makes it active. Shift-click on the active object removes it. **Command-click** toggles an object without changing the active one.
- Drag across empty space to box-select. Shift adds the boxed objects, and Command removes them. **Command-A** selects every visible, unlocked object and light. **Shift-Command-A** clears the selection. **Control-Command-I** inverts it.
- In the hierarchy, Shift-click selects a range and Command-click toggles a row. **Select Children** and **Select Hierarchy** are in the row's context menu and in the **Select** menu.
- **H** hides the selection and **Option-H** reveals hidden objects. The padlock in a hierarchy row locks the object. The viewport and box selection skip hidden and locked objects and their children. The hierarchy can still select them.
- The selection survives undo, redo and renaming.

When more than one object is selected, the inspector shows the fields they share. A field whose values differ shows **—**. A change to it applies to every selected object as one undo step.

### Transform a selection

Press **G**, **R** or **S** in the viewport to move, rotate or scale the selection with the pointer. You can also drag the gizmo. While the transform runs:

- **X**, **Y** or **Z** constrains it to an axis. A second press switches between the bar's orientation and World. A third press clears the constraint. **Shift-X**, **Shift-Y** and **Shift-Z** exclude that axis and constrain the transform to the plane of the other two.
- Type a value: metres to move, degrees to rotate, a factor to scale. **-** flips the sign and **Backspace** edits the value.
- **Return**, **Space** or a click confirms. **Esc** or a right-click cancels and restores every object.
- Hold **Shift** to invert the increment setting for the drag.

The transform bar sets the pivot: **Median point**, **Bounding box centre**, **Active element**, **Individual origins** or the **3D cursor**. Shift-right-click places the cursor on a surface, and **Select → Cursor to Selection** moves it to the pivot. The orientation can be **World**, **Local** (the active object) or **View**. A child moves once when its parent is also selected. Fracture fields and fluids keep their up axis upright.

**Edit → Duplicate** (Command-D) copies the selection. **Delete** removes it. **Group** (Command-G) puts the selection under a new locator at the pivot. **Unparent, Keep Transform** (Option-Command-P) moves the selection to the top level without moving it in the world. **Select → Align & Distribute** lines up the selection on an axis, to the low edge, centre, high edge or active object, or spaces it evenly.

### Snapping

The magnet menu enables snapping targets. Snapping applies while you move the selection:

- **Vertex**, **Edge midpoint** and **Bounds** take the nearest point on another object within 14 pixels of the pointer.
- **Face** places the selection on the surface under the pointer. **Align to surface** also turns the selection's local up axis onto the surface normal.
- **Terrain** places the selection on the ground under the pointer.
- **Grid** rounds the position on the constrained plane to the grid step.

A ring in the viewport marks the snapped point, the target type and the surface normal. With the increment button on, moves round to 0.25 m, rotations to 15° and scale to steps of 0.1 unless a target applies. Set these steps in the magnet menu. An axis or plane constraint applies to the snapped point too.

### Undo history

An edit that only changes objects stores the objects as they were before and after the edit. It does not store a copy of the scene. Rapid repeated changes to the same field merge into one step. An edit to scene settings, the mission, sequences, terrain, assets or physics stores a full scene image. Studio keeps up to 2,000 steps and drops the oldest scene images after 192 MiB. Undo doesn't move the free camera.

**Edit → Undo History…** (Option-Command-Z) lists every step and its size. Click a row to go back or forward to that step. Play, physics preview and sequence scrubbing happen on a separate copy of the scene, so the history doesn't change while they run. Undo and redo are unavailable until you stop. Opening a scene clears the history. Saving marks the current step as clean, and returning to that step with undo or redo marks the document as unedited again. If an undo step no longer matches the scene, Studio leaves the scene unchanged and shows a message.

## Collections

Collections group objects for viewport visibility, render visibility, and locking without changing the transform hierarchy. One object can belong to several collections at once. Collections can also be nested using the optional `parent` field (omitted when `nil` so existing saved scenes remain bit-identical). Root collections have depth 0; each nested level increments depth by 1 up to `SceneCollection.maximumDepth` (16). Self-parenting, missing parents, and cycles (reported deterministically, for example `a -> b -> a`) are rejected atomically. Collections are stored optionally on `Game` (up to 256, names 1 to 120 trimmed characters) and omitted from saved scene JSON when empty. Deleting an entity prunes its ID from every collection automatically; renaming a collection updates every child collection's `parent` reference; removing a parent collection atomically reparents its direct children to the removed collection's `parent` (grandparent or `nil`) and leaves every entity in the scene.

Visibility, locking, and light-linking rules:

- **Viewport visibility (`hidden`):** hiding a parent collection recursively hides all descendant collections and their entities. An object is hidden in `Game.scene(forRender: false)` only when it belongs to at least one collection and every collection containing it is effectively hidden (hidden itself or under a hidden ancestor).
- **Render visibility (`renderHidden`):** evaluated recursively in `Game.scene(forRender: true)` with the same ancestor inheritance. Omitting `renderHidden` defaults to `false`, so a collection hidden in the viewport still renders.
- **Locking (`locked`):** locking a parent collection recursively locks all descendant entities. An object is locked when any collection containing it (or an ancestor) has `locked` set to `true`. Viewport picking skips locked objects and passes through to what sits behind them; transforms skip locked objects and show a brief status bar notice when the whole selection is locked.
- **Solo:** session-only in Studio (never saved). Activating solo on a collection shows its effective members (`SceneCollection.effectiveEntities(of:in:)`: direct members plus descendants), even when hidden. Soloing a parent includes all descendants; soloing a child reveals it even when its parent is hidden. Solo clears when clicked again, when loading a scene, or when entering Play mode.
- **Light linking:** `LightLinking.resolve` uses `SceneCollection.effectiveEntities(of:in:)`, so linking a light to a parent collection automatically includes all nested descendant collections and their entities.

In Studio, the Collections outliner renders a collapsible indented tree with disclosure chevrons. Open the **+** menu in the outliner and choose **Collection**, use **View -> New Collection**, or press **M** with objects selected to open **Move to Collection...**. Right-click an entity row for the **Collections** submenu with membership checkmarks. Right-click a collection header to select effective members, add or remove the selection, create a **New Child Collection...**, **Move to Root**, rename, assign a color tag, solo, or delete the collection. Drag a collection row onto another collection to reparent it, or onto the **Collections** header to move it back to root. Every edit goes through undo and redo.

From the agent protocol:

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"hero","mesh":"cube","position":[0,0,0]}
{"op":"put","name":"crate","mesh":"cube","position":[2,0,0]}
{"op":"setCollection","name":"Cast","entities":["hero"],"color":"blue"}
{"op":"setCollection","name":"Set","entities":[],"color":"green"}
{"op":"setCollection","name":"Props","parent":"Set","entities":["crate"],"color":"orange","hidden":true}
{"op":"setCollection","name":"Props","add":["hero"],"locked":true}
{"op":"listCollections","entity":"hero"}
{"op":"setCollection","name":"Props","parent":null}
{"op":"removeCollection","name":"Props"}
```

`setCollection` accepts `entities` to replace the member list, or `add` and `remove` for incremental updates (not both in the same call), plus optional `parent` (parent collection name or `null` to unparent to root), `rename`, `color` (or `null` to clear), `hidden`, `renderHidden`, and `locked`. `removeCollection` accepts `ifExists: true` and reparents direct children to the removed collection's parent. `listCollections` is read-only, includes `parent` when set, and accepts an optional `entity` filter. `setCollection` and `removeCollection` are available inside `stageWork` drafts under the `/collections` scope.

## Asset Browser

Use **Libraries** in the browser toolbar to [link a reusable object](AssetLibraries.md) from a saved Meridian scene or nested project. **Check Source** shows file dependencies and local overrides. **Refresh**, **Relink** and **Make Unique** each create one undo step.

Toggle the resizable **Asset Browser** bottom drawer with **Option-Command-B** (**View → Asset Browser**), the **Assets** button in the bottom status bar, or the grid button in the **Mesh library** header.

The browser indexes live scene assets and project-folder files across **All**, **Models**, **Shapes**, **Materials**, **Texture Graphs**, **Textures**, **Sculpts**, **Grooms**, **Environments**, **Pose Clips**, and **Audio**. Filter by name or kind, sort by **Name**, **Kind**, or **Usage**, and switch between the thumbnail grid and compact list view. Thumbnails and material swatches render lazily in the background and stay cached across toggles.

Double-click a card, use the bottom footer, or right-click to act on an asset:

- **Models, Shapes, Sculpts:** **Place in Scene** at the 3D cursor (origin by default) as one undo step, or **Select Users**.
- **Materials:** **Assign to Selection**, **Edit Material** in the Inspector's Materials tab, or **Select Users**.
- **Texture Graphs:** **Edit Texture Graph** in the node editor window.
- **Textures:** **Assign as Albedo** on the selected objects, or **Copy Key**.
- **Grooms:** **Select / Groom** an existing user (or place the groom if unused).
- **Pose Clips:** **Apply to Selected Actor** when the selected entity uses the clip's target model.
- **Environments:** **Apply Preset** or **Apply HDR** to the active sky light.
- **File-backed and unused assets:** **Reveal in Finder** opens the file on disk; unregistered files in `@models`, `@textures`, `@audio`, and `@environments` can be imported directly; unused materials, shapes without dependants, sculpts, and inactive environment presets can be deleted.
- **Edit usage indexing:** image overlays (`Edit.overlays`) and audio tracks (`Edit.audioTracks`) count toward texture and audio usage badges so assets used only inside NLE edits are not marked unused.
- **Drag-and-drop:** drag registered asset tiles or rows directly onto the **Viewport** (models, shapes, sculpts, and grooms spawn at the raycast hit, ground plane `y = 0`, or 6 m forward along the view ray; materials and textures assign to the entity under the cursor; HDR/EXR probes and environment presets set the sky), onto the **Inspector** (materials, meshes, shapes, and textures assign to the selected entity), or onto the **Collections** outliner (geometry spawns into the target collection; materials and textures assign to the dropped entity row). Every drop runs as a single undoable edit.

## Command Palette, Workspace Presets, and Quad-View

- **Command Palette (`Command-K` or `F3`, also `View -> Command Palette...`):** opens a dark modal search overlay in the upper third of the workspace with deterministic token and subsequence fuzzy ranking (`CommandPaletteMatcher.rank`). Navigate with Up/Down arrows, run with Return, and dismiss with Esc. Recently run commands stay pinned to the top for the current session (up to 12). Covers file actions, undo/redo, object creation, edit modes (Object, Mesh, Sculpt, Paint, Pose, Bone, Weight, Groom, Curve, UV Editor), Raster/Rendered viewport toggle, panel toggles (Inspector, Outliner, Asset Browser, Timeline, Graph Editor, Edit, Texture Graph, Compositor, Drivers, Render Queue, Cache), Workspace Presets, Quad-View, camera guides, visibility, and playback.
- **Workspace Presets (`Workspace` menu, Command Palette, or bottom-left status bar menu next to `Assets`):** switches between six session-only layouts: **Layout**, **Modeling**, **Sculpting**, **Lookdev**, **Animation**, and **Compositing**. Default launch state stays in **Layout** with the standard viewport size (`1876 x 1528` @2x on a `1470 x 925` pt window).
- **Quad-View (`Control-Option-Q`, Command Palette, or `View -> Quad-View`):** splits the center viewport into four panes: **Top Ortho** (top-left, looking `-Y`), **Perspective** (top-right, main camera), **Front Ortho** (bottom-left, looking `-Z`), and **Right Ortho** (bottom-right, looking `-X`), rendered via the shared `AppleRenderer` without extra `MTKView` swapchains (cached pane images clear immediately when returning to single view or entering Play mode). Click any pane to activate it and pick; middle-drag or right-drag (or Option-drag) pans orthographic panes and scrolls to zoom; Perspective keeps normal orbit/pan/zoom. The axial views use parallel projection. They share the pivot and vertical span, so a one-metre edge covers the same number of pixels at any depth in equally tall panes. The gizmo in each pane uses that pane’s camera, and hiding an axis that points straight at you prevents accidental drags along it. Zoom changes the span. The near and far planes still clip geometry. Quad-View uses raster rendering.

## Mesh edit mode

Select one object and press **Tab**, or click the cube button in the stage bar or **Edit mesh** in the inspector's Geometry group. Studio then edits the vertices, edges and faces of the object's shape. **Tab** or **Esc** leaves. Every change becomes an edit in the shape's stack, described in [Polygon modeling](PolygonModeling.md), so the scene file stores the edits and not a baked mesh.

- A parametric shape keeps its recipe and gains the stack with the first edit. A plain mesh becomes a shape named `<mesh> edit` that starts from that mesh. This is one undo step.
- A shape used by several objects changes in all of them. The panel says how many.
- Models with skeletons, grooms, hair, cloth, breakable walls and liquids cannot be edited. The inspector says why.
- The other objects stay visible, but clicks only pick elements of the edited shape. Play, sequence preview and render end edit mode and show the shape with its edits and without the overlay.

### Select elements

**1**, **2** and **3** switch between vertices, edges and faces. The selection converts when you switch. The overlay draws edges over the shaded surface, with sharp edges in cyan, creased edges in pink and the selection in gold. The active element is white, and the element under the pointer is outlined in mint.

- **Click** replaces the selection, **Shift-click** adds or changes the active element, and **Command-click** toggles. A click on empty space clears the selection.
- Drag to box-select. **Control-drag** draws a lasso. Shift adds the region and Command removes it. An edge is taken when it lies wholly inside the region. If none do, edges that cross it are taken.
- **Double-click** or **Option-click** an edge selects its loop. **Control-Option-click** selects its ring. On a face, the same clicks select the strip of faces through the nearest edge.
- **Command-A** selects everything and **Shift-Command-A** clears. **Control-I** inverts. **=** and **-** grow and shrink. **L** selects everything linked to the selection.
- The **Select** menu in the stage bar also selects sharp edges, open edges, coplanar faces, faces with the active face's normal and faces of its part.
- Hidden elements cannot be picked or boxed. **Z** turns on x-ray, which shows them dimmed and makes them selectable.

Selecting is not an undo step. Each undo step remembers the selection it had.

### Transform and tools

**G**, **R** and **S** move, rotate and scale the selection with the same axis keys, typed values, increments and snapping targets as an object transform. You can also drag the gizmo with the Move, Rotate or Scale tool. The pivot and orientation come from the transform bar. Scale always uses the object's own axes. **Individual origins** behaves as **Median point**. Press **G** again while moving vertices or edges to slide them along their edges.

| Key | Tool | While it runs |
| --- | --- | --- |
| **E** | Extrude along the normal | Move the pointer or type a distance |
| **I** | Inset | Move the pointer or type a width |
| **Command-B** | Bevel edges or vertices | Wheel or **↑ ↓** sets segments, with Shift the profile |
| **Command-R** | Loop cut | Point at an edge, wheel sets the cut count, click to place, then slide and click. Right-click leaves the cut centred |
| **K**, **Shift-K** | Knife, bisect | Drag a line across the mesh. The cut plane passes through the line and the camera |
| **X**, **Control-X** | Delete, dissolve | |
| **F**, **M** | Fill open loops, merge at the centre | |
| **V**, **Y** | Rip edges, split faces off | |
| **N**, **Shift-N** | Flip normals, recalculate them outward | |
| **Command-T** | Triangulate | |

The **Tools** group lists every edit: subdivide edges, grid fill, bridge, tris to quads, mark or clear sharp, crease, auto smooth, assign part, subdivide, mirror, array, solidify and the modifiers below. **Return**, **Space** or a click confirms a tool. **Esc** or a right-click cancels it and restores the mesh. Each tool is one undo step.

The scene shows the result while you drag. On a mesh of more than 20,000 faces only the overlay follows the pointer, and the shaded surface updates when you confirm.

After an edit, **Last operation** shows its values. Changing one re-runs the edit with the new value as the same undo step. This works until you make another change or undo.

If the core rejects an edit, Studio shows its message and changes nothing. A tool that cannot build its preview, such as a bevel wider than the face, shows the message in the viewport and keeps the last good preview.

### The edit stack

The **Edit stack** group lists the base shape and each edit with its values and what it acts on.

- Click an edit to open its values. Changing a value rebuilds the shape as one undo step.
- The arrows move an edit earlier or later, and the bin removes it. Studio builds the new stack first. If a later edit fails on the new result, Studio reports the failing edit and keeps the old stack.
- The clock button rolls back to that edit. The viewport shows the mesh as it stood right after the edit, tinted, and the later rows dim. An edit made while rolled back goes in at that point, before the later edits. **Show all** returns to the whole stack. Rolling back changes the view only. The scene, Play and render always use every edit.
- The eye on each row turns that edit off without removing it, as one undo step; the row dims and the mesh shows the stack without it. Click it again to turn the edit back on. If a later edit no longer fits without it, for example one that picks faces by number, nothing changes and that later row shows the reason.
- **Clear** removes every edit. **Apply…** makes the result of the whole stack the shape's base polygons and empties the stack; the open edit's **Apply up to here** button does the same for that edit and the ones before it, keeping the later ones. Applying keeps n-gons, creases, sharp edges, parts and UVs, writes no file, and the shape looks exactly the same. Undo restores the stack. A stack holds up to 256 edits.
- A mesh shape's **Source** menu also lists other shapes, except those that read this one, so no loop can form.

**Shading** sets the angle past which edges stay hard. **Topology** counts vertices, edges, faces, triangles and shells, gives the volume of a closed mesh, and lists open edges, inward-facing shells, separate shells and faces with more than four sides.

### Modifiers in the edit stack

The **Modifiers** group of **Tools** adds the non-destructive modifiers described in [Modifiers](Modifiers.md): boolean, decimate, repair, unwrap, limited dissolve, spin, extrude along a path, deform and displace. Each one goes into the stack like any other edit, with first values that change a plain box: decimate keeps half the triangles, deform twists 45° about Y, displace adds noise, spin sweeps the selected faces a quarter turn, and extrude along bends the selected faces along a three-point path. Spin and extrude along need selected faces. Deform, displace and limited dissolve act on the selection, or on the whole mesh when nothing is selected. Unwrap takes selected edges as seams. The rest always act on the whole mesh.

- **Boolean** never enters the stack without an operand. It reads the first shape in the scene that it may, or else a mesh or model, and places it on the mesh's top corner at half the mesh's size, so the cut shows at once. Pick another operand from the list. The list leaves out the shape being edited and every shape that reads it, because either would make a dependency cycle. A model operand also offers its parts.
- **Displace** reads noise unless you pick a texture under **Source**. **Seed** has a button for a fresh one.
- **Extrude along** edits its path point by point. Add a point, remove one, move it earlier, or type its offset from the faces' centre.
- **Unwrap** shows how many seam edges it has. **From selection** takes the selected edges as seams while the mesh on show is the one just before or just after the unwrap. Roll back to the unwrap first if later edits come after it. **Clear** removes them.
- Mirror can clip at its plane. Array has a radial layout and a scale step. Solidify sets the side of the shell, even thickness and whether open edges get a rim.

Every value clamps to the range the core accepts. If the core still refuses a change, such as a cut that leaves nothing, the stack stays as it was and the message appears under that edit's row. If an edit fails on its own, for example when the texture it reads is gone, its row shows the core's message and a red mark, and the viewport shows the rest of the stack without it. Fix or remove that edit to save further changes, because the scene only stores a stack that builds.

When another shape reads the edited shape as its operand, each change rebuilds that shape too, and the viewport shows it at once. A change that would break a shape that reads this one is refused with the core's message.

### How selections are saved

An edit stores a selector, not a list of element numbers, so it can survive changes to earlier edits. Studio tries these forms in order and keeps the first one that selects exactly what you picked:

1. Everything, all sharp edges or all open edges.
2. Faces facing one direction, a whole part, a whole connected shell, or a flat region around a face.
3. Edge loops or rings through the edge nearest a point.
4. A box that holds the selection and nothing else, when more than four elements are selected.
5. The elements nearest up to 32 picked points.
6. Element numbers.

Vertex and edge selections use forms 2 and 3 when they are exactly the corners or borders of such faces or chains. Forms 1 and 2 by direction or part follow the shape through any earlier change. Shells, flat regions, loops, rings and nearest picks start from a point in the shape's own space, and boxes are fixed in that space. They survive earlier edits that add or remove geometry elsewhere, but not an earlier edit that moves the picked elements away from the point. Element numbers are the last resort for a large irregular selection. The stack marks such an edit with **#**, because any earlier change to the topology makes it act on different elements. Shape the base and the early edits before making such selections, or apply the stack first.

## Direct a sequence

1. Frame the opening shot with the free camera. Press **Shift-Command-K**, then **+**. Name the sequence. Its first camera key is the current viewport.
2. Set **Record at** to the destination tick. Reframe the viewport and choose **Record camera here**. Select an existing key to replace it or change its field of view and target.
3. Choose the interpolation on the outgoing key. **Cut** holds through the frame immediately before the next key. **Linear** travels at constant speed. **Smooth** eases in and out. A final key at the duration is a valid interpolation endpoint. Playback shows ticks zero through duration minus one.
4. Enable **Depth of field** to set aperture, sensor height and focus distance. A targeted key can follow its subject automatically. Explicit focus distances interpolate in diopters. A 24 mm sensor height is the default. For a hard change of lens, put a cut on the preceding shot.
5. Select a visual actor and record its local pose. The regular pose stays in the authored scene. Children and objects attached to bones follow the staged parent. A staged subtree cannot contain a collision body. A separate animation track can play a native or retargeted clip, fade to another clip, freeze a pose at speed zero or hold the final frame with looping cleared.
6. Add captions and WAV cues. A source entity makes a cue positional. Omit the source for a stereo line. Captions cannot overlap. Sound cues may overlap. In a script, a cue can set a mix `bus` independently of its position.
7. Press play in the timeline, then drag its ruler to scrub the paused preview. The camera jumps immediately. Studio advances a private simulation from the nearest saved point. When **Simulating…** clears, the water, clothing, poses and weather correspond to the new tick. Click the viewport in a paused ocean shot to inspect a surface. Use the transport controls to resume. Stop or press **Esc** to restore the pre-play document. Switch **Play when the scene opens** on for an opening, or choose the sequence under a mission step’s **On completion** controls.
8. On macOS 26 or later, choose **Export movie** in Playback. The export runs on a copy, includes stereo audio and captions, and leaves the document’s playhead untouched. The status bar shows progress and cancellation.

The [Stormwatch script](../Examples/stormwatch.jsonl) contains camera and actor tracks, clip transitions, lighting keys and audio cues. The `director` action accepts `play`, `pause`, `resume`, `seek`, `skip` and `stop`. A low-level `director` seek changes the sequence clock only. For the physical state, use `step` from a known starting point or supply `sequence` and `ticks` to `render` or `oceanHit` for an isolated preview.

During playback, `Game.camera` is the gameplay camera and `Game.viewCamera` is the rendered eye and audio listener. `worldEntity` returns the simulation pose. `presentedEntity` includes film staging. The corresponding CLI operations are `world` and `presented`. Inspect `/camera`, `/gameplayCamera`, `/cutsceneStatus`, `/currentEnvironment` and `/cutscenes` for a live readback.

## Animating in Studio

Press **Shift-Command-T** for the timeline under the viewport. Opening **Sequences** opens it too. Drag its top edge to resize it. The menu at the left chooses a sequence or a world loop. The ruler counts frames at the display rate (24, 25, 30 or 60 fps), and the readout shows timecode beside the frame number. Keys always stay on the 60 Hz tick clock, so changing the display rate never moves them.

1. Select objects and press **I** to key them at the playhead. The key menu chooses the keying set: location, rotation, scale, combinations of them, or **Available** for properties that already have tracks. A scene light keys its position. **Key the sequence camera** keys the viewport camera into camera property tracks.
2. While the timeline is open, the Inspector shows a diamond beside every animatable field. A hollow diamond has no track, a half-filled one is animated, and a filled one has a key at the playhead. Click a diamond to add or remove that key.
3. A property that already has a track keys at the playhead whenever you edit it in the Inspector or move it in the viewport. Turn on **Auto-key** (the record button) to start new tracks the same way. Without auto-key, a property with no track edits the scene as usual. For a collider or an object carrying one, choose **Transform → Drive colliders** before keying position or rotation. Choose **Release to physics** to let a dynamic body continue with the keyed velocity. See [Keyframed colliders](AnimationCurves.md#keyframed-colliders).
4. Legacy actor and camera keys appear as their own rows. Keying an actor's transform converts its actor keys to curves first. Right-click a row and choose **Convert to curves** to convert manually.
5. The track list groups property tracks by object. Expand a track to see its channels. The speaker mutes a track and **S** solos it in previews and in the staged viewport. The lock protects a track from edits. Mute, solo, lock and markers belong to the session and aren't saved.
6. In **Dope Sheet**, click keys to select them, Shift-click to add, and drag on empty space to box-select. A summary row's key stands for every channel at that tick. Drag keys to move them in whole frames; hold Shift for ticks between frames. Command-drag scales the selection about the playhead. **Delete**, **Command-C**, **Command-V** (at the playhead), **Command-D** and **Command-A** work on keys while the timeline has focus. Option-arrow nudges keys a frame. Every edit and every drag is one undo step.
7. In **Graph**, the curves of the picked tracks show in channel colours. Click a row to pick it and Shift-click to add more. The eye hides a curve. Drag keys in time and value. Shift locks to one axis. Selecting a Bézier key shows its handles. Dragging an automatic handle makes it aligned, so the opposite handle follows. Free handles move alone. The side panel sets the shape (constant, linear, Bézier or an easing preset), the handle mode, extrapolation before and after the keys, and the exact frame and value of a single key. **N** normalizes every curve to −1…1 for comparison. **F** frames the selection or everything. Double-click a curve, or press **K** for every shown curve, to add a key that keeps the curve's shape.
8. The ruler scrubs the playhead. Arrows step one frame, Shift-arrows jump between markers, and **M** adds or removes a marker. Option-drag or scroll pans. Command-scroll or pinch zooms time; in the graph, Option-scroll zooms values. Space plays the sequence preview.

While you edit, the viewport stages the sequence at the playhead on a private copy of the scene. The free camera stays in control unless **Look through** is on. Saving writes the authored scene, never the staged pose.

Choose **New loop…** in the timeline menu to make a world-clock loop. A loop is stored once it has its first key. Set its length and offset in the header, and rename or delete it with the buttons beside its name. Loops use the same editors as sequences. Loops play with the world clock in Play. While a loop is open, the viewport poses it at the playhead on the private copy. Every other loop is shifted by the same world time, so loops that overlap stay in step. Press **Space**, or the play button in the header, to play the loop from the playhead. It wraps at its end.

## Posing and animating characters

Select an object whose model has a skin and press **P**, or click the figure in the stage bar, to enter pose mode. Press **P** or **Esc** with nothing selected to leave. The hierarchy becomes the bone list, the Inspector becomes the pose panels, and the viewport draws the skeleton: octahedral bones, joints as points, the active bone in gold and the selection in mint. Hover a bone to see its name. The layers button in the stage bar keeps bones in front of the mesh; turn it off to see them as faint outlines.

1. Click a bone to select it. Shift-click adds it or makes it active, or drops the active bone. Command-click toggles it. Drag on empty space to box-select. **[** selects the parent and **]** the children (Shift extends the selection), **M** the mirrored bones, **L** the IK chain of the active bone and **Command-A** every bone. The buttons above the bone list do the same and can also take every descendant. The list filters by name and shows a dot on bones that are posed away from rest.
2. **G**, **R** and **S** move, rotate and scale the selected bones. Press **X**, **Y** or **Z** for an axis, Shift with an axis for a plane, type a number, then **Return** to confirm or **Esc** to cancel. The menu in the stage bar chooses the space the axes and the gizmo use: local, parent, model or world. With the move, rotate or scale tool active, drag the gizmo instead. Every gesture is one undo step. **Option-G**, **Option-R** and **Option-S** clear that channel; **Rest selection** and **Rest all** clear everything. **Command-C** copies the pose of the selected bones (or of every bone), **Command-V** pastes it and **Shift-Command-V** pastes it onto the bones on the other side.
3. The **Bone** panel edits the active bone's rotation (in degrees), location and scale as offsets from rest, and shows its rest transform and its current transform in model space.
4. Turn on the IK button in the stage bar and drag the active bone to pull its chain after the pointer. Choose how many bones the chain has, whether it keeps its bend or bends toward another object, and whether the drag writes ordinary rotation keys or places a chain IK constraint whose target stays where you released it.
5. **Key into** chooses where edits go. **Stored pose** keys the object's own stack, which plays under every sequence. **Sequence** keys the open sequence: a bone channel that already has keys there keys again, **Auto-key** starts new ones, **I** keys the selected bones with the timeline's keying set, and any other edit changes the stored pose. A clip keys that authored clip at the clip's own time. **Option-I** removes the selected bones' keys at the playhead.
6. Bones appear on the timeline grouped under their object, one rotation, location or scale row per bone, with rows for layer weights, constraint influence and morph weights. The dope sheet and the graph move, scale, copy, delete and reshape them like any other key.
7. **Clips** lists the model's authored clips. **New** makes one, and clicking a clip edits it: the timeline shows its curves and the slider or **Play** previews it in the viewport without changing the saved scene. Set its name, length, loop and root-motion joint, trim, retime and loop-match it, duplicate or mirror it, or delete it if nothing plays it. **Convert** samples an imported glTF clip into an editable one, and **Export GLB…** writes the model with its authored clips for Blender.
8. **Layers** stacks clips on the object, or on the open sequence. Reorder, remove, pick the clip, choose override or additive, restrict a layer to the selected bones with **Selection**, and set its weight (the diamond keys it at the playhead), start, speed, offset and loop.
9. **Constraints** adds chain IK, aim, copy-transform and rotation-limit constraints to the active bone. Each has a keyable influence. Move point targets with the scope button or type a world position. **Bake to keys…** records the solved joints between two ticks, including both endpoints. Edit a baked bone in that range or its separate baked curves on the sequence timeline. The original tracks and constraints keep playing outside the range. **Remove bake** discards the baked edits and restores live constraints throughout. Both actions support Undo.

The circle button in the stage bar shows onion-skin ghosts at the previous and next keys. Pose mode is session state and is never saved; the bones, keys, clips, layers and constraints you edit are ordinary scene data.

## Rendering from Studio

Click the render button in the header, or press **Option-Command-R**, to open the render panel.

1. Under **Shot**, choose a sequence or the world clock, a start frame and, optionally, a frame count. A sequence renders to its end by default. **Cover** renders one shot, every shot of the sequence (one file each, named by shot), an edit with its transitions, or every shot an edit uses. Shot renders take handles in frames. For a whole sequence or edit, **Animatic** holds one pose per shot and **Contact sheet** writes one PNG with a frame of every shot.
2. Under **Image**, set the size, the frame rate and the shutter angle for motion blur. Studio shows the core renderer's message if a combination is invalid, for example a shutter too short to span a 60 Hz tick.
3. Choose a renderer. The path tracers add samples, bounces and, on Metal, denoising.
4. Under **Output**, choose an EXR or PNG sequence or a QuickTime or MPEG-4 movie. Sequences can write depth, normal, albedo, emission, motion and object passes. EXR stays scene-linear. PNG and movies use the chosen display transform. Movies choose a codec and can include audio and the game HUD. Choose a folder and a name.
5. Choose **Add to queue**. Jobs render one at a time, in order, in the background from a copy of the scene taken when you queue them, so you can keep editing. Movies encode in the background too. Each row shows the frame, progress and time left. Cancel stops after the current frame. A cancelled or failed movie leaves no file behind, and the next job starts. Resume restarts a stopped or failed job; an image sequence renders only the frames still missing from disk. Reveal opens the output in Finder.

## Simulation caches

A simulation cache stores every 60 Hz tick of a sequence, so the timeline, renders and the game can show any tick without stepping to it. See [SimulationCache.md](SimulationCache.md) for the format and the core's rules.

- **Where caches live.** Each sequence's cache is `Caches/<sequence>.mcache` in the project folder, the name render jobs and in-game baked playback look for. An unsaved scene keeps its caches in its temporary staging folder until it is saved into a project.
- **The cache bar.** With a sequence open, a thin bar over the tracks shows its cache. Baked ticks are filled and the rest is empty: green when ready, blue while baking, gold when stale and red when damaged. Hover for the status. Click for the core's reasons, verbatim, for example `entity crate1 changed`, along with the file, its size and the bake controls. The status is checked again shortly after each edit, on a copy of the scene off the main thread.
- **Baking.** **Bake** bakes the whole sequence, plus its final state. **Bake Through** stops at the end of a chosen shot, because shots and renders use their sequence's cache. **Resume** continues a partial or cancelled bake with the file's own settings. **Rebake** starts again from the current scene, and **Delete** removes the file. The bar shows the frame count and the time left, and **Cancel** stops between ticks. A bake runs on a copy of the scene taken when you click, so you can keep editing. An edit made during a bake leaves the finished cache stale, and the bar says so.
- **Precision.** **Lossless** caches are exact. **Lossy, 12-bit** caches are smaller and are for renders only: the viewport and in-game playback step live instead of reading them.
- **Offline quality.** The rate (1–16 × 60 Hz) and the rigid, liquid and fabric solver knobs apply to Bake and Rebake only. They are session settings: never saved with the scene, and never used for live play. As measured, rigid stacks converge from rate 2, fabric has converged at rate 1, and liquids converge in bulk but not at the surface.
- **Scrubbing.** When a lossless cache covers the playhead, scrubbing and playing the sequence restore cached ticks instead of stepping from the start. Ticks past the end of a partial cache step on from its last frame. The cache bar and the viewport's hints show **Cached** while the picture comes from the cache. Presenting a cached frame changes only the preview's copy. The scene, the undo history and the unsaved-changes dot stay as they were. Mute and solo change what plays, so a muted preview always steps live. Cached play ignores input and plays no simulation sounds.
- **Rendering.** The render panel's **Time** group chooses **Stepped**, **Sequence's cache** (`Caches/{sequence}.mcache`, also used by edits) or a chosen file. It also sets **Bake if missing, short or stale**, the presentation between ticks, shutter samples and curve, and a frame range. The core validates each combination, and the panel shows its message. A queued job that reads a missing, short, stale or damaged cache without **Bake if needed** is flagged in its row with the reason before it runs. A render's own bake uses the scene's quality.
- **In game.** **Play sequences from their caches in game** enables baked playback for the current Play session. Hooks, impacts, footsteps and splashes stay active. A script that edits the scene switches the sequence to live simulation. Older picture caches still work for scrubbing. [Re-bake the sequence](SimulationCache.md#playing-caches-in-game) to use its gameplay events.

## Materials in Studio

Click **Materials** at the top of the Inspector to open the material library. Each row shows a lit swatch, the material's name and how many objects use it. A waveform badge marks a material that a sequence or loop animates. Swatches render in the background and update whenever the material changes. Type in the filter field to search by name, and use the sort menu to order by name or by number of users.

- **New material** creates an empty material, copies one of the presets, or turns the selected object's own surface into a material (**From Selected Object**). That object, and any other selected objects, then use it and look the same as before.
- Click a row to edit the material below the list. You can rename it, duplicate it, or delete it. Renaming rebinds every user and retargets the material's animation tracks. **Delete…** asks what should happen to the objects that use it: keep their current look, use another material, or show their own surface. Deleting also removes the material's tracks.
- The editor covers every field: shader, base colour, metallic, roughness, emission and emission strength, and cutout; albedo, normal, ORM, emission and height maps, each with an import button; UV mapping; and the physical material. An edit applies live to every user. A drag or a run of edits to one field is a single undo step.
- The select button on a row, or **Select Users** in its context menu, selects every object that uses the material.

To give an object a material, drag a row onto the object in the viewport or onto its row in the outliner. If the object is part of the selection, the whole selection gets the material. You can also choose it in the **Shared material** section of the object Inspector, which works on a multiple selection as well.

An object's own surface fields apply on top of its material, including its emission map and emission strength. Each field that does so shows a gold dot and a button that clears it. Metallic and roughness can be pinned to any value, including 0 metallic on a metallic material. The section's menu offers:

- **Make Unique**, which gives the selection its own copy of the material;
- **Save as New Material**, which bakes the current look into a new material;
- **Clear All Overrides**, which returns the selection to the material's exact look.

While the timeline is open, the material editor shows key diamonds beside colour, metallic, roughness, emission and emission strength. They key the `material:<name>` target at the playhead, following the same rules as object properties. A field with a track keys whenever you edit it, and auto-key starts new tracks. Built-in presets can't be animated; choose **Copy to library** first.

## USD in Studio

The **File** menu has three USD commands:

- **Import USD…** reads a `.usda` or `.usdz` file into the open scene as one undo step. Meshes and textures are copied into the project's model and texture folders, and the imported objects are selected. Choose whether to place them under the selected object, and whether to bring in lights and the first USD camera. Studio then shows a summary of what came in and lists every prim it skipped or approximated.
- **Export Scene as USD…** writes the whole scene. **Export Selection as USD…** writes the selected object and its children; select exactly one object.
- Both exports choose USDA (a text layer beside a texture folder) or USDZ (a single package). They also choose the time range (the current state, a sequence, or a simulated stretch of ticks), whether deforming meshes are time-sampled, and whether to include the camera, lights and sky.

Imports and exports run in the background, and the status bar shows their progress with a Cancel button. If you edit the scene while an import is still reading, Studio drops the import and removes the files it copied, so your edit is never overwritten.

The Outliner's add menu also has **Editable Mesh**, which adds a cube, a sphere or one of the project's OBJ models as a `"mesh"` shape source. The shape fields then show the source and a smoothing angle that sets which edges render smooth.

## Shots, cameras and the edit in Studio

[Shots, cameras and edits](Shots.md) describes the data. This section covers the Studio tools for it. Every change is one undo step, and every drag is one undo step when you let go.

### Cameras

1. Choose **Camera** from the **+** menu in the hierarchy. The new camera has a 35 mm lens and is placed where the viewport is, looking the same way. Select, move and rotate it like any object. Click its outline in the viewport to select it.
2. The viewport draws every camera as a frustum with its name and an up marker. The selected camera also shows its focus plane, a dashed frame at the focus distance.
3. The Inspector's **Camera** section sets the lens by focal length or field of view, the sensor gate, the f-stop (0 for a pinhole), and the focus. Focus is either a distance or a subject. Choose the subject from the menu, or click the target button and then click the subject in the viewport. Near and far set the clip planes. With the timeline open, each field has a key diamond and keys like any property.
4. Click the eye in the Camera section, or press **Option-Command-C**, to look through the selected camera. The camera menu in the stage bar chooses a camera to look through, or **Free View**. While you look through a camera, the view shows its frame at the chosen aspect with a mask outside it. **Frame guides** in the Inspector add action-safe and title-safe areas, thirds, and a readout of the lens, f-stop and focus.
5. Turn on the lock, in the stage bar or the Camera section, to fly the camera with the usual viewport navigation. Each flight is one undo step that ends a moment after you stop. A parented camera keeps its parent and moves in its parent's space. Where the timeline animates the camera, the flight keys it at the playhead. Without the lock, navigating leaves the camera and continues from its place as the free view.
6. When the selected camera isn't the one you look through, a picture-in-picture in the corner shows its view. The button in the Camera section turns it off.
7. **Frame** (the viewfinder button) places the camera so the other selected objects fill the frame, using the core's framing solver. With an aperture and no focus subject, it also sets the focus distance.
8. **Camera move** keys a dolly, crane, orbit, look-at, follow, shake or focus pull on the selected camera over the active shot. With no camera selected, it keys the camera the view is looking through, or the sequence camera. Set the parameters and turn on **Preview path** to see the path in the viewport, then choose **Apply**. Each move is one undo step.
9. **Shot report** lists what the camera sees at the playhead, largest first, with each object's share of the frame and its distance. Choose a subject to see whether it is in focus and the depth of field.

### The shot list

Click the stack button in the header, or choose **Edit ▸ Shots**, to show the open sequence's shots in the right panel. Each row has a thumbnail rendered in the background, the shot's name, start timecode and length, and its camera.

- **+** adds a shot at the playhead. It runs to the next shot or to the end. The scissors split the shot under the playhead into two, and the second copies the first's camera and look.
- Click a name to rename it. Edits that cut to the shot follow the new name. The arrows swap a shot with its neighbour, keeping both lengths. The animation stays on its ticks, so this recuts the sequence rather than moving what happens in it.
- The camera menu on each row sets the shot's camera. Below the list, the active shot's panel sets its start and end in frames, exposure, look, a lens override, and which objects it hides or shows.
- Click a row to move the playhead to that shot. With **Look through** on in the timeline, the view follows the shot's camera.
- The pin works on one shot alone: its camera and look hold at every tick, as they do for a shot render with handles.

With a sequence open, the timeline shows the shots in a lane above the tracks. Drag an edge to retime a shot. A cut between two touching shots moves both of them. Edges snap to keys within a few points, and otherwise to frames. Click a shot in the lane to move the playhead to it.

### The edit

Click the film button in the header, or choose **Edit ▸ Edit**, to open the edit panel under the viewport. Choose an edit from the menu, or **New Edit from Shots** to cut one from the open sequence's shots in order.

- Drag a shot from the shot list onto the track to add it where you drop it. The button in the header adds the active shot after the picked clip.
- Each clip shows a thumbnail, its shot or range, its sequence and its source timecode. Drag a clip to reorder it.
- The mode in the header chooses what an edge drag does. **Ripple** trims a clip and moves everything after it. **Roll** moves the cut between two clips, so the edit keeps its length. **Slip** moves the source under a clip without changing its place or length. Every drag snaps to whole frames at the edit's rate.
- Right-click a clip for a cut, a dissolve from the clip before, or a fade in or out. Drag a transition's handle on the clip's top edge to change its length. The audio row under the track shows each clip's level, so dissolves show as crossing curves.
- The header shows record timecode from 01:00:00:00 at the edit's rate. Enter handles in frames. At 24 and 25 fps you can trim, roll or slip one frame at a time, even where adjacent frames take different numbers of simulation ticks. The export menu writes a picture EDL or an [OpenTimelineIO timeline with placed audio](Shots.md#conforming-in-an-editor).
- With the eye on, the viewport shows the edit at its playhead. Drag on the ruler or empty track to scrub. Scrubbing and play both run the core's edit player, which simulates each clip from its sequence's start exactly as a render does, so a paused frame matches the played and rendered frame at that tick. Inside a dissolve or fade the viewport shows the mixed frame, rendered at up to 1280 pixels wide. When one clip fills the frame, its shot's exposure adds to the viewport's. Scrubbing backward, or far ahead, starts the clips there again from their sequence's start, so it can take a moment on a long sequence.
- Play also plays the edit's sound, mixed as a movie mixes it, about two ticks behind the picture. Pausing fades it out over 5 ms. Scrubbing while paused is silent. The speaker button mutes the sound and the loop button starts play over at the end. Both are session settings and aren't saved with the scene.
- During play, Studio prepares the next clip a slice at a time while the current one plays, so a cut doesn't stall. A clip whose source starts late in a long sequence, after a short clip, makes the ticks before it slower. Neither scrubbing nor playing changes the document.

## Character, hair and textures

- Use glTF 2.0 or GLB for skinned meshes, joint animation and morph weights. Inspect `/models` for part count, clip names, durations and joint names. The `animate` command starts at the current tick. Use `clips` on an entity for a scheduled track, or in a sequence for local timing. Clip starts must be ordered, with no overlapping fades. Blending happens in local pose space before skinning or retargeting.
- A child bound to a named `joint` uses the parent model’s rest coordinates. Attach hats, props or grooms there. Collision shapes belong on the gameplay skeleton or its separate proxies.
- The hair recipe grows seven tapered fibers per lock from a disk centered at −height/2. Its guide follows one to eight XZ Bézier offsets toward +Y. Use **Guide physics** to set shape recovery, damping, gravity response and wind. Collision capsules use unscaled local coordinates. Equal endpoints make a sphere. Pin the scalp by placing the root disk at the hairline.
- Choose a shader per object or per imported part. Skin uses wavelength-dependent diffuse wrap and backlighting. The raster optical pass diffuses nearby skin within a depth threshold. Hair uses two highlights aligned with the texture’s V axis. Fabric adds grazing sheen and soft backlighting. The fourth linear ORM channel masks the additional direct-light response. Zero also excludes the pixel from skin diffusion.
- glTF materials can give each map its own `TEXCOORD_n` and `KHR_texture_transform`, including an extension-level `texCoord` override. Materials with one mapping keep their original maps. For a mix of mappings, import unwraps each primitive and samples its base colour, normal, occlusion, roughness, metallic, emission and supported extension maps on the new charts. Different parts of an emissive image keep their own brightness. The bake uses repeat addressing and square textures from 256 to 2,048 texels per side. Fine or heavily repeated details can lose sharpness. A missing coordinate set is an import error.
- Color textures use sRGB decoding. Normal and ORM textures are linear data. The ORM channels are occlusion, roughness and metallic. An explicit alpha cutoff uses alpha-weighted mip filtering to reduce colored fringes. Use projected UVs for world-scale tiling. Portable texture decoders accept PNG and PPM. glTF JPEG decoding requires Apple ImageIO.

### Cloth

Choose **Hanging Cloth** from the hierarchy’s add menu. You can also enable **Cloth dynamics** on a nonsolid plane with 3 to 32 cells per edge. A plane starts in XZ. A pitch of 90° hangs the sheet facing +Z. Pin its top seam, left seam, two top corners or full border. The pinned particles follow the parent, including a glTF joint.

Without a fabric preset the sheet uses the original stretch, diagonal and bend links. Choose cotton, canvas, wool, silk or nylon to use the physical solver. It solves tension along each yarn, shear between yarns and bending at each fold. Warp runs down V and weft across U. Air pressure depends on the moving triangle’s area, orientation and relative wind. Rain adds mass as the fibers absorb water. Shelter stops fresh wetting and lets the sheet dry.

Under **Shape at rest**, set **Across** to curl a strip across its width and **Along** to give it a natural bow from the seam to the tip. Each entry describes the signed turn through one equal band of the sheet. Studio displays degrees. In JSON, `cloth.fabric.foldProfile` and `cloth.fabric.dropProfile` each take one to four angles in radians between −π and π. Positive angles bend toward the front normal. Alternate signs for an S-shaped fold. With left-edge pins, Across follows V and Along follows U. Other pin patterns use Across along U and Along along V. Use several grid cells per band.

The solver eases the crosswise turn in below the seam. Gravity, collisions and wind can flatten a crease or bend it the other way. Higher `bendCompliance` makes the cloth easier to bend. Omit both profiles or set their turns to zero for the original flat rest shape. Use `preRoll` to settle a new sheet before the first shot.

`closedHem` renders a front, a back and a rounded return at the fabric’s full thickness, leaving the simulated particle count unchanged. Alpha-cut fringe stays open. World contacts use terrain, spheres and oriented boxes. Local `capsules` move with the attachment. Contact is one-way. The optional `selfCollision` pass tests a bounded set of nearby triangles and can miss crossings between edges. `clothReport` measures maximum strain, speed, area, pin count and, for physical cloth, saturation and dry and wet mass.

```jsonl
{"op":"reset","terrain":false}
{"op":"environment","weather":{"wind":[2,0,4],"rain":0.25,"wetness":0.4}}
{"op":"shape","name":"Linen","kind":"plane","radius":0.6,"height":1.8,"segments":14}
{"op":"put","name":"Banner","mesh":"Linen","pitch":1.5707963,"position":[0,0,-3],"color":[0.7,0.12,0.04],"cloth":{"pins":"top","closedHem":true,"damping":0.04,"fabric":{"preset":"cotton","foldProfile":[-0.7,1.1,-0.4],"dropProfile":[0.35,-0.45]}}}
{"op":"preRoll","ticks":75}
{"op":"clothReport","name":"Banner"}
{"op":"render","width":512,"height":384,"png":"banner.png"}
```

## Lighting and weather

Choose **Point Light** to place a world light or **Attached light** on an object to make a fixture. Local offsets follow the object’s rotation and scale. Cone axes rotate with it. Hiding the fixture or one of its parents turns the light off. A spotlight’s inner and outer half angles define full brightness and the smooth falloff to zero. Studio displays the two rings when a spotlight is selected.

The view selects up to 32 point and spot lights. For larger sets it ranks sources by intensity, color and distance to their sphere of influence. Rasterizers use a 16 × 9 screen grid to skip lights that cannot reach a pixel. The path tracers test light visibility against geometry. Rasterization uses a sun shadow map, with local light occlusion evaluated in the indirect pass. Both rasterisers look the sun shadow map up a little off the surface, along its normal and further the more the surface turns from the sun, so a smooth-shaded surface over flat facets does not shadow itself in patches the shape of the facets.

Wind is a world velocity in metres per second. The simulation integrates cloud and rain motion, so a wind reversal changes the direction of travel continuously. Rain darkens the sky, adds moving droplets and changes outdoor sound. Solid roofs intercept drops. Wetness controls the film on materials, changes the response of hair and cloth, and adds a layer to footfalls. A scene’s repeating sky track continues while a sequence overrides its appearance.

Enable `shelter` on a reverb zone to keep surfaces dry inside its oriented box. A single floor mesh can cross a doorway and remain wet outside. The acoustic blend extends beyond the walls, while the dry area stops at the walls. Surface shading uses the four room volumes nearest the camera, measured to each box’s closest point. Reflections use the same four. This limit applies only to shading. Rain geometry and physical weather queries consider every relevant shelter.

### Coastal water

In **Environment**, open **Breaking waves** under the ocean settings. Aim at an exposed face and choose **Probe** to identify it. **Add at center** puts a breaker at that XZ position, traveling in the sea’s current direction. Set **First tick** on the 60 Hz world clock and set **Repeat** to zero for a single impact. Use a low ledge to catch a sheet, a high wall to reflect the pressure or a moving hull for a wake.

[Coastal water](CoastalWater.md) walks through an example with a rock, timber and rubber. It covers how to separate a wet film from the underlying sea and how to compare multiple shots with `oceanSurvey`.

## Physics and navigation

[World physics](WorldPhysics.md) controls rigid motion, wave speed, drag, precipitation, textiles and acoustic propagation. Use **Environment → World physics** to change the scene or **Test physics** for an isolated preview. **Restart** restores the same starting state with the current test settings. **Discard** restores the document. **Apply and stop** commits the world settings only.

The material inspector can assign a substance directly or inherit one from a generated color map. Enter a positive solid percentage to derive mass. **Vibration** can solve a [closed part or thin sheet](MeshModes.md). A [compound body](CompoundBodies.md) can carry several contact faces with different coatings. See [basins](Basins.md) for flowing channels, [liquids](Liquids.md) for contained particles, and [coastal physics](OceanPhysics.md) for the offshore surface.

Box dimensions follow entity scale. Spherical colliders use the smallest dimension as their diameter. The built-in sphere mesh fits that diameter when paired with a spherical body. A standalone sphere has unit radius before scaling. A `put` that gives the built-in sphere mesh a new body makes the collider a sphere unless `collider` names another shape, so a ball rolls on the floor instead of sinking into it as a box half its drawn size. `"collider":"box"` still gives a box, and a saved scene keeps the shape it was saved with. A body can be dynamic, kinematic or a non-blocking trigger. Position a dynamic body at the root. An impulse may include the point of application, which produces angular momentum. Walking into a dynamic prop transfers a bounded horizontal impulse. The player inherits the motion of a supporting platform without producing walking sounds from platform travel.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"bob","position":[1.2,1.4,0],"mesh":"sphere","scale":[0.2,0.2,0.2],"body":"dynamic","collider":"sphere"}
{"op":"constraint","name":"pendulum","link":{"a":"bob","anchorB":[0,3,0],"length":2,"mode":"rod","wireRadius":0.012}}
{"op":"step","ticks":60}
{"op":"inspect","path":"/joints"}
```

A rod holds length, a rope goes slack under compression and a spring has a frequency in Hz and a damping ratio. A ratio of one requests critical damping. Anchor offsets are metres in each body’s rotating frame. Without body B, anchor B is a world point. Set `breakForce` in newtons for a breakable connection. `/brokenJoints` reports breaks on the most recent tick. A visible wire is optional.

Supported groups can sleep after 24 quiet ticks even when other bodies remain in motion. The solver retains their support impulses. A new contact wakes the connected group before resolving that tick. Inspect `/sleepingBodyCount` for the number of bodies in those groups. A fully stationary world can also skip the entire solver.

**Navigation** is available on a stationary visual root. Place its origin at its feet. Pick a destination on terrain or a solid floor, select walk and idle clips, then plan the route. The guide shows the collision-checked path. A facing offset of 180° adapts a model authored toward +Z. The CLI exposes `cast`, `findPath`, `navigate` and `/routes`. Use `{"op":"navigate","name":"Steward","to":null}` to stop.

The path query uses the standing controller’s dimensions, support, slope limit and headroom. It can route around a new obstacle and through an actual hole in a damaged wall. It is a bounded walking search within 512 m. It does not solve arbitrary jumping, climbing or swimming. For repeating routes, perception and local crowd avoidance, use [autonomous actors](Actors.md).

## Gameplay triggers

Give a sensor a **trigger** body. In **Player trigger**, choose actions separately for entering and leaving. A crossing can reveal one visual subtree, hide another, play a positional WAV, start a sequence, or slide a kinematic root to an absolute position. Hiding geometry does not remove collision. Move the physical door to clear the opening. Enable **Require line of sight** on an objective to block interaction through solid obstacles or the terrain.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"floor","position":[0,-0.5,0],"scale":[12,1,12],"solid":true}
{"op":"put","name":"door","body":"kinematic","position":[0,1,-2],"scale":[3,2,0.15]}
{"op":"put","name":"sensor","body":"trigger","hidden":true,"position":[0,1,0],"scale":[3,2,3]}
{"op":"trigger","name":"sensor","binding":{"enter":{"slide":{"target":"door","to":[0,4,-2],"duration":60}},"exit":{"slide":{"target":"door","to":[0,1,-2],"duration":60}}}}
{"op":"view","mode":"firstPerson","feet":[0,0,0]}
{"op":"step","ticks":31}
{"op":"assert","path":"/entities/door/position/1","equals":2.5}
{"op":"step","ticks":30}
{"op":"assert","path":"/entities/door/position/1","equals":4}
```

Entry and exit are evaluated on gameplay ticks. Set `once` to finish after the first pair. Simultaneous crossings run in volume ID order. The first sequence takes camera control. A scheduled slide continues during a sequence and pauses with the simulation. A new destination starts at the current location. Use `{"op":"slide","name":"door","to":null}` to stop a move. Inspect `/triggers` and `/slides` for progress. Occupancy and motion survive save and restore.

## Sound design

For a fully synthesized scene, set `physics.usesRecordedAudio` to false. In **Physics preview**, select an entity and enable **Solo selected object** to isolate its physical sound. The rest of the scene still simulates. In a linked Sluice project, try these commands.

```jsonl
{"op":"acoustics","name":"Fog bell","ticks":72}
{"op":"sound","path":"@renders/Shell.wav","solo":"Fog bell","seconds":5,"simulate":true}
{"op":"acousticPath","from":[1.2,0.75,0.8],"to":[0.54,0.85,-0.75]}
```

The [contact model](ContactAcoustics.md) distinguishes motion at a contact from its free vibration after release. [Water sound](FluidSound.md) uses dissipated work, pressure and entrained air. A preset supplies default physical constants for unbound surfaces. Assign a custom substance when density, damping or surface relief is known.

Import mono or stereo RIFF/WAVE files in Studio. Supported encodings are 8-, 16-, 24- and 32-bit PCM and 32-bit IEEE float, at 8–192 kHz. Individual clips are resident, with an upper limit of 16,777,216 source frames. The mixer produces stereo at 48 kHz.

A **3D point source** follows entity and joint transforms. Level is constant inside the reference distance, falls with distance, then fades smoothly to silence at the cutoff. Solid colliders and terrain muffle the signal. Trigger volumes do not occlude it. Doppler uses relative radial motion. Disable spatial playback for a stereo music bed. Select **Mute when hidden** (`onlyWhenVisible`) to follow inherited visibility. Loops retain their position on the world clock. The mixer prioritizes up to 24 sampled voices, with eight more slots for overlapping procedural footsteps.

Assign stone, wood, metal, rubber, gravel, grass, sand, snow or water to the actual supporting surface. Terrain selects a surface from height and slope. The traveler checks under each boot for both leg placement and sound. The footstep library accepts up to 32 alternatives per surface. Missing banks use procedural material sounds. Water and weather add a wet layer. Inspect `/lastFootfall` for the player’s latest contact point, side, force, surface and selected clip. `/recentFootfalls` also includes walking NPCs from the last 15 ticks.

Turn on `waterline` for a spatial source on a pile or buoy. Contact pressure drives the wash sound and the source follows the struck portion of that mesh. The authored loop, distance falloff, obstruction and room response still apply. See [Breakwater’s sound recipe](../Examples/Breakwater/Scripts/Soundscape.jsonl) and [the mooring hardware](../Examples/Breakwater/Scripts/TideLine.jsonl).

Create a hidden, nonsolid box and enable **Room acoustics**. Its oriented scale defines the room. Set wet gain, decay, high-frequency damping, outdoor ambience gain and exterior blend distance. Higher priority volumes take precedence where rooms overlap. The environment mixer controls master, ambience, effects, dialogue, music and interface levels.

## Simulation and loading

```swift
let prepared = try await Game.prepareScene(at: sceneURL)
let game = prepared.game
var audio = GameSound()
game.advance(Input(move: V3(0, 0, 4)), seconds: elapsed)
let frame = game.scene()
audio.update(game)
let stereo = audio.render(frames: 800)
```

A `Game` has one writer. Publish immutable `RenderScene` and `SoundScene` values to other threads. The async loader resolves dependencies and validates the complete level before transferring ownership. The Metal player’s reload leaves the current world in place on failure. `Game.fork()` creates independent simulation state and shares immutable geometry, textures and sound assets. `Game.save()` stores state and references. Bundle the scene to move the resource files as well.

A replay holds a duration and ordered keys. Each key replaces both movement and look input, with omitted axes at zero. Its optional action fires once. Available actions are `interact`, `impact`, `respawn`, `restart`, `fly`, `firstPerson` and `thirdPerson`. The [example input](../Examples/stormwatch.replay.json) exercises the same fixed-step path used by live play.

`respawn()` returns to the most recent checkpoint. `restartMission()` restores mission-owned state. A host that calls `try game.markLevelStart()` after setup can use `playAgain()` for a full reset, including the opening, destructible walls and triggers. The start marker shares immutable assets and stays outside save files. Use `try game.load(saved, asProgress: true)` to keep the start marker when restoring the same level.
