# Exchange an editable cut

In Studio, use **Export OpenTimelineIO** in the edit panel. Choose **Import OpenTimelineIO** in the edit selector to open a new cut. If the name is taken, Studio adds a suffix. Undo removes the imported cut in one step.

The agent uses project-relative files. With a project open, these operations create a small two-lane example and import it under another name.

~~~jsonl
{"op":"cutscene","name":"set","timeline":{"duration":180,"cameras":[{"tick":0,"position":[0,2,6]}],"shots":[{"name":"wide","start":0,"end":60},{"name":"detail","start":60,"end":120}]}}
{"op":"edit","name":"handoff","edit":{"fps":30,"clips":[{"sequence":"set","shot":"wide"}],"videoTracks":[{"track":2,"at":90,"position":[0.75,0.25],"scale":0.45,"opacity":0.7,"clip":{"sequence":"set","shot":"detail"}}]}}
{"op":"exportEdit","name":"handoff","path":"handoff.otio","media":"renders/{sequence}/{shot}.####.exr","firstFrame":1001}
{"op":"importEdit","name":"review","path":"handoff.otio"}
{"op":"sampleEdit","name":"review","tick":93}
~~~

The export reports two picture events and 75 record frames. The upper picture starts on frame 45 and runs past the primary cut. A movie clip uses the same placement fields. Register its project file as a video asset, then use `{"video":"rush","start":12,"end":72}` for the clip. Import requires registered sequences, shots, movies and sounds. An external URL alone cannot register a file. Restore a missing file or relink its project key before retrying. Sequence renders can be made later. Import binds to the live sequence or shot by key.

Agent import validates the entire cut before changing the scene. Reusing a name requires `"replace":true`. The Swift APIs are `EditExport.exchange(_:game:assetRoot:conform:format:)` and `EditImport.otio(_:game:assetRoot:)`. The latter returns an unsaved edit with a suggested title and warnings.

## What transfers

* V1 is a contiguous primary cut. Upper tracks use explicit gaps. Overlapping clips on the same authored lane split into ordered OTIO tracks. Clip metadata restores their original indices, lane numbers, position, opacity and scale. Reader support for these transforms, grading and overlays varies. Use a rendered reference to check the appearance.
* Registered movies use file URLs. Shot and sequence references use the supplied render pattern and padded media ranges. Use the same handles and image numbering for the render. A linked sound track follows each lane containing audible movie sound. Independent sounds use real trimmed clips, gaps and additional lanes for overlap. Loops expand to individual passes. An in-memory sound gets a missing reference and a warning.
* OTIO represents a constant speed with a LinearTimeWarp. The clip duration is its record duration. Meridian metadata carries the actual source out, speed ramp, trims, grades, placement, overlays and mix settings. Warnings in the file and the export response identify features a receiving editor may omit. A conform never renders the final composite or mix.
* Meridian restores the mixer from timeline metadata, including the default bus, sends, automation, effects and master processing. Other editors may ignore these settings. Include a [WAV mix or stems](../Examples/Audio/Mixer.md#portable-export) when the recipient needs to hear the processed audio.
* Import reads the actual flat video and audio tracks, including explicit source ranges, gaps, linear time warps and one-sided dissolves or fades through a gap. Plain external cuts can match a unique registered project path. Meridian settings are checked against the actual cut, source ranges and audio passes. An independently changed loop, stale timing metadata, unsupported effect, centred transition, nested stack, primary gap or missing registered source stops import with a diagnostic. Marker loss is reported.

For external audio without Meridian metadata, place both ends of a clip on picture frames or use whole 60 Hz ticks for its start and duration. Meridian also recognizes picture boundaries expressed as the nearest 48 kHz sample. Source trims can start between picture frames.

## CMX picture choices

The usual `.edl` path describes a sequence-only picture cut. For a multilayer cut use **Export EDL from Rendered Reference** or supply an existing project movie with the agent command below.

~~~jsonl
{"op":"exportEdit","name":"handoff","path":"review.edl","reference":"renders/handoff.mov"}
~~~

This links one picture event from source timecode zero to the full edit out. Supply a full-length render at the conform rate. Exchange checks that the file exists and is nonempty. It does not render, probe duration or inspect timecode. An ordinary CMX export refuses movies and upper lanes.

## Rates and verification

Exchange admits rates in `EditExport.exchangeGrid`. Boundaries, gaps, transition durations, shot padding and absolute record positions use `EditFrameGrid`. The global scene clock and media decoder are unchanged. If the project adopts rational rates, update this admission point, OTIO RationalTime conversion, the CMX timecode policy and the Studio and agent defaults together. Reject between-frame cuts instead of rounding individual durations.

Run `swift test --filter EditExchangeTests` for the portable fixture. With OpenTimelineIO already installed, set `OTIO_PYTHON` to its Python executable to opt into `EditExchangeTests.testIndependentOpenTimelineIOReader`. That test reads the file independently, checks ranges and track order, writes it back and imports the rewritten file. The macOS movie fixture in `EditVideoTests` also exercises an actual registered file and its subsequent removal.
