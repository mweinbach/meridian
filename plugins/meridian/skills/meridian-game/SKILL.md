---
name: meridian-game
description: Make a playable level in Meridian. Walk around in first or third person with a character, set up missions, objectives and checkpoints, trigger zones that open doors or play sounds, lifts and moving platforms, NPCs that walk to a point, ambient sound and room reverb, rain, wind and a day-night cycle. Record input replays to test a level, profile it and package a build. Use when the user wants a game, level, quest, player or gameplay, or asks what game logic Meridian can do without code.
---

# Meridian game

A Meridian game is a scene plus data: a player, one linear mission, trigger volumes, kinematic movers, routes, sound and weather. The world runs at 60 Hz; `step` with `move` stands in for the keyboard. Read the `meridian` skill first for projects, `put`, `render` and `save`, and `meridian-physics` for bodies and joints.

## What a level can and cannot do

There is no scripting language. Game logic is the data below and nothing else.

Available as data:

- A player in `firstPerson` or `thirdPerson` that walks, runs, jumps, swims and rides kinematic bodies. An `avatar` draws a skinned character for it.
- One mission: an ordered list of up to 256 steps. A step completes when the player comes within `radius` of its target (`automatic`) or presses interact there. On completion it can `hide` the target, `reveal` another entity, play a `cutscene` and record a `checkpoint`.
- Trigger volumes that, on player enter or exit, `show` or `hide` an entity, `slide` a kinematic body, play a `sound` or start a `cutscene`. `once` makes them fire a single time.
- Kinematic movers: `slide` to a point, constant `velocity` or `spin`, and `navigate` for an actor walking a route found around solids.
- Physics from `meridian-physics`: joints, motors, breakable walls, water. Anything that moves by physics is gameplay too.
- Spatial sound emitters, one-shot `playSound`, footstep banks, reverb zones, weather, a day cycle, cutscenes with captions.

Not available: variables, counters, scores, health, damage to the player, inventory, enemies that chase or attack, branching or parallel missions, timers that change gameplay (cutscene and loop keys change only visuals and sound), spawning entities during play, kill planes, looping back-and-forth movers. A player who walks off an edge falls forever. If the user wants one of these, say so plainly and offer the nearest data version: a trigger that slides a hazard, a checkpoint before a drop, a route the guard walks once.

## Which operation for which job

| Job | Operation |
| --- | --- |
| Become the player, teleport | `view` with `mode` and `feet` |
| Drive the player in a script | `step` with `move` [right, up, forward] in m/s and `look` [yaw, pitch] in rad/s |
| Character model for the player | `avatar`; see [references/avatar.md](references/avatar.md) |
| Objectives, checkpoints | `mission` with `steps`; `interact`, `respawn`, `restartMission` |
| Zone that does something | `put` with `body:"trigger"`, then `trigger` with `binding` |
| Door, lift, moving platform | `put` with `body:"kinematic"`, then `slide`, `velocity` or `spin` |
| NPC that walks somewhere | `findPath` to test, `navigate` to walk |
| Looping sound on an object | `put.audio` (an `emitter`) with a registered WAV |
| One-shot sound | `playSound`, or `sound` in a trigger action |
| Footstep sounds | `put.surface` on floors; `footsteps` to replace samples |
| Room echo, roof that keeps rain out | `put.reverb` on a hidden box, `shelter:true` |
| Rain, wind, day and night | `environment` with `weather` and `cycle`; read back with `weatherReport` |
| Scripted camera scene | `cutscene`, `director`, a mission step's `cutscene` |
| Play recorded input | `replay` with a `.json` input file |
| Frame time, audio cost | `profile` |
| Ship it | `packageScene`, or `meridian bundle` from the shell |

Read state with `inspect` at `/player`, `/missionStatus`, `/triggers`, `/routes`, `/slides`, `/currentEnvironment` and `/replay`, and fail a script with `assert`. Full guides: `meridian docs Authoring`, `meridian docs CoastalWater` for a finished level.

## A level with a gate, a mission and a checkpoint

