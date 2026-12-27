# Gameplay animation

Bind a skinned player with **Player character**. Open **Gameplay animation** and choose **Draft from player clips**. The preset calibrates movement using the travel planner and the player's walk and run strides. Optional turn and stop clips add entry searches. Use **Preview**, change forward/right velocity or turn rate and step 1, 6 or 60 ticks. The skeleton, clip weights, phase, transition and winning take belong to a private player. **Apply** and **Clear** are ordinary undoable edits. The world, film timelines and clip library stay untouched during preview.

## Reproduce on Courier

Start with the existing Courier model at asset key `courier`, with a visual-only root entity called `hero`. Submit each object separately to the agent. `Wave` and `Stride` are imported clips. The last motion holds its final frame.

```json
{"op":"avatar","entity":"hero","idle":"Wave","walk":"Stride","leftFoot":"mixamorig:LeftFoot","rightFoot":"mixamorig:RightFoot","groundFeet":true}
```

```json
{
  "op": "locomotion",
  "graph": {
    "root": "mixamorig:Hips",
    "initial": "Rest",
    "states": [
      {"name":"Rest","motions":[{"clip":"Wave"}]},
      {"name":"Travel","motions":[{"clip":"Stride","forward":1.5,"stride":1.36}]},
      {"name":"Settle","mode":"match","motions":[{"clip":"Wave","loop":false}]}
    ],
    "transitions": [
      {"from":"Rest","to":"Travel","conditions":[{"parameter":"speed","minimum":0.12}],"fadeTicks":6},
      {"from":"Travel","to":"Settle","conditions":[{"parameter":"speed","maximum":0.06}],"fadeTicks":5},
      {"from":"Settle","to":"Travel","conditions":[{"parameter":"speed","minimum":0.12}],"fadeTicks":4},
      {"from":"Settle","to":"Rest","conditions":[{"parameter":"finished","minimum":1}],"fadeTicks":5}
    ]
  }
}
```

```json
{"op":"locomotionPreview","restart":true,"inputs":[{"forward":0},{"forward":1.5,"ticks":3},{"forward":1.5,"ticks":40},{"forward":0,"ticks":6}]}
```

The reports show Rest, a half fade to Travel, Travel and the selected Settle frame. Replace Wave in Settle with an actual deceleration take when available. Switch the player to third person on a floor to drive it live. Read `{"op":"locomotion"}` for the graph and current decision. Send `{"op":"locomotion","graph":null}` to return to the original avatar driver. Unbound characters use the normal animation sampler. Explicit cutscene actors and clip keys retain precedence.

## Authoring

* The first passing transition from the active state wins. Every condition on an edge must pass its inclusive bounds. Use thresholds with separate entry and exit bands. A fade advances both states, locks out new edges until the last tick, and uses a smooth cubic weight. Zero cuts immediately. Times are simulation ticks at 60 Hz. `ticks` counts time in this state and `finished` signals the end of held takes.
* Conditions can use `speed`, `forward`, `lateral` (positive right, m/s), `turn`, `turnMagnitude` (rad/s), `grounded`, `swimming`, `ticks` or `finished`. Booleans are 0 or 1. The controller observes accepted ground travel less platform motion. Preview inputs use the same character-space units and can independently test strafing.
* Each state declares 1–16 motions. In `blend` mode, assign each clip a nominal `forward`, `lateral` and `turn`. The nearest two samples mix by inverse velocity distance. With `stride` in metres per pair of steps, contributing gaits share one distance phase. The controller's right plant is phase 0 and left is 0.5. Set `rightPlant` and `leftPlant` to the corresponding normalized positions in each take, including wrapped orders. Generated biped clips with left-first stance use 0.5 and 0 respectively. Enable foot grounding for support locking and terrain IK. A clip without a stride uses elapsed time. Set `loop` to false for a held stop.
* Choose `match` for a start, pivot or brake state. Binding bakes named glTF and PoseClip takes at 12 Hz, at most 120 intervals each and 4096 samples total. Transition searches compare root-relative ankle positions and velocities, desired direction, speed and turn, and speed over the next quarter second on travelling clips. In-place takes use the authored velocity. A stride candidate is queried at the synchronized plant phase. A held stop retains its exit tail. Searches run only on state entry and break ties by motion order then sample time. The report includes the winning frame, pose and trajectory costs, number evaluated, transition index and triggering input. Replacing a referenced clip rebakes its index. A missing clip or incompatible rig rejects the edit before publication.
* Choose the common moving ancestor of both feet as `root`. The controller owns collision and travel. The default `inPlace` policy locks horizontal root position. `removeTravel` subtracts the linear endpoint displacement before each mix, retaining cyclical sway. Both preserve vertical animation. Author the remaining channels with a seamless loop. Film accumulation and ordinary clip playback use the original curves.

Swift hosts can also build a `LocomotionPlayer` once on a `Model`, call `step` once per fixed tick and sample `parts(on:)` for an independent actor. The Game binding supplies distance, collision, platform motion, foot grounding, events and snapshot continuity. Standalone callers own those world interactions. The binding requires two distinct ankle joints and a movable common root, with explicit foot names on rigs lacking humanoid aliases. The motion index stays in memory. Save files keep the graph and validated playback cursor, including the match, outgoing take, contact phase and support point.
