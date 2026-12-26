# Geometry nodes

A geometry shape generates local-space polygons from a graph saved in the scene. Its output starts the [polygon edit stack](PolygonModeling.md). Changing the graph rebuilds that stack, the mesh used by every entity sharing the shape and the recipes that depend on it. An entity keeps its transform, appearance and shape key. Rebuilding can fail if an edit or collider no longer fits the topology. In that case the last valid recipe and mesh stay in the scene.

## In Studio

1. In the hierarchy's Add menu, choose **Geometry Nodes → Raised Block** or **Scattered Grove**. Select the object and choose **Edit Geometry Nodes** in the shape inspector. The scene viewport shows the result while you work in a separate window.
2. Click a header to select it. Drag it to move the node. Edit numeric inputs in the right sidebar. Try changing Lift's amount, then switch Output between Block and Cap. Every valid change is a scene undo step. Other users of this shape update too.
3. **Add Node** lists nodes by output type. Click the source circle and then an input of its color. The input menu in the sidebar also lists compatible sources. Disconnect to restore a literal, or right-click a socket to remove a wire. Right-click a mesh node to use it as the output. Rename nodes by pressing Return in the name field. **Arrange** clears custom positions.
4. Invalid or incomplete connections are a draft in this window. The error identifies the affected node. Complete the wires or discard the draft. Saving the scene keeps the last valid graph, including node positions and group definitions. Closing the window drops any unfinished draft.
5. Use the network menu to make a group. Edit its definition, go back to Main Graph, then choose **Add Node → Call Group**. Several calls share one definition. The group starter passes its mesh through a transform whose Y offset is a parameter. The grove starter demonstrates a generator group and seeded surface scatter.
6. **Bake to Mesh** replaces the procedural generator with editable base polygons. The ordinary modifier stack remains. This changes all users of that shape. Undo restores the live graph. Enter polygon edit mode to edit the baked surface.

## Reproduce with the agent

[GeometryNodes.jsonl](../Examples/GeometryNodes.jsonl) creates a plinth and an orchard in a blank scene, changes a wired dimension, saves and reloads both objects and queries the resulting topology. It writes one scene file in the chosen workspace and does not render.

~~~sh
meridian run Examples/GeometryNodes.jsonl --workspace "$ws"
~~~

Use a scratch workspace for the example. In a JSONL session or over MCP, create and place a simple live shape with these commands.

~~~jsonl
{"op":"shape","name":"posts","kind":"geometry","geometry":{"nodes":{"post":{"kind":"cylinder","values":{"height":1.5,"radius":0.08}},"sites":{"kind":"grid","values":{"rows":1,"columns":4}},"rail":{"kind":"instance","inputs":{"mesh":"post","points":"sites"}}},"output":"rail"}}
{"op":"put","name":"Fence","mesh":"posts","position":[0,0.75,-5]}
{"op":"geometryInfo","name":"posts"}
{"op":"geometryEdit","name":"posts","nodes":{"sites":{"kind":"grid","values":{"rows":1,"columns":6,"spacing":1}}}}
{"op":"shapeTopology","name":"posts"}
~~~

The six posts are one live mesh on the entity Fence. The four-post recipe is recoverable by replacing sites again. To bake only the generator on the same shape, use this command.

~~~jsonl
{"op":"shapeEdits","name":"posts","action":"apply","upTo":0}
~~~

Use geometryInfo without name for the node, port, type, range and default reference. With name it returns geometry, topology and users. geometryEdit merges by node or group name. Each supplied entry replaces the entire named node or definition. A null entry deletes it. Send related rewires, removals and a new output together in one operation. Other nodes, definitions, smoothing and polygon edits stay intact. Invalid changes fail atomically. Save a copy of the graph first for an agent-side undo. Restore a complete recipe with shape. Studio has ordinary scene undo and redo.

## Network format

The geometry field contains nodes (an object keyed by unique names), output (the name of a mesh node) and optional groups. A node has kind, optional inputs mapping input names to source node names, and optional values mapping numeric ports to literal numbers. A wire overrides the literal, which overrides the default. Number wires can drive any number port, including integral counts. A position pair records Studio layout only. Each node produces one mesh, selection, points array or number. Mesh outputs can fan out. Evaluation caches a shared result once per network invocation and visits only branches feeding output. Structural validation includes disconnected nodes.

| Nodes | Inputs and behavior |
| --- | --- |
| box, plane, sphere, cylinder, cone, torus | Reuse primitive shape recipes. Radius is half-width for box and plane. Height is depth on a horizontal plane. Torus thickness is its minor radius. Segments are 3–64. |
| number, add, multiply | Value, or two operands a and b. Use wires to share one control among many nodes. |
| normal, partSelection, selection | Query faces within angle radians of direction x,y,z, query part, or supply a full [polygon selector](PolygonModeling.md) in selector. The query resolves on each consuming mesh. |
| transform | Mesh and optional selection. Translate x,y,z after scaling sx,sy,sz and rotating rx,ry,rz in radians about the origin. |
| extrude, inset, delete, setPart | Mesh plus selection. Delete requires a selection. Others default to everything. Amount controls distance for extrude and inset. setPart assigns part, read back with partSelection. |
| solidify, subdivide | Mesh plus amount for thickness, or levels for Catmull-Clark subdivision. |
| grid | A centered XZ array of points with columns, rows and spacing. |
| scatter | Sample count positions on mesh, optionally restricted by selection. Each triangle is weighted by area. Set seed for a repeatable sample. |
| instance | Place mesh at points. Uniform scale can vary by a fraction variation. Random rotations are within ±yaw radians around Y. Set an independent seed. |
| join | Combine meshes a and b as independent components, preserving UVs, face parts and edge flags. No coincident vertices are welded. |
| group, input, parameter | Call a named group using group and value. A definition with an input node also takes mesh. input reads that mesh and parameter reads value. Each definition has its own nodes and output. Calls, including calls from other groups, reference the same root groups dictionary. |

The node editor operates on a shared mesh in local space. Scatter makes point positions. Instance realizes copies as independent polygon shells during evaluation, so later polygon operations, picking, baking and export see every copy. Copies are not separate entities or hardware draw instances. Use multiple put calls with the same mesh key when independent entity transforms are needed. Joins preserve part indices without assigning a new visual material.

## Limits and errors

A recipe may contain 128 nodes total across the root and at most 16 group definitions. Connections and group calls must be acyclic, including disconnected branches. Inputs must match the socket type. Misspelled names and ports, invalid ranges, non-finite numbers, fractional counts, missing mandatory wires and non-mesh outputs fail with modeling errors. Only the output branch allocates geometry, so geometry-dependent errors in an unused branch appear when connected.

Each evaluated mesh has a 65,536 triangle cap. Expansion, including calls, is limited to 512 evaluated nodes, 262,144 intermediate triangles and 16,384 intermediate points. A single point generator can emit at most 4,096 sites. Growth operations check predicted counts before expanding; conservative estimates may reject an operation even when its final selection is small. Ordinary polygon stack and scene limits still apply afterward.
