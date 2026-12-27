# Channel Check

Open [ChannelCheck.scene.json](ChannelCheck.scene.json) in Studio, choose **Channel Check** in the Edit panel and click **Audio**. Press Play and pick a strip to read its output peak. The scene uses the four existing WAVs beside it. No movie or simulation cache is required.

- Solo **Bed** to hear a loop drop under the two cues, then rise again. Its gain keys use record ticks.
- Clear solo, then solo **Dialogue**. A switch on the left and a bell on the right stand in for two speakers. The bell moves towards centre. Replace the clips with recorded lines in the audio rows.
- Solo **Room** to hear only the filtered sends, 6 ticks (100 ms) late. **Foley** gets the step at the cut on tick 120.
- Clear solos and choose **Export WAV → Full mix** or a named stem. Stems include that strip's inserts, level, balance and mute/solo state, before master processing. The full mix includes the master. Parallel sends intentionally appear on their return stem.

## Use in a cut

Under **Audio**, choose **Add buses**. Pick the default Scene destination for linked footage, sequence sound and tracks set to Default. Route each extra clip to a named bus. A clip can additionally send a copy of its faded, balanced signal to one other bus at a linear level of 0...1. Only clips send. All buses feed Master in list order. Solo selects bus outputs, mute overrides solo, and neither action rewires the inputs.

Gain is a linear multiplier. Pan is stereo balance from −1 (left only) to +1 (right only). The centre preserves both input channels. Gain curves multiply the base gain and pan curves offset the base pan. Drag keys on a clip in local ticks or on a strip in record ticks. Each key is evaluated at sample centres, 800 stereo frames per 60 Hz tick.

An optional wet-only delay holds 1...30 blocks. Then come two EQ shelves (200 Hz and 4.5 kHz), a stereo compressor (5 ms attack, 100 ms release), gain, balance and an optional linked peak limiter. The initial master ceiling is 0.98. The meter shows the largest left or right sample peak in the latest block, after processing. Orange signals a peak over the ceiling. Disable the limiter for an unclamped float mix.

Effect state continues across clip ends, cuts and silence up to the exact record out. Extend the cut with a quiet shot if you need extra decay. A new player or loop starts with empty filters and delay memory. Seeking with stateful inserts restores a preceding checkpoint and silently replays the missing audio from there, or from the edit start on a cold seek. A first long seek can cost more than a dry seek. Edits without a mixer keep their original summation and soft knee.

## Portable export

The same player supplies preview, both movie writers and stereo 48 kHz float WAV. Full mixes and stems end at the picture boundary rounded to the nearest audio sample. A single frame at 25 fps includes 1,920 stereo sample frames, even though it spans only two whole simulation ticks. Edits ending between picture frames keep their original tick duration.

Export streams to a temporary neighbour of the destination. A failed or cancelled render leaves an existing file alone. RIFF limits a single WAV to just under 4 GiB. Optional ranges count stereo sample frames, half-open, with full preroll for the filter history.

~~~swift
let game = Game(terrain: false)
try game.openScene(at: sceneURL)
let cut = try EditPlayer(game, edit: "Channel Check").edit
try EditAudioExport.write(cut, game: game, to: mixURL)
try EditAudioExport.write(cut, game: game, to: voiceURL, stem: "Dialogue")
// The second through fourth 24 fps frames, using 2,000 audio frames per picture frame.
try EditAudioExport.write(cut, game: game, to: rangeURL, frames: 2_000..<8_000)
~~~

For live metering, call `sound()` once at each player tick, read `stem(_:)` for each desired bus and then call `step()`. Use `EditAudioExport.write` for delivery so each file includes exactly the required part of the last block. Leave headroom when converting stems to integer PCM.
