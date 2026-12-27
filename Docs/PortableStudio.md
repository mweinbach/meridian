# Meridian Studio on Linux and Windows

Build **meridian-studio-desktop** in the [Desktop package](../Desktop/Package.swift). It shares Meridian's scene format, project resolver, animation curves, simulation and OpenGL renderer with the engine and player. The SDL executable also builds on a Mac with SDL3. The root package's `meridian-studio` executable is the native macOS UI.

## Build from the repository root

Use Swift 6.2 or newer, SDL3 development headers and a desktop OpenGL 3.3 core driver. The Linux offscreen check targets software Mesa.

### Linux

On Ubuntu 26.04 with the Swift toolchain already available, install the system dependencies if needed.

```sh
sudo apt-get update
sudo apt-get install libsdl3-dev pkg-config libegl-mesa0 libgl1-mesa-dri
swift build --package-path Desktop -j 3
swift test --package-path Desktop -j 3 --filter PortableStudioTests
Desktop/.build/debug/meridian-studio-desktop --verify
```

To check the actual OpenGL view and overlay without a monitor, first generate the small Foundry scene. Use a fresh PNG filename.

```sh
swift run -j 3 meridian run Examples/foundry.jsonl
SDL_VIDEO_DRIVER=offscreen EGL_PLATFORM=surfaceless LIBGL_ALWAYS_SOFTWARE=1 \
  Desktop/.build/debug/meridian-studio-desktop --scene Examples/foundry.scene.json --smoke /tmp/studio.png
```

For interactive editing, run `Desktop/.build/debug/meridian-studio-desktop --scene Examples/foundry.scene.json` from a graphical session.

### Windows x64

Use a native Swift toolchain and the MSVC x64 development tools. Extract the SDL3 **VC development** zip used by [engine CI](../.github/workflows/engine.yml). In PowerShell, point the following path at the extracted folder containing `include` and `lib`. These variables affect only this shell. Keep SDL3.dll on the search path for both tests and execution.

```powershell
$sdl = (Resolve-Path .\SDL3-3.4.18).Path
$flags = @("-Xcc", "-I$sdl/include", "-Xlinker", "/LIBPATH:$sdl/lib/x64")
$env:Path = "$sdl/lib/x64;$env:Path"
swift build --package-path Desktop -j 3 @flags
swift test --package-path Desktop -j 3 @flags --filter PortableStudioTests
$bin = swift build --package-path Desktop --show-bin-path @flags
& "$bin\meridian-studio-desktop.exe" --verify
swift run -j 3 meridian run Examples/foundry.jsonl
& "$bin\meridian-studio-desktop.exe" --scene Examples/foundry.scene.json --smoke "$env:TEMP\studio.png"
& "$bin\meridian-studio-desktop.exe" --new
```

`--verify` exercises the workspace, inspector, undo/redo, file round trip, ray pick, gameplay step and a 96 × 64 software render. It uses a temporary folder and never initializes video. The optional `--scene PATH` or `--project PATH` also copies that scene's referenced assets for the round trip. Use a small project with space for the copy. `--smoke OUTPUT.png` instead needs a working GL driver, creates a hidden window and captures two passes of the editor using the second back buffer. A Windows worker without a desktop GL driver can run the tests and `--verify`. Only a native window session can verify keyboard, mouse, display scaling, audio and gamepad behavior together.

## First edit

1. Start without arguments for a blank scene. **Project +** creates a project and entry scene in a new folder. **Open** accepts a project directory, `Meridian.project.json`, a nested scene or a standalone JSON scene. Drop a file on the window or paste a path with Ctrl+V. Enter applies a field, Esc cancels and Ctrl+A selects all.
2. Add a cube or sphere. To insert an existing OBJ or glTF model, place it and its dependencies under the project root, then use **Import model** with a path like `Models/hull.glb`. Names in the list are entity IDs. Use **Parent** to set the selected entity's parent by ID, or submit an empty field to detach it. Reparenting preserves the world transform. **Duplicate** copies the subtree. **Delete** asks for confirmation and respects references.
3. Right-drag to look, middle-drag to pan, use the wheel to dolly and W/A/S/D with Q/E to fly. Shift speeds up flight. Pick with a click or select a hierarchy row. Double-click or press F to frame. Drag a red, green or blue endpoint to move along the corresponding parent-space axis. Joint attachments use the numeric fields. **Store view** writes the free camera into the scene. Ordinary navigation leaves the authored camera intact.
4. In **Base**, drag a number horizontally or click and type the exact value. Shift-drag for fine adjustments. Channels are local XYZ, yaw/pitch/roll in radians and linear RGB. **Look** accepts a preset such as `gold`, `wood` or `glass`, a scene library name, or a blank to bake the current appearance locally. Assigning a preset replaces inline overrides. Color multiplies the assigned look. Ctrl+Z and Ctrl+Y undo and redo up to 16 edits, including object creation, hierarchy changes, material assignments and keys.
5. Use **+** beside **Base** to name a sequence. The sequence button cycles through existing takes and returns to Base. Set the first pose with **+** next to a property, then drag the bottom ruler and edit a value. Editing a channel writes a key on that property at the playhead. Return to Base for ordinary changes. **I** keys the active property, **Remove key** removes it at the current tick. Left/Right step a tick or Shift-step 30. Click the tick or duration to type a number. The clock runs at 60 ticks/s.
6. **Space** previews the take through its authored cameras. Scrubbing poses the scene without running physics. Preview starts simulation at the chosen tick. **F5** runs the authored game on its own copy. Use 1/2/3 for camera modes, WASD to move, Space to jump, F to interact or skip, Backspace to respawn. F5 or Esc returns to the editor. Neither preview nor play changes the saved world.
7. Ctrl+S saves. Ctrl+Shift+S copies the scene and any needed file assets to a new location. Saving a nested scene leaves the project entry and folder settings intact. A stale on-disk scene blocks Save. Use a new filename or reopen. Ctrl+O opens, Ctrl+N starts fresh and Ctrl+Q quits. A + before the filename marks unsaved changes. Opening another document or quitting while dirty requires an explicit discard.

