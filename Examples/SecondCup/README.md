# Second Cup

At a station tea stall, Pip hears the clock chime after the last train. The bell
wants to get warm. Pip has already set out a second cup.

The cut runs **64 seconds** at 30 fps. Its six shots, actors, cameras, captions,
sound cues and edit are editable in the scene. The only imported files are the
repository's [Courier rig](../Models/Courier.gltf) and three [sound effects](../Audio).
Pip speaks in relay sounds and the clock replies with chimes. The dialogue is
captioned. There is no recorded speech or score.

## Build the document

Run the [recipe](Create.jsonl) from the repository root with a built Meridian CLI.
It creates a new project at `.meridian/SecondCup`, imports the four files into
`Models/` and `Audio/`, saves the cut, reopens the scene and queries tick 750.
It leaves the workspace's remembered project alone. Keep any existing version
you've edited by moving it before creating another.

```sh
m="$PWD/.build/release/meridian"
p=".meridian/SecondCup"
"$m" run Examples/SecondCup/Create.jsonl
cp Examples/SecondCup/Samples.job.json "$p/"
"$m" call renderJob '{"path":"Samples.job.json"}' --project "$p"
```

Open `.meridian/SecondCup/Meridian.project.json` in Studio and select the
**Second Cup** edit. The [sample job](Samples.job.json) writes only the six
128 × 72 PNGs below, with the software renderer. Run the last command again
after saving a change. It overwrites these samples so a resumed job cannot
silently show old work.

| Record time | Shot | Sample frame | What to inspect |
| --- | --- | ---: | --- |
| 00:00–00:12 | Counter | 13 | The camera pushes in as Pip waves goodbye. |
| 00:12–00:22 | Visor | 376 | The head turns and the mouth's Smile morph reaches 1. |
| 00:22–00:30 | Grip | 706 | The right hand follows the red handle down its slot. |
| 00:30–00:40 | Surface | 925 | A small recirculating jet stirs the tea. A smoke grid simulates steam. |
| 00:40–00:50 | Smile | 1225 | Pip answers and smiles. The crest and coat move in the wind. |
| 00:50–01:04 | Two seats | 1513 | The lamp comes on as the camera pulls back to reveal both cups. |

Frame numbers start at 1. The edit and source clocks run at 60 Hz. At 30 fps
with a closed shutter, frame 376 samples record tick 750, which is tick 30 of
Request. Every clip starts at source tick zero, so each take restarts its
simulation. For continuity across an angle change, key both cameras and shots
in one source sequence.

## Check the workflow

The macOS [workflow test](../../Tests/MeridianStudioTests/SecondCupWorkflowTests.swift)
uses a disposable workspace. It submits the recipe one command at a time through
`AgentSession`, moves the project away from its inputs and checks the imported
bytes and relative paths. It measures pose, secondary motion and the fluid
solvers, then isolates one timed dialogue cue in the edit's stereo mix.

It compares the six software PNGs with Studio's headless edit preview at the
same ticks. It moves the second clip ahead of the first in Studio, writes the
scene, reopens it and renders the same frames again. The first two images must
change and the other four must match byte for byte. No window or audio playback
is needed.

```sh
swift test -j 3 --filter SecondCupWorkflowTests
```

## Delivery job

[Master.job.json](Master.job.json) targets the saved entry scene and **Second Cup**
edit. It requests 1,920 frames at 3840 × 2160, 30 fps, Metal rasterization and a
ProRes 422 HQ MOV with mixed sound and captions. Its paths are relative to the
project. For later use, place the job beside `Meridian.project.json`. The movie
requires a compatible Mac and the `meridian-metal` executable beside the CLI.

The test only decodes and plans the master, resolves its live edit and checks
duration, format and frame count. It never invokes the movie renderer. The PNG
sample job exercises picture only. The audio check reads the in-memory mix.
Neither checks a full-resolution image, encoded captions or an encoded soundtrack.
