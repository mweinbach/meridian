# Autonomous actors

[Pier Bell](../Examples/PierBell.jsonl) builds a 2.6 m landing with railings and four travelers. From the repository root, run `swift run -c release meridian run Examples/PierBell.jsonl`. The script starts from a reset scene, sends a positional bell cue, then walks a first-person player into view. It checks two listeners and the lookout before printing the routes. No imported model, sound file or rendering device is required.

## Direct a scene

1. Place a stationary visual root at foot height on terrain or a solid pier. Keep bodies and colliders off its hierarchy. Use an imported rig with the walk and idle clips in **Navigation**, or select **Behavior → Use built-in traveler** for the engine's walking figure. The latter replaces just the root visual at the traveler's natural size. Stopping restores the authored mesh.
2. Pick a destination in **Navigation** and click **Add patrol stop** in **Behavior**. Repeat for the return leg. Set the dwell in seconds and optionally pick **Look here**. With no stops the actor stands watch. Choose the player or another root with its origin at the feet, the sight reaction, range, cone and memory.
3. Click **Start behavior** or **Apply & restart**. Each installation is one undoable scene edit. A director actor track suspends the behavior clock. The selected actor's teal path shows remaining corners. Indigo marks stops, cyan shows the cone, green tracks the latest visible sample, yellow marks memory and red marks a blocked destination. Enable guides during play to watch a reaction. Pick a point and press **Signal** to interrupt nearby patrols.

The same controls are available to projects using the engine or JSON operations. For example, after placing two visual roots on a supported deck, a lookout can chase a courier, search at its last known position and resume the interrupted stop.

```jsonl
{"op":"agent","name":"Lookout","traveler":true,"patrol":[[0,0,-6],[0,0,3]],"waitTicks":120,"lookAt":[5,1,0],"target":"Courier","reaction":"follow","fieldOfView":105,"sightRange":12,"memoryTicks":180,"followDistance":1.6}
{"op":"signalAgents","point":[0,0,-2],"radius":10}
{"op":"step","ticks":30}
{"op":"inspect","path":"/routes/Lookout/agent"}
```

Use `Game.setAgent(_:on:speed:yawOffset:walkClip:idleClip:)` with an `AgentPlan` to apply the same plan from Swift. An absent target watches the player in first- or third-person mode. `game.signalAgents(at:radius:)` accepts a walkable point in meters, so a game event or bell can provide a cue without coupling AI to an audio device. It returns the listeners. Memory zero disables hearing. A cue is a simulation input and plays no audio by itself. Use `game.stopNavigation(id)` or `{"op":"navigate","name":"Lookout","to":null}` to remove the behavior. An explicit navigation destination also replaces it.

## Decision order and limits

- Sight interrupts patrol and takes priority over cues. A horizontal cone and finite eye-to-chest segment test the player or one named target against solids and sampled terrain. Trigger volumes do not occlude. Visual roots without colliders do not occlude one another. Forward is −Z before yaw and the model facing adjustment. Use 360° for all directions.
- **Look** turns to the observed point. **Follow** closes to the selected gap, then faces the target. **Investigate** approaches a sighting or cue. After losing a follower’s target the actor investigates its remembered point without reading a hidden transform. **Flee** samples supported escape directions and tries to increase distance. **Ignore** disables sight. A cue can still interrupt if memory is enabled. Once memory expires the patrol resumes its saved index and remaining dwell.
- Sorted IDs and the 60 Hz tick distribute work for up to 128 autonomous actors. At most eight sight slots and two searches run per tick, with at most 384 node expansions per search. Each eye ray has at most 200 terrain probes. Position changes over 35 cm refresh a moving goal after a 15-tick cooldown. Keep consecutive stops within 96 m on connected surfaces. A blocked search retries after 60 ticks in its next planning slot.
- Each actor reserves a 0.64 m gap from nearby autonomous walkers and yields to the last player pose. A sidestep needs support and headroom. Walkers queue when both shoulders are blocked. A single-file passage needs a passing bay or a shared direction to avoid gridlock. Actors are visual walkers, so the player can still walk into them.
- Inspect `/routes/<id>/status`, `path`, `waypoint` and `agent`. The latter stores the plan, patrol cursor, selected action, stimulus, timers, search and observation ticks, movement, yielding and blockage. A temporarily missing named target leaves only the remembered position. Ordinary single routes omit `agent`.

The headless crowd benchmark compares 32 agents over 180 fixed steps, reverses insertion order, restores a checkpoint and tests a closed gate. It reports elapsed time for the host and asserts work limits independent of wall time.

```sh
swift test -c release --filter AgentCrowdBenchmarkTests
swift test --filter 'AgentBehaviorTests|AutonomyCommandTests|AgentEditingTests|NavigationTests'
```
