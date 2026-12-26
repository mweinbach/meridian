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

## Native verification checklist

Create a scratch project. Add two objects, parent one under the other, frame the child and pick it from the viewport. Change a transform and roughness, undo and redo, then save. Create a take with position keys at ticks 0 and 60, seek to 30 and preview it. Stop, play the level, move, stop and save again. Reopen the project manifest and check the hierarchy, material, base transform and keys. Open its entry scene with the CLI or native Mac Studio to check interoperability. Resize the window and repeat the pick on a scaled display.

This is a single-selection editor. It preserves engine data for subsystems without a panel. The macOS graph editor, modeling, sculpting, rigging, film export and agent panels remain outside this host. The compact stroke font displays uppercase Latin labels and substitutes unsupported glyphs. Stored IDs and paths keep their original spelling. Existing actor tracks and physics restrictions are enforced by the engine. World loops, poses and drivers can further affect the drawn pose. A seek samples the shot directly and does not reconstruct earlier simulation history.
