# Shared frame rendering

Use one trusted writable job directory on a mounted volume. All participants
need server-coherent exclusive file locks (flock), atomic same-volume rename
and consistent reads after rename. Keep clocks synchronized. Check these
properties on the actual share before using it for production. Independent
copies in a cloud sync folder cannot coordinate leases. Run the same Meridian
build on every host. This workflow starts no machines or services.

Put a [render job](FilmOutput.md#render-jobs) named **job.json** in that
directory. Put the saved scene or project and its assets there too, preserving
their relative paths. Keep them read-only during the render. For example,
this job writes frames 1003–1020 including independent depth files.

~~~json
{
  "items": [{
    "scene": "take.scene.json",
    "output": "frames/beauty.####.png",
    "firstFrame": 1001, "frameRange": [1003, 1020],
    "renderer": "software", "passes": ["depth"],
    "width": 320, "height": 180, "fps": 30, "ticks": 40
  }]
}
~~~

On the submitting Mac, choose a fresh job directory and run

~~~sh
meridian farm create /Volumes/Film/Take7 --chunk 4 --workers 2 --lease 120
~~~

On separate Macs, run one worker per process. The mount point can differ.

~~~sh
meridian farm worker /Volumes/Film/Take7 --id studio
meridian farm worker /Volumes/Shared/Take7 --id mini
~~~

Use **meridian-metal --farm** with the same arguments for native Metal jobs
on macOS. The native renderer identity includes its device name. Use the
portable software or cpuPath renderers across different GPU models. A worker
must match the frozen render key, including the renderer, settings, scene,
asset and cache digests. Changed inputs require a new submission in a new
directory. Keep the original job.json byte-for-byte unchanged.

- The coordinator expands shots, then takes consecutive groups in job order
  within each item's inclusive frameRange. An eight-frame default chunk
  amortizes scene loading and 60 Hz simulation pre-roll. --once takes at most
  one chunk. Continuous workers wait for unfinished peers and reclaim expired
  work. Use unique names. The global cap defaults to two live claims. Each
  process renders one chunk at a time.
- Use numbered PNG or EXR outputs under **frames/**. Put the # run in the
  filename. Overlapping pass and beauty patterns, symbolic output directories,
  overwrite, disabled resume, cache baking, movies and contact sheets are
  rejected. Bake the cache once before submission. Finish picture and sound
  together in a separate movie export.
- Read JSON status and per-chunk reports from stdout. The status includes
  live leases, completed frames and chunks, the last worker failure, estimated
  buffer bytes per worker, uncompressed output bytes and space for concurrent
  staging. Allow extra space for geometry, acceleration structures, codecs,
  file metadata and interrupted staging. ETA uses time per newly rendered
  frame in completed chunks and the current worker count. Reused frames add
  no timing samples. Size the worker cap for the slowest participating Mac.
- In Studio's render queue, **Shared render → Connect** selects this directory.
  The panel shows progress, ETA and estimated costs and can pause or resume.
  Disconnecting leaves the job alone. No local snapshot is uploaded or edited.

~~~sh
meridian farm status /Volumes/Film/Take7
meridian farm pause /Volumes/Film/Take7
meridian farm verify /Volumes/Film/Take7
meridian farm resume /Volumes/Film/Take7
~~~

Pause revokes all leases at the publication boundary. Restart workers after
resuming. **cancel** closes the job permanently and retains installed files.
A forced exit leaves the lease until expiry. Workers renew every third of the
lease interval. A replacement receives a fresh token even with the same name.
Staged sets use unique directories beside existing frame receipts. A stale
token cannot publish a receipt, rename an output or checkpoint a chunk.

Keep **.meridian-farm** and **.meridian-resume** with the job. Consumers
should wait for the completed chunk checkpoint and use **verify** before
delivery. Individual file renames are atomic. The receipt and all pass hashes
let a retry detect an interrupted set even if power failed between renames.
Verify runs offline and reopens chunks with missing files or recognizable
truncations. Rerun workers to repair them. On unknown bytes or mismatched
receipts, inspect and move the conflicting files aside before retrying.
Neither cancellation nor verification deletes output or unrelated files.