```jsonl
{"op":"reset","terrain":false,"seed":11}
{"op":"environment","sunDirection":[-0.4,0.7,0.5],"fogDensity":0}
{"op":"put","name":"Floor","solid":true,"surface":"stone","position":[0,-0.5,-4],"scale":[12,1,20],"color":[0.45,0.45,0.43]}
{"op":"put","name":"WallL","solid":true,"position":[-3.5,1.5,-6],"scale":[3,3,0.3],"color":[0.55,0.5,0.45]}
{"op":"put","name":"WallR","solid":true,"position":[3.5,1.5,-6],"scale":[3,3,0.3],"color":[0.55,0.5,0.45]}
{"op":"put","name":"Gate","body":"kinematic","position":[0,1.5,-6],"scale":[4,3,0.3],"color":[0.45,0.28,0.16]}
{"op":"put","name":"Plate","body":"trigger","hidden":true,"position":[0,1,-3],"scale":[3,2,2]}
{"op":"trigger","name":"Plate","binding":{"enter":{"slide":{"target":"Gate","to":[0,4.6,-6],"duration":60}},"once":true}}
{"op":"put","name":"Relic","mesh":"sphere","position":[0,1,-10],"scale":[0.3,0.3,0.3],"emission":[4,2,0.5]}
{"op":"put","name":"Exit","position":[0,0.05,2],"scale":[1.5,0.1,1.5],"color":[0.2,0.8,0.3]}
{"op":"mission","title":"Fetch the relic","steps":[{"title":"Step on the plate","target":"Plate","radius":1.5,"automatic":true,"checkpoint":true},{"title":"Take the relic","target":"Relic","radius":2,"hide":true},{"title":"Return to the pad","target":"Exit","radius":1.5,"automatic":true}]}
{"op":"view","mode":"firstPerson","feet":[0,0,3]}
{"op":"step","ticks":90,"move":[0,0,4]}
{"op":"assert","path":"/missionStatus/completedCount","equals":1}
{"op":"assert","path":"/triggers/Plate/inside","equals":true}
{"op":"step","ticks":60}
{"op":"assert","path":"/entities/Gate/position/1","min":4.5,"max":4.7}
{"op":"step","ticks":90,"move":[0,0,4]}
{"op":"assert","path":"/missionStatus/canInteract","equals":true}
{"op":"interact"}
{"op":"assert","path":"/entities/Relic/hidden","equals":true}
{"op":"respawn"}
{"op":"assert","path":"/player/feet/2","min":-2,"max":-1}
{"op":"step","ticks":90,"move":[0,0,-4]}
{"op":"assert","path":"/missionStatus/finished","equals":true}
{"op":"view","mode":"fly"}
{"op":"render","width":640,"height":360,"png":"@renders/game-level.png","viewpoint":{"position":[7,6,6],"lookAt":[0,1,-5],"fovY":0.8}}
```

Walking speed is the length of `move`: 4 m/s for 90 ticks is 6 m. The trigger is a hidden `body:"trigger"` box. The relic step has no `automatic`, so it waits for `interact` within 2 m; `/missionStatus/canInteract` says when that works. `respawn` returns to the pose recorded when the checkpoint step completed, here about 1.5 m short of the plate's centre, and keeps progress. Save the scene before testing it like this: a live `step` changes what `save` writes.

## Lifts, ferries and a guard

```jsonl
{"op":"reset","terrain":false,"seed":12}
{"op":"environment","sunDirection":[-0.4,0.7,0.5],"fogDensity":0}
{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[40,1,40],"color":[0.4,0.42,0.4]}
{"op":"put","name":"Ledge","solid":true,"position":[0,1.5,-3.5],"scale":[3,3,4],"color":[0.55,0.5,0.45]}
{"op":"put","name":"Lift","body":"kinematic","position":[0,0.15,0],"scale":[3,0.3,3],"color":[0.3,0.45,0.7]}
{"op":"put","name":"LiftZone","body":"trigger","hidden":true,"position":[0,2.5,0],"scale":[2.4,5,2.4]}
{"op":"trigger","name":"LiftZone","binding":{"enter":{"slide":{"target":"Lift","to":[0,2.85,0],"duration":120}},"exit":{"slide":{"target":"Lift","to":[0,0.15,0],"duration":120}}}}
{"op":"view","mode":"firstPerson","feet":[0,0,4]}
{"op":"step","ticks":60,"move":[0,0,4]}
{"op":"assert","path":"/player/supportID","equals":"Lift"}
{"op":"step","ticks":130}
{"op":"assert","path":"/player/feet/1","min":2.95,"max":3.05}
{"op":"step","ticks":45,"move":[0,0,4]}
{"op":"assert","path":"/player/supportID","equals":"Ledge"}
{"op":"step","ticks":130}
{"op":"assert","path":"/entities/Lift/position/1","min":0.14,"max":0.16}
{"op":"put","name":"Ferry","body":"kinematic","position":[8,0.15,0],"scale":[3,0.3,3],"velocity":[1,0,0],"color":[0.7,0.45,0.3]}
{"op":"view","mode":"firstPerson","feet":[8,0.3,0]}
{"op":"step","ticks":120}
{"op":"assert","path":"/player/feet/0","min":9.9,"max":10.1}
{"op":"put","name":"Ferry","velocity":[0,0,0]}
{"op":"shape","name":"Disc","kind":"cylinder","radius":0.3,"height":0.04}
{"op":"put","name":"Wall","solid":true,"position":[-6,1.5,-8],"scale":[8,3,0.4],"color":[0.55,0.5,0.45]}
{"op":"findPath","from":[-6,0,-3],"to":[-6,0,-13]}
{"op":"put","name":"Guard","mesh":"Disc","position":[-6,0,-3],"color":[0.2,0.2,0.2]}
{"op":"put","name":"GuardBody","parent":"Guard","position":[0,0.9,0],"scale":[0.5,1.8,0.4],"color":[0.2,0.3,0.8]}
{"op":"navigate","name":"Guard","to":[-6,0,-13],"speed":2}
{"op":"step","ticks":450}
{"op":"assert","path":"/routes/Guard/status","equals":"arrived"}
{"op":"assert","path":"/entities/Guard/position/2","min":-13.1,"max":-12.9}
{"op":"view","mode":"fly"}
{"op":"render","width":640,"height":360,"png":"@renders/game-movers.png","viewpoint":{"position":[13,8,-17],"lookAt":[1,0.5,-5],"fovY":0.85}}
```

