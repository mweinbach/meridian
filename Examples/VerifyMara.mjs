// Run from the repository root after compiling the native finish-mara tool.
// The project, extracted maps and private drafts last only for this verification.
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { createReadStream } from "node:fs";
import { access, copyFile, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { withMeridian } from "./MeridianMCP.mjs";

const actor = fileURLToPath(new URL("./Breakwater/Art/Models/Mara/", import.meta.url));
const bake = resolve(process.argv[2] ?? ".build/finish-mara");
const workspace = await mkdtemp(join(tmpdir(),"meridian-character-"));
const project = "Portrait";
const root = join(workspace,project);
const input = join(root,"Art/Models/Control.glb");
const output = join(root,"Art/Models/Keeper.glb");
const run = (worker,task) => withMeridian({workspace,project,worker},task);
const request = {
  source:"@models/Control.glb", path:"@models/Keeper.glb", registerAs:"Keeper",
  parts:[0,2,3,4,5,20,21,24,25,26,35,39], triangleBudget:1100000
};

async function digest(path) {
  const sha = createHash("sha256");
  for await (const bytes of createReadStream(path)) sha.update(bytes);
  return sha.digest("hex");
}

try {
  await withMeridian({workspace,worker:"planner"},async call => {
    await call("createProject",{path:project,name:"Portrait study",remember:false,terrain:false,
      folders:{models:"Art/Models",textures:"Art/Surfaces",scenes:"Levels"}});
    await copyFile(join(actor,"Mara.control.glb"),input);
    await call("save");
    await call("planWork",{tasks:[{task:"finish",title:"Refine and texture the rig",scopes:["/assets/Keeper"]}]});
  });

  const receipt = await run("character",async call => {
    const plan = await call("refineModel",{...request,previewOnly:true});
    assert.equal(plan.sourceImages.length,16);
    assert.ok(plan.sourceImages.every(slot=>slot.replaceable));
    assert.equal(plan.triangles,1099014);
    await promisify(execFile)(bake,[input,"--maps",join(root,"Art/Surfaces/Charts")]);
    const replaceImages = plan.sourceImages.map(({index})=>({index,path:"@textures/Charts/"+index+".png"}));
    const lease = await call("claimWork",{task:"finish",worker:"character"});
    return call("stageWork",{task:"finish",worker:"character",revision:lease.revision,submit:true,
      commands:[{op:"refineModel",...request,replaceImages}]});
  });

  await assert.rejects(access(output),{code:"ENOENT"});
  await run("reviewer",async call => {
    const review = await call("reviewWork",{task:"finish"});
    assert.equal(review.item.revision,receipt.revision);
    assert.deepEqual(review.conflicts,[]);
    await call("mergeWork",{task:"finish",revision:review.item.revision});
  });

  const result = await run("readback",async call => {
    const state = await call("projectOverview");
    assert.equal(state.unsavedChanges,false);
    assert.deepEqual(state.missingFiles,[]);
    const info = await call("assetInfo",{name:"Keeper"});
    const triangles = info.parts.reduce((sum,p)=>sum+p.triangles,0);
    assert.equal(triangles,1099014);
    assert.equal(info.parts.length,48);
    assert.equal(info.joints.length,54);
    assert.equal(Object.keys(info.clips).length,6);
    return {triangles,parts:info.parts.length,joints:info.joints.length,clips:Object.keys(info.clips).length};
  });
  const sha256 = await digest(output);
  assert.equal(sha256,await digest(join(actor,"Mara.glb")));
  assert.equal(await digest(input),await digest(join(actor,"Mara.control.glb")));
  console.log(JSON.stringify({...result,maps:16,privateUntilMerge:true,matchedShippedGLB:true,sha256},null,2));
} finally {
  await rm(workspace,{recursive:true,force:true});
}
