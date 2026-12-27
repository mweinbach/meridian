# Last Ferry

A ferry waits off a dark landing. Ivo, its keeper, offers a lamp to Rue, a late
passenger. There's a child on the boat who always taps the window twice.

The cut runs **2 minutes 20 seconds** at 30 fps. There are ten editable takes,
two original jointed figures, one hurricane lamp and a playable night shift.
The current mix has rain, wash, boards, relays, a hand generator and a bell.
The characters' lines are **captions only**. There are no recorded voices.

## Make a project

From the repository root with a built CLI, use a fresh destination. Move a
previous working copy first if you've edited it. The [recipe](Create.jsonl)
leaves the workspace link alone. The CLI expands its script, audio and scene
aliases into project-local paths. The production uses the existing effects in
[Audio](../Audio) and [Breakwater](../Breakwater/CREDITS.md#sound). The set,
actors, boat and lantern are editable primitives and mesh recipes.

```sh
m="$PWD/.build/release/meridian"
p=".meridian/LastFerry"
"$m" run Examples/LastFerry/Create.jsonl
cp Examples/LastFerry/{Master.job.json,Preview.job.json,Dialogue.tsv} "$p/"
cp Examples/LastFerry/{Walkthrough.json,Verify.jsonl} "$p/Scripts/"
"$m" call renderJob '{"path":"Preview.job.json"}' --project "$p"
```

Open `.meridian/LastFerry/Meridian.project.json` in Studio. Choose **Last Ferry**
in the edit timeline. Each clip links to a named shot of a sequence in the same
document. The two leading characters are **Ivo** in the wide hat and **Rue** in
the red hood. To change their performances, expand those roots for the head,
coat, sleeve pivots, palms, scarf and facial controls. Transform keys are local
to the parent. Mains power, rain, the ferry's signal and the mix have curves
alongside the actor and camera tracks.

## Picture and sound notes

Record and sequence clocks use 60 ticks per second. Record intervals below
exclude their out point. The [preview job](Preview.job.json) samples one
256 × 144 software PNG from each shot. Frame 1 is tick 0. Re-running this job
overwrites the ten review files in `Renders/`.

| Time | Take and shot | Frame | Action to check |
| --- | --- | ---: | --- |
| 0:00–0:14 | Arrival · Through the squall | 301 | Start on boots, rise to the wave. The ferry sits in the gap between the figures. |
| 0:14–0:26 | Stubs · The keeper | 481 | Ivo faces screen right. The cap badge catches the cold light. |
| 0:26–0:38 | Soundings · Red hood | 981 | Matching look left, then Rue turns out to sea. |
| 0:38–0:50 | Offer · Under the lintel | 1451 | Follow the two gazes down to the crossbar. |
| 0:50–1:04 | Crossing · One handle | 1651 | Both mittens hold the lamp. The power has just failed. |
| 1:04–1:16 | Listen · Between knocks | 2031 | Hold the wide angle in low rain. Let the two taps through. |
| 1:16–1:30 | Code · Window seat | 2561 | Rue repeats the rhythm and looks up. |
| 1:30–1:44 | Socket · Brass and porcelain | 3051 | The lamp settles on the plate. |
| 1:44–2:00 | Generator · Haul together | 3401 | Ivo pulls. Rue holds. The runway comes on. |
| 2:00–2:20 | Return · Last ferry | 4031 | Two flashes back, then push through the pair to the arriving bow. |

The handoff is keyed in one continuous insert. At 0.58 m below each shoulder,
the mitt centres travel in arcs to the two grips at ±0.106 m on **Lantern**.
The shared hold lasts from Crossing tick 240 through 422. At tick 270
(record tick 3270), the relay sounds and the cyan fixture loses both light
and emission. The wick travels with the same handle until Rue lowers it into
the socket. These are staged transforms. There is no live grasp solver or
dynamic reparent during transfer. Keep the palm and grip keys together when
retiming. The head and palm poses can be inspected with `present` while
scrubbing that sequence.

## Recording sheet

[Dialogue.tsv](Dialogue.tsv) is a tab-separated recording sheet in edit order.
Each slot has its speaker and exact caption, local tick, record tick and maximum
duration. The keeper has a low, dry delivery. Rue is out of breath until the
lamp steadies. Leave the whole **Listen** take free of speech. G01 belongs
only to the playable ending. The supplied effects are on the effects and
ambience buses.

For each new take, record a mono PCM WAV at 48 kHz with dialogue starting at
sample zero and fit it inside the slot. In the created project import it as
`R01`, `I01`, etc. under `Audio/Voice/`. On the matching caption cue set
`sound` to that key, `bus` to `dialogue`, and set `gain` for the mix. Omitting
`source` keeps the line centered across camera changes. For example, from
the repository root after recording the pickup into `Takes/R01.wav`, add this
command before the first sequence and add the extra fields to its existing cue.
Preserve the remaining cues when editing a complete `cutscene` command.

```json
{"op":"importAsset","name":"R01","kind":"audio","source":"Takes/R01.wav","path":"@audio/Voice/R01.wav"}
{"tick":318,"duration":198,"caption":"Rue   /   Wait! Is that the last ferry?","sound":"R01","bus":"dialogue","gain":1}
```

For the single-speed edit, the first stereo mix sample pair is at
`recordTick × 800`. In a 30 fps conform, the first whole frame at or after the
line is `1 + ceil(recordTick / 2)`. Update the sheet when moving a line.

## Take Rue's place

The recipe saves `Scenes/main.scene.json` first. It then changes the same set
into `Scenes/NightShift.scene.json`, removes Rue from view for first-person
play, installs the objective and reloads the film entry. Edit the film in
the main scene. Open NightShift separately for a live run.

```sh
.build/release/meridian-metal --scene "$p/Scenes/NightShift.scene.json" --hud
```

Walk along the two yellow lines with **WASD**. **F** beside Ivo hides the
held lamp, reveals its seated counterpart, and records your checkpoint.
Continue through the gate. Press **F** at the red breaker on the right edge
of the pier. The approach lights come on and **Alongside** plays.
**Backspace** returns to the checkpoint and **Return** restarts the completed
mission. The [input replay](Walkthrough.json) uses the same controls.

## Checks and delivery

Use the film project from above for the replay check. The [verification
recipe](Verify.jsonl) runs 486 ticks, including a walk away from the lamp,
checkpoint return, the second interaction, the arrival and reset. It does
not save its changes.

```sh
"$m" run @scripts/Verify.jsonl --project "$p"
swift test -j 3 --filter LastFerryWorkflowTests
```

The [portable test](../../Tests/MeridianAgentTests/LastFerryWorkflowTests.swift)
authors and relocates the project in a temporary directory, checks the edit
and dialogue windows, measures hand and socket contact, isolates the relay in
the mix, inspects camera bounds, requests three small preview frames and
plays the route twice. It plans the [master](Master.job.json) without submitting
it. The delivery job requests 4,200 UHD frames, ProRes 422 HQ, stereo sound
and visible captions. It needs a compatible Mac with `meridian-metal` beside
the CLI and substantial free space for the movie.

```sh
"$m" call renderJob '{"path":"Master.job.json"}' --project "$p"
```