The lift zone reaches above the lift's top stop. A zone that ends lower fires `exit` on the way up and sends the lift back down under the player. A kinematic body with `velocity` keeps moving until you change it; there is no back-and-forth mover, so reverse it with another `put` or use two trigger edges as above. `navigate` moves a root that is not a body and has no solid children; give the root a small `shape` as a base, because a bare root draws a white cube. Pass `walkClip` and `idleClip` to animate a skinned actor along the route.

## Sound, a sheltered hall, rain and a day cycle

```jsonl
{"op":"reset","terrain":false,"seed":13}
{"op":"physics","usesRecordedAudio":false}
{"op":"put","name":"Anvil","solid":true,"position":[0,-0.01,0],"scale":[1.2,0.02,0.7],"physicalMaterial":"metal","vibration":{}}
{"op":"put","name":"Hammer","mesh":"sphere","collider":"sphere","body":"dynamic","position":[0,0.5,0],"scale":[0.1,0.1,0.1],"physicalMaterial":"metal","solidFraction":1}
{"op":"sound","simulate":true,"solo":"Anvil","seconds":1,"path":"@audio/clang.wav"}
{"op":"remove","name":"Hammer"}
{"op":"remove","name":"Anvil"}
{"op":"physics","usesRecordedAudio":true}
{"op":"asset","name":"clang","kind":"audio","path":"@audio/clang.wav"}
{"op":"environment","sunDirection":[-0.4,0.7,0.5],"fogDensity":0}
{"op":"put","name":"Floor","solid":true,"surface":"wood","position":[0,-0.5,0],"scale":[30,1,30],"color":[0.5,0.38,0.25]}
{"op":"put","name":"Roof","solid":true,"position":[0,3.1,0],"scale":[6,0.2,6],"color":[0.4,0.3,0.25]}
{"op":"put","name":"PostA","solid":true,"position":[-2.8,1.5,-2.8],"scale":[0.3,3,0.3],"color":[0.4,0.3,0.25]}
{"op":"put","name":"PostB","solid":true,"position":[2.8,1.5,-2.8],"scale":[0.3,3,0.3],"color":[0.4,0.3,0.25]}
{"op":"put","name":"PostC","solid":true,"position":[-2.8,1.5,2.8],"scale":[0.3,3,0.3],"color":[0.4,0.3,0.25]}
{"op":"put","name":"PostD","solid":true,"position":[2.8,1.5,2.8],"scale":[0.3,3,0.3],"color":[0.4,0.3,0.25]}
{"op":"put","name":"Hall","hidden":true,"position":[0,1.5,0],"scale":[6,3,6],"reverb":{"wet":0.5,"decay":2.2,"damping":0.4,"shelter":true}}
{"op":"put","name":"Bell","mesh":"sphere","collider":"sphere","body":"kinematic","position":[0,2.4,-2],"scale":[0.4,0.4,0.4],"color":[0.8,0.6,0.2],"metallic":1,"audio":{"clip":"clang","loop":true,"referenceDistance":2,"maxDistance":15}}
{"op":"environment","weather":{"rain":0.8,"wind":[4,0,1],"wetness":0.6},"cycle":{"duration":3600,"keys":[{"tick":0,"sunDirection":[0.2,0.9,0.3],"sunColor":[5,4.5,4],"fogDensity":0},{"tick":1800,"sunDirection":[0.9,0.05,0.2],"sunColor":[3,1.2,0.4],"fogDensity":0.002}]}}
{"op":"view","mode":"firstPerson","feet":[0,0,1]}
{"op":"step","ticks":2}
{"op":"weatherReport"}
{"op":"sound","simulate":true,"seconds":1,"path":"@audio/hall.wav"}
{"op":"step","ticks":900}
{"op":"assert","path":"/currentEnvironment/sunDirection/1","min":0.4,"max":0.75}
{"op":"view","mode":"fly"}
{"op":"render","width":640,"height":360,"png":"@renders/game-hall.png","viewpoint":{"position":[5,2.5,9],"lookAt":[0,1.4,0],"fovY":0.8}}
```

