// Run with Node 22+ after building meridian. Each worker gets its own MCP
// process and scene. All coordination happens through the project work board.
import { mkdtemp, mkdir, readdir, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import assert from "node:assert/strict";
import { withMeridian } from "./MeridianMCP.mjs";

const keep = process.argv[2];
const base = keep ? resolve(keep) : tmpdir();
await mkdir(base, {recursive: true});
const root = await mkdtemp(join(base, "meridian-workers-"));
const project = join(root, "Yard");
const view = {width: 640, height: 360, backend: process.env.MERIDIAN_RENDERER || "software", includeMedia: false};

function session(worker, run, linked = true) {
  return withMeridian({workspace: root, project: linked ? "Yard" : null, worker}, run);
}

const jobs = [
  ["alloy", "Tune density and stiffness", "/physicalMaterials/Cast",
    {op: "physicalMaterial", name: "Cast", density: 7200, youngModulus: 112e9}],
  ["fit", "Resize and place the plate", "/entities/Specimen",
    {op: "put", name: "Specimen", scale: [1.5,0.02,0.4], position: [0,0.1,0]}],
  ["form", "Turn a dense ring", "/assets/Retaining ring",
    {op: "generateMesh", name: "Retaining ring", form: "torus", segments: 1024, rings: 512,
     radius: 0.143, tubeRadius: 0.024, triangleBudget: 1048576}],
  ["coat", "Bake a complete finish", "/assets/Royal blue~1*",
    {op: "generateMaterial", name: "Royal blue", pattern: "paintedSteel", size: 1024,
     color: [0.038,0.095,0.152], physicalMaterial: "Cast"}],
  ["gravity", "Change world acceleration", "/physics/gravity", {op: "physics", gravity: 3.72}]
];

async function submit(call, worker, task, commands) {
  const lease = await call("claimWork", {task, worker});
  return call("stageWork", {task, worker, revision: lease.revision, commands, submit: true});
}

async function merge(call, item, options = {}) {
  const review = await call("reviewWork", {task: item.task, ...options});
  assert.equal(review.item.revision, item.revision);
  assert.deepEqual(review.conflicts, []);
  await call("mergeWork", {task: item.task, revision: review.item.revision});
  return review;
}

try {
  const plan = await session("planner", async call => {
    await call("createProject", {path: "Yard", name: "Adjacent edits", terrain: false, remember: false,
      folders: {models: "Art/Geometry", textures: "Art/Surface", scenes: "Levels", renders: "Review"}});
    await call("physicalMaterial", {name: "Cast", base: "metal", density: 8000, youngModulus: 168e9});
    await call("put", {name: "Specimen", body: "dynamic", scale: [1,0.02,0.4],
      physicalMaterial: "Cast", solidFraction: 0.25, vibration: {}});
    await call("save");
    return call("planWork", {tasks: [
      {task: "assembly", title: "Place and frame the ring", scopes: ["/entities/Retainer","/camera"]},
      ...jobs.map(([task,title,scope]) => ({task, title, scopes: [scope], parent: "assembly"}))
    ]});
  }, false);
  assert.equal(plan.blockedBy.assembly.length, jobs.length);
  const results = await Promise.allSettled(jobs.map(([task,,,command]) =>
    session(task, call => submit(call, task, task, [command]))));
  for (const result of results) if (result.status === "rejected") throw result.reason;
  // Before publication the shared asset directories must still be empty.
  for (const dir of ["Geometry","Surface"]) assert.deepEqual(await readdir(join(project, "Art", dir)), []);
  const review = await session("reviewer", async call => {
    for (const result of results) await merge(call, result.value);
    const board = await call("workBoard");
    assert.deepEqual(board.ready, ["assembly"]);
    const parent = await submit(call, "lead", "assembly", [
      {op:"put",name:"Retainer",mesh:"Retaining ring",material:"Royal blue",position:[0,0.134,0]},
      {op:"camera",position:[0.32,0.41,0.51],yaw:-0.56,pitch:-0.46,fovY:0.72,near:0.018}
    ]);
    return merge(call, parent, {...view, preview:true, png:"@renders/preview.png"});
  });
  const result = await session("reopen", async call => {
    const info = await call("projectOverview");
    const owners = await call("sceneGraph", {material:"Cast"});
    const shape = await call("assetInfo", {name:"Retaining ring"});
    const body = await call("bodyReport", {name:"Specimen"});
    const modes = await call("vibrationReport", {name:"Specimen"});
    const frame = await call("render", {...view, png:"@renders/reopened.png"});
    assert.equal(info.work.merged, jobs.length + 1);
    assert.equal(info.unsavedChanges, false);
    assert.deepEqual(info.missingFiles, []);
    assert.equal(info.physics.gravity, 3.72);
    assert.equal(owners.matchedCount, 2);
    assert.equal(shape.parts[0].triangles, 1048576);
    assert.ok(Math.abs(body.mass - 7200 * 1.5 * 0.02 * 0.4 * 0.25) < 0.0001);
    assert.equal(frame.fingerprint, review.preview.fingerprint);
    const image = name => readFile(join(project,"Review",name + ".png"));
    assert.ok((await image("preview")).equals(await image("reopened")));
    return {merged: info.work.merged, massKg: body.mass, firstModeHz: modes.frequenciesHz[0],
      triangles: shape.parts[0].triangles, samePixels: true, renderer: frame.renderer};
  });
  console.log(JSON.stringify({...result, project: keep ? project : undefined}, null, 2));
} finally {
  if (!keep) await rm(root, {recursive: true, force: true});
}
