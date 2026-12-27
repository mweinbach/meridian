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

The workflow test plans this job and checks the in-memory mix. The separate
[delivery verifier](Delivery/VerifyDelivery.swift) runs the actual
`meridian-metal --job` executable and reopens its finished MOVs with AVFoundation.
Use a Metal-capable Mac with macOS 26 or later, Swift 6.2+ and a ProRes encoder.
Run from the repository root. Neither delivery mode runs as part of `swift test`.

```sh
swift build -c release -j 3 --product meridian-metal
swift build -c release -j 3 --product meridian-verify-delivery
v="$PWD/.build/release/meridian-verify-delivery"
"$v" cuts
"$v" master --keep "$HOME/Movies/SecondCup-verified"
```

* **cuts** renders five 960 × 540 ProRes HQ trims, 105 pictures total. The
  one-based, inclusive record ranges are 358–438, 658–663, 898–903, 1198–1203
  and 1498–1503. They cover every hard cut. The first includes the start and
  end of the reply and its relay sound. Each trimmed file must start at PTS zero.
* **master** submits an unmodified copy of [Master.job.json](Master.job.json).
  It decodes all 1,920 pictures, all 3,072,000 stereo sample frames, five cuts,
  ten caption windows and thirteen sound cues. A successful retained master in
  the example above is `~/Movies/SecondCup-verified/SecondCup.mov`.

Each invocation stages the recipe and imports in its own private directory.
It leaves your existing project, render directory and remembered workspace
alone. Without `--keep`, both modes remove the movies after checking them.
The parent of a `--keep` directory must exist. The directory itself must be new.
Only a passing run moves the verified movies there. Ctrl-C stops this run's
writer or decoder and removes its scratch files. A forced kill or power loss
can leave the UUID directory printed at startup.

**Budget before building.** Reserve 500 MB of scratch space for cuts and 20 GB
for the master, in addition to the Swift build. At a planning rate of 880 Mb/s
the UHD master is about 7 GB. The picture intermediate and final MOV coexist
during muxing. ProRes size depends on content. Allow minutes for cuts, including
simulation preroll before each trim. At 0.5–3 seconds per UHD frame allow
16–96 minutes for the full render, plus muxing and decoding. These are estimates.
The runner prints progress, the slowest frame interval (including preroll),
file bytes, wall time and separate peak resident memory for the CLI and the
verifier. Resident memory excludes allocations charged to other processes.

### What can fail a delivery

The reader checks track count, exact track ranges, ProRes subtype, Rec. 709 tags,
dimensions, orientation, rate, every picture timestamp and duration, and stereo
48 kHz AAC. It decodes one video buffer at a time. A sparse RGB grid above the
subtitle band must show detail on both sides of each cut. Its change must exceed
1.8% of full scale and twice the adjacent motion. An AppKit reference of each line measures
stroke-to-gap contrast on decoded frames. The strongest line must match the
expected text and timing, with contrast at least 0.40. The test also checks
frames outside caption windows. This checks the lettering burned into the picture.

The PCM pass checks continuity on the 48 kHz clock, counts samples inside the
track interval and compares up to the first 500 ms of each effect with the
corresponding imported recording. Normalized mono correlation must reach
0.35 and beat the scores one 60 Hz tick early and late. This checks placement
even under ambience. A failure prints the affected file and clock position.
Review the decoded image and sound as well before releasing a film.

For bounded regression coverage without running the film, use

```sh
swift test -c release -j 3 --filter SecondCupDeliveryTests
```

The [tests](../../Tests/MeridianDeliveryTests/SecondCupDeliveryTests.swift)
check the saved edit, trim ranges and PCM failures. On macOS 26+ they encode a
16-frame 640 × 360 edit with a two-colour picture source. They reopen the MOV and deliberately
shift the expected cut, caption, cue, size and length. They need no Metal renderer.
