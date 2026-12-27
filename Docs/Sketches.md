# Dimensioned solids

In Studio choose **New → Sketch**. Select the bracket and open **Edit dimensioned sketch** in the shape inspector. Change length 7 from `80 mm` to `4 in`, change the hole radius to `0.6 cm`, then apply. The two arms are now 101.6 and 60 mm long. Apply makes one undo step. A conflicting dimension or a hole crossing the outline leaves the old solid in the scene. Correct the draft or cancel it.

Use **Start over** for a blank drawing, the bracket, a turned profile or a round sweep. Add points in outline order by clicking the plane or typing U and V. Pick a numbered point to move it. Canvas clicks snap to nearby endpoints or edge midpoints, then the nearest grid intersection. Typed positions bypass snapping. A snap sets the starting position. To keep two points together, add a coincident rule. The point menu lists solved positions. A fixed point locks its entered coordinates. Unfixed points may move when you apply constraints.

The bracket has a single through-hole. To add one to a new outline, append an interior point, select its number and choose **Hole at selected point**. Give it a radius and lock or constrain its center. A circle must fit entirely within the material. The sketch draws on the local XY, XZ or YZ plane. Extrusion is centered on the plane. Revolve reads U as radius and V as height, caps the ends and turns a full revolution around the V axis. Sweep carries a round section along the open lines. Each solid feeds the normal [polygon modifier stack](PolygonModeling.md). Applying the generator to base polygons bakes away the sketch.

## Agent workflow

[Bracket.jsonl](../Examples/Bracket.jsonl) creates an 80 × 60 × 6 mm L-bracket with 20 mm arms and a 10 mm through-hole. It places two instances, checks midpoint snapping, widens both, enlarges the hole and exports one part to `Bracket.stl`. In a fresh workspace use `meridian run Examples/Bracket.jsonl --workspace "$ws"`. The resulting STL measures 101.6 × 60 × 6 mm, regardless of each instance's location.

~~~jsonl
{"op":"sketchInfo","name":"Bracket"}
{"op":"sketchEdit","name":"Bracket","dimension":"7","value":"90 mm"}
{"op":"sketchEdit","name":"Bracket","dimension":"size","value":"0.25 in"}
{"op":"sketchEdit","name":"Bracket","dimension":"radius","value":"4 mm"}
{"op":"exportSTL","name":"Bracket","path":"part.stl","unit":"mm"}
~~~

Create with `shape`, `kind:"sketch"` and a `sketch` object. Use `sketchEdit` with a complete replacement `sketch` for point, rule, plane and feature changes. This preserves the existing stack, shared key, placements and dependent recipes. A modifier with stale indices can still fail and refuse the edit. Prefer geometric selections. To restore a saved version, send the previous sketch from `sketchInfo`.

* Required fields are `unit`, `plane`, `points` (up to 64 [U,V] pairs), `feature` and `constraints` (up to 128). Use `[]` for an unconstrained profile. Indices begin at zero. The optional `path` lists profile point indices in order. By default it uses every point except the hole center. Extra points can drive construction lines. Extrude implicitly closes the path. Avoid repeating the starting corner.
* Point units are `mm`, `cm`, `m`, `in` and `ft`. Dimensions are decimal strings. An explicit suffix overrides the point unit. Changing the point unit reinterprets numeric coordinates and unsuffixed dimensions. Engine meshes and object positions remain in meters.
* For `extrude`, give `size` as depth and optionally `hole:{center:6,radius:"5 mm"}`. For `sweep`, size is the section radius. For `revolve`, omit size. Round features use 64 straight segments by default, adjustable from 12 to 256. The through-hole radius is measured to the vertices of the inscribed polygon.
* A constraint like `{"kind":"length","points":[0,1],"value":"3 in"}` drives a distance. A dimension edit names that rule's index as a string. Other rules are `fixed` (one point), `coincident`, `horizontal` and `vertical` (two), and `parallel` and `perpendicular` (two start/end pairs). Use fixed reference points for a stable datum.
* `sketchInfo` returns the saved seeds and dimensions, solved points, free coordinate count, redundant equations, users and topology of the final mesh. Free coordinates are allowed. Rank is local to this solution. The solver starts at the saved seeds and takes at most 24 projection steps. A conflict, collapsed line or failure to converge rejects regeneration. To query a snap include `"snap":{"position":[40,0.2],"grid":"5 mm","tolerance":"1 mm"}` and optionally `excluding` inside snap for the point being moved.

## Fabrication checks

Studio **Export STL** and `exportSTL` write the final modified mesh at its local size. STL carries no standard unit. Select matching units on import. Millimeters are the default. The writer scales from meters, checks the resulting triangle positions and emits little-endian binary facets with normals computed from their winding. It refuses open boundaries, inconsistent winding, nonmanifold edges or vertices, degenerate or duplicate triangles and nonpositive signed volume. This check does not detect arbitrary surface intersections, wall thickness or printer clearances. Inspect the sliced layers before fabrication.