The first block records a real strike into a WAV without outside files; any WAV registered with `asset` works the same way. `sound` records what the player hears: about -0.4 dBFS for the strike, about -5 dBFS for the bell under the roof. Inside the `shelter` box `weatherReport` gives `sheltered:true` with rain, wetness and wind 0, and the floor under the roof stays dry. The cycle interpolates `sunDirection`, `sunColor` and `fog` between keys and repeats every `duration` ticks.

## Test with a replay, profile, package

A replay is a JSON input track. No operation writes one; create the file with your own file tools, for example `Scripts/walk.replay.json` in the project:

```json
{"duration":240,"keys":[{"tick":0,"move":[0,0,4]},{"tick":90,"move":[0,0,0],"action":"interact"},{"tick":120,"look":[1.2,0]},{"tick":160,"look":[0,0],"move":[0,0,4]}]}
```

`tick` counts from the `replay` call. Each field holds until a later key changes it; `step` ignores its own `move` while a replay runs. `action` fires once and is one of `interact`, `impact`, `respawn`, `restart`, `fly`, `firstPerson`, `thirdPerson`. Then `{"op":"replay","path":"@scripts/walk.replay.json"}`, `step` for the duration and `assert` the outcome. `/replay` shows progress and disappears when the track ends.

```jsonl
{"op":"profile","frames":60,"move":[0,0,2]}
{"op":"packageScene","path":"@builds/Hall"}
{"op":"assert","path":"/tick","equals":902}
```

`profile` runs a copy for `frames` ticks, so the live tick stays at 902, and reports render, scene, simulation and audio milliseconds against the 16.7 ms budget; `backend:"metal"` measures the real player. `packageScene` writes `main.scene.json`, `resources.json` and every asset the scene uses into a new folder. From a shell, package a saved scene and play it:

```sh
meridian bundle Scenes/main.scene.json Builds/Hall2
meridian-metal --scene Builds/Hall2/main.scene.json --view firstPerson
```

In the player: WASD move, Shift sprint, Space jump, F interact, Backspace back to the checkpoint, Return restart a finished mission.

## Mistakes

| What you see | Cause and fix |
| --- | --- |
| The player stops at a platform's edge | The player steps up 0.3 m but not 0.4 m. Lower the top, add a ramp or step, or jump with `move` up. |
| The lift stops halfway and goes back down | The trigger zone ends below the lift's top; the player leaves it on the way up. Make the zone span the whole ride. |
| A trigger never fires | Triggers react to the player only, not to bodies. The player must be in `firstPerson` or `thirdPerson`, and the volume needs `body:"trigger"`. |
| A mission step never completes by walking | Without `automatic` it waits for `interact`. Distance runs from the target's centre to the player's body, feet to 1.86 m, so a target above head height needs a larger `radius`. |
| `Move within 1.0 meters of Goal to interact` | `interact` out of `radius`. Walk closer or raise `radius`. |
| `steps[0].target: no entity named Nope` | Create the target before `mission`. It may be hidden. |
| `Missing field: title for nonempty steps` | `mission` needs a `title`. |
| `invalidEntity("Bot")` from `navigate` | The actor is a body or has solid children. Navigate a plain root and put visuals under it. |
| `noSupport` from `findPath` or `navigate` | The destination is inside a solid or over nothing. Pick a point on a floor. |
| The guard is a white cube sunk in the floor | A root without `mesh` draws the unit cube. Give it a small `shape`, as above. |
| `Loop Swing: Tracks move Door, which carries the collider Door. Physics stays authoritative; animate a visual-only subtree.` | `sceneLoop` and cutscene tracks cannot move colliders. Move a kinematic body with `slide` or `velocity`. |
| The player falls forever | There is no kill plane. Fence the edges, or give a `checkpoint` and use `respawn`. |
| An emitter is silent | `physics.usesRecordedAudio` is false, the listener is beyond `maxDistance`, or `onlyWhenVisible` is set on a hidden entity. |
| `Expected a .json file` from `replay` | The input track is JSON, not JSONL. |
| `Expected a .jsonl path and at least one command` | `writeScript` only writes JSONL; write a replay file with file tools. |
| `... already exists. Choose a new folder for the package` from `packageScene` or `bundle` | Packages never overwrite. Use a new `path` or folder. |
