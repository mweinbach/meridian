# Match a plate

In Studio, open a sequence and park the playhead on the frame to match. Under **Match a plate** in the director, set the original image size and paste one match per line. Each row contains world X, Y, Z in metres followed by pixel X, Y from the top left. Spaces or commas separate numbers. Use the entire undistorted image, before letterboxing, scaling, cropping or optical effects. The model assumes square pixels, zero skew and a principal point at the image centre.

For an 800 × 600 plate, try these two squares four metres apart.

```text
-1 -1 -4 300 400
 1 -1 -4 500 400
-1  1 -4 300 200
 1  1 -4 500 200
-1 -1 -8 350 350
 1 -1 -8 450 350
-1  1 -8 350 250
 1  1 -8 450 250
```

**Solve** estimates position, yaw, pitch, roll and vertical field of view. The example looks along −Z from the origin, with 400 px focal length, equivalent to 16 mm on a 24 mm vertical gate. Focal length in millimetres depends on the gate. A plate alone cannot determine both gate and focal length, or the aperture and focus. Set the gate on the rig first.

Inspect the RMS and worst error. Each signed residual is projected minus observed in pixels. A large residual marks a correspondence to check. Use 6–4096 matches across the image and at different depths. A single flat wall, repeated marks and collinear points cannot constrain this fit. Orthographic views have no recoverable distance along the view axis and are rejected. The solver fits all supplied pairs, so remove mismatches before keying.

**Key active camera** checks the worst error against the chosen limit (default 2 px), then reprojects through a staged copy of the shot. A failed check leaves the timeline unchanged. For a shot through a rig this adds or replaces local pose and focal-length or field-of-view keys. For a director camera it writes a free world-space camera key, replacing any anchor or target at that tick. Existing transform or field-of-view property tracks override director keys and must be cleared or moved onto a rig first. The sequence, gate, aperture, focus and shot framing stay editable. Studio treats the application as one undo step. Repeat at successive ticks for a moving camera. The keys interpolate between solved plates, with no optical-flow dependency.

For agents, [the plate example](../Examples/PlateCamera.jsonl) previews the solve, applies it to a take and inspects the shot. Omit the sequence for a read-only solve against the live view's gate and clipping range. `apply` requires a sequence. `maximumError` limits the largest accepted residual in pixels. Swift callers can use `CameraPlate.solve(from:)` or `Game.solveCamera(_:in:at:apply:maximumError:)`.
