# Stormwatch performance

The packaged player ran the [1,110-tick replay](../Examples/stormwatch.replay.json) on an Apple M5 Ultra on December 8, 2026. These are release-build, offscreen Metal 4.1 measurements. The first 12 simulation ticks warmed the renderer and the next 1,098 were timed. The [raw reports](Stormwatch-benchmarks.json) include the scene and replay hashes, stage timings and five slowest frames per run.

## Full replay

Times are wall-clock milliseconds. The 60 Hz simulation has a 16.67 ms budget per tick.

| Input → output | Median | 95th percentile | 99th percentile | Maximum | Over budget |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1920 × 1080 native, run 1 | 8.24 | 13.34 | 14.64 | 15.86 | 0 / 1,098 |
| 1920 × 1080 native, run 2 | 8.49 | 13.37 | 14.68 | 16.36 | 0 / 1,098 |
| 1920 × 1080 native, run 3 | 8.25 | 13.31 | 14.12 | 16.00 | 0 / 1,098 |
| 3840 × 2160 native | 9.68 | 14.67 | 15.64 | 18.10 | 3 / 1,098 |
| 2560 × 1440 → 3840 × 2160 with MetalFX | 9.14 | 13.98 | 15.29 | 16.40 | 0 / 1,098 |

The native 4K misses occurred at ticks 791, 1,084 and 1,104. Tick 791 is the power-on cut. The same three 1080p runs before the last resource changes had six over-budget frames, including two isolated rendering stalls at ticks 816 and 817. The longest was 80.71 ms. Those two stalls did not recur in the focused repeats or the final full runs. Their cause remains unconfirmed.

The replay starts with 99 authored objects. Across the final runs it reached 480 visible draws, 232,409 visible triangles, 169 reported contacts, 38 sleeping bodies, nine local lights, six simultaneous synthesized footstep voices and three sampled sources. These are separate maxima. One terrain sector changed during each replay, and the background worker had it ready before use.

## What the timer measures

[FrameProfile](../Sources/Meridian/FrameProfile.swift) runs on a private copy of the level. Each iteration advances one fixed simulation tick, assembles a scene, builds the audio snapshot, mixes 800 stereo frames at 48 kHz, renders linear HDR, waits for GPU completion and reads back the image. The total is measured independently. Percentiles use nearest rank. Do not sum per-stage percentiles.

The benchmark excludes cold scene loading, warm-up, timed-report bookkeeping, HUD composition, drawable presentation, display synchronization, movie encoding and file writes. The live player can overlap CPU and GPU work. These numbers characterize this level and machine. They do not establish sustained frame rate on another device or in a larger production world.

## Reproduce

From the project root on a supported Mac, run the following commands separately. Let each finish before starting another graphics workload.

```sh
./script/build_and_run.sh --build
game=dist/Stormwatch.app/Contents/MacOS/Stormwatch
track=Examples/stormwatch.replay.json
"$game" --replay "$track" --size 1920x1080 --benchmark 1098 --warmup 12
"$game" --replay "$track" --size 3840x2160 --benchmark 1098 --warmup 12
"$game" --replay "$track" --size 3840x2160 --metalfx --benchmark 1098 --warmup 12
```

For a faster check of the power-on transition, start the replay at tick 755. After warm-up this measures ticks 768–853 inclusive.

```sh
"$game" --replay "$track" --ticks 755 --size 1920x1080 --warmup 12 --benchmark 86
```

In three focused passes the maximum fell from 21.91–23.35 ms to 14.45–15.01 ms. The renderer now prepares the optical pipeline at startup and keeps the traveler's three texture atlases available across close-ups. Consecutive synchronous captures can reuse one readback buffer up to 64 MiB. Returned HDR frames own their pixels. Presentation clears the cached readback.

## Where to look for stalls

- **Simulation** includes the collision solver, rig updates, trigger crossings and gameplay. Check contact counts and sleeping bodies first. A moving platform or an impact wakes the affected contact group.
- **Scene preparation** includes terrain visibility, pose baking and indirect lighting. The slow-frame record separates chart preparation, acceleration structure work and light tracing. During nearby camera cuts, lighting stays centered near the gameplay eye. The camera retains at least half of the lighting region around its own position.
- **Rendering** includes command encoding, GPU execution and synchronous readback. Compare a native pass with the same replay using MetalFX. The spatial scaler needs a supported device and an internal scale below one.
- **Audio** includes positional queries, occlusion, procedural ambience, samples and room effects. The peak reports the largest absolute mixed sample. It does not measure sound pressure at the speakers.

## Platform checks

The Mac game and Studio bundles were ad hoc signed and launched in hidden capture mode. The optional SDL3 player rendered to a hidden OpenGL back buffer. SwiftPM ignored an rpath flag from pkg-config, and the linker warned that the installed Homebrew SDL3 library targets macOS 27 while the package targets macOS 14. Earlier macOS releases need a compatible SDL3 build.

Android testing used an isolated ARM64 API 37 emulator with the host graphics translator and audio output disabled. It exercised OpenGL ES 3, a forced software fallback, touch input, injected gamepad events, process recreation and level restart. The iOS library and static Linux CLI were cross-compiled. Physical Android and iOS devices, controller hardware, speaker output and the Windows runtime remain unverified.