## Authoring a take

**Group**. Shift-click or Ctrl-click in the viewport or hierarchy to toggle objects. Ctrl+A selects the tree outside a text field. Shift+Up/Down toggles adjacent rows. Esc clears selection. F frames the selection. The Object panel shows group tools when several rows are selected. Enter a displacement in metres, a Y rotation in degrees or a uniform scale factor. The pivot is the mean of the selected roots. A selected child follows its selected parent once. Press I to key the starting transforms, scrub to a later tick and move the group. One undo restores the whole group. Click a single row before duplicating, deleting or changing a material.

**Mesh**. Frame a cube. Use Prev, Next or the numeric face field to choose a zero-based face. The gold outline follows the local cage. Extrude or inset by a distance in mesh units, subdivide the whole surface, or remove the last stack entry. The first edit on a shared mesh creates a separate recipe for this instance. A model import starts with part zero and retains its other parts. Collision geometry and skin weights are separate from polygon authoring.

**Curve**. Select an animated entity, take, property and axis. With a group selected, Curve shows the last selected object and edits only that object. Click a gold key or seek its tick. Edit its value and outgoing interpolation, or move linked keys to a whole tick between their neighbours. For a Bezier segment, click In slope or Out slope to enter two offsets from the key, measured in ticks and channel units. Incoming ticks are negative. Auto restores automatic handles. Rotations use linked orientation interpolation. The ruler still scrubs the full take. Fractional keys imported from other tools are preserved.

**Pose**. Import a skinned glTF or GLB. Step through joints or click the name to search. Edit rotation in yaw, pitch and roll radians, translation in local XYZ metres, or scale as XYZ factors. Enter three space-separated numbers. Each edit writes just that joint channel at the current take tick or the Base world clock. Unkey removes that channel's key. The gold marker indicates the evaluated joint. Constraints can alter its final pose.

**Film**. Choose a take. In free view, navigate and use Camera key at two ticks. Through camera reviews framing while scrubbing. Preview plays the take live in OpenGL. Start + ticks takes two space-separated integers, the first tick and a count of 1–600 ticks inside the take. Size takes width and height from 64 × 64 to 1920 × 1080. Cycle 24/30/60 fps and PNG/EXR, then export to a **new folder** under an existing directory. Relative paths use the scene's asset root. The portable software renderer uses a snapshot including unsaved edits, stepping simulation from zero. Cancel leaves completed frames in place. The output is a numbered image sequence. Metal, hardware encoding, movie codecs and muxed audio are unavailable here.

## Native verification checklist

Create a scratch project. Add two objects, parent one under the other, frame the child and pick it from the viewport. Change a transform and roughness, undo and redo, then save. Create a take with position keys at ticks 0 and 60, seek to 30 and preview it. Stop, play the level, move, stop and save again. Reopen the project manifest and check the hierarchy, material, base transform and keys. Open its entry scene with the CLI or native Mac Studio to check interoperability. Resize the window and repeat the pick on a scaled display.

For the headless pass, use the platform test command above with `--filter PortableStudioTests`, then run `--verify` without video. The check also extrudes a face, edits a keyed group, changes interpolation, reloads the scene, lays out all five tabs and checks two real PNGs from a four-tick software job at 96 × 64. Scratch outputs are removed on exit. The rig test uses the repository's Courier glTF.

In a native Linux or Windows window, Shift-click the two hierarchy rows and exercise the group controls at ticks 0 and 60. Confirm that a single undo removes both new keys. Switch focus mid-drag and verify that the released mouse leaves no drag or prompt. Try Ctrl+A and Ctrl+Z while a numeric field is open. Esc should cancel the field without changing selection or history. Change the mesh, retime a key and add a rotation key on a skinned actor. Save, reopen and review through the take camera. Export `0 4` at 30 fps and `96 64` to a new folder. Inspect both PNGs. Try a movie filename and an existing folder, then cancel a longer job. Check that quitting a dirty scene still asks for explicit discard.

The compact stroke font displays uppercase Latin labels and substitutes unsupported glyphs. Stored IDs and paths keep their original spelling. Existing actor tracks and physics restrictions are enforced by the engine. World loops, poses and drivers can further affect the drawn pose. A seek samples the shot directly and does not reconstruct earlier simulation history.
