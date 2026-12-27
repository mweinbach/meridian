# Gameplay graphs

## Double-press door

Run `meridian run Examples/DoorPuzzle.jsonl` from a scratch workspace with the recipe available there. It writes `DoorPuzzle.scene.json` before playing. The remaining commands press the switch, check the timer, press again, check the open door and print the node trace. The fixture uses built-in meshes and no external assets.

Open the saved scene in Studio. Select the hidden `pad` trigger in the outliner and choose **Gameplay graph → Edit nodes** in the inspector. Raise the integer parameter `window` from 90 to 180, then Apply. In first-person Play, stand on the brass plate facing the door and press F. The amber strip lights for three seconds. Press F again before it goes dark to raise the gate. Letting it expire clears the code so the player can retry. Expand **Gameplay trace** to see the branch outcomes, remaining ticks and local assignments. Stop restores the pre-play scene.

## Authoring

Each entity can own one named component. A tick-only graph can live on any entity. Player events use a trigger body. The simple Trigger panel and its existing bindings still work independently. Add a node while an output is empty to connect it automatically, or choose the destination on the right. Gold denotes the false output on branches. Select a card to change its ID, fields or links. Drag cards to arrange the canvas. Draft undo/redo covers intermediate changes, Cancel discards them and Apply creates one scene undo entry. Applying a replacement resets that instance's state.

The JSONL `logic` operation takes `name` (owner ID) and `graph` (the full component definition, or null to detach). `schema` describes `logicGraph`, `logicNode`, `triggerAction` and `slide`. For example, add this to an existing trigger named lobby.

```json
{"op":"logic","name":"lobby","graph":{"name":"Greeter","parameters":{"welcome":"Hello"},"locals":{"caption":""},"nodes":[{"id":"cross","kind":"enter","next":"remember"},{"id":"remember","kind":"set","variable":"caption","source":"welcome"}]}}
```

Parameters are read-only. Each instance gets its own mutable local values. JSON declarations use boolean, integer or string literals, with at most 32 distinct names and 256 UTF-8 bytes per text value. A node reads either a literal `value` or a named `source`. There is no expression evaluator or host callback.

| Kind | Behavior |
| --- | --- |
| enter, exit | Player crosses the owner's trigger boundary |
| interact | Player presses F or the controller interaction button inside the volume. Input, replay and the agent use the same interaction path. Multiple presses before the step coalesce. |
| tick | Runs every gameplay step |
| branch | Read `variable`, test against the operand, follow `next` on success and `otherwise` on failure. The default is `equal`. Integers also support `less` and `greater`. |
| set | Assign a matching operand to a local named by `variable` |
| wait | Resume at `next` after 1…216000 gameplay steps using an integer literal or parameter. Starting a pending wait again preserves its original deadline. |
| action | Reuse a trigger action to show or hide an entity, play a spatial sound at the owner, slide a kinematic root to an absolute world position, or play a cutscene. Combine actions in one node or chain nodes. |

Wire outputs to non-event IDs. Events and waits need a `next`, branches need at least one output and other paths can end. Each event may occur once per component. Apply, the agent operation and scene load reject malformed types, missing references, duplicate IDs, islands and cycles, including cycles through waits.

## Timing and debugging

Gameplay advances at 60 Hz and suspends during sequences. Legacy bindings run first. Components run in sorted owner-ID order. Each processes expired waits in authored order, the entry or exit edge, an accepted interaction, then tick. Presses are accepted for every overlapping interaction volume, alongside the existing objective check. A press during a cutscene retains the skip behavior. The first sequence request wins. Every other action on that step still runs.

The scene allows 64 components, each with 64 nodes and eight wait nodes. Each start follows one path of at most 64 nodes. Each wait stores at most one deadline. The latest 128 visits are session diagnostics at `/logicTrace`, including the originating event or timer, node, owner, tick and result. `inspect` at `/logic/pad` returns the definition, live locals, timers, overlap latch and pending press. Saving and restoring preserves those fields. The visit list starts fresh on load and stays out of replay and scene bytes.
