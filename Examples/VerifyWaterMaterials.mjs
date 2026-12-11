// Run the native material lab through MCP. A fresh workspace keeps the linked
// game, its scenes and any captures open in Studio out of the experiment.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { withMeridian } from "./MeridianMCP.mjs";

const source = await readFile(new URL("./WaterMaterials.jsonl", import.meta.url), "utf8");
const recipe = source.trim().split("\n").map(line => JSON.parse(line));
const hash = data => createHash("sha256").update(data).digest("hex");
const [option, destination] = process.argv.slice(2);
if (option && (option !== "--previews" || !destination)) {
  throw new Error("Usage: node Examples/VerifyWaterMaterials.mjs [--previews NEW_DIRECTORY]");
}
const workspace = await mkdtemp(join(tmpdir(), "meridian-materials-"));

// Measure the rendered stereo PCM independently of the reported mode list.
// The jet continues throughout. For the pour, keep only the free decay.
function peakHz(wav, event) {
  const frames = (wav.length-44)/4, start = event === "Pour" ? frames/2 : 0;
  const samples = Float64Array.from({length:frames-start}, (_,i) => {
    const p = 44 + 4*(i+start);
    const hann = 0.5 - 0.5*Math.cos(2*Math.PI*i/(frames-start-1));
    return (wav.readInt16LE(p) + wav.readInt16LE(p+2)) * hann;
  });
  // Goertzel search over the same fixed band for every stiffness.
  let peak = 0, best = 0;
  function measure(f) {
    const c = 2*Math.cos(2*Math.PI*f/48000);
    let a = 0, b = 0;
    for (let i=0; i<samples.length; i++) {
      const q = samples[i] + c*a - b;
      b = a;
      a = q;
    }
    const power = a*a+b*b-c*a*b;
    if (power > best) { best = power; peak = f; }
  }
  for (let f=100; f<=800; f++) measure(f);
  const coarse = peak;
  for (let i=-19; i<=19; i++) measure(coarse+i/20);
  return peak;
}

// Fixed slots, shared gain and short end fades. Keep unedited takes too.
function sequence(slots, gainDB) {
  const gain = 10**(gainDB/20), frames = slots.reduce((n,[,size]) => n+size,0);
  const audio = Buffer.alloc(44+4*frames);
  slots[0][0].copy(audio,0,0,44);
  audio.writeUInt32LE(audio.length-8,4);
  audio.writeUInt32LE(audio.length-44,40);
  let offset = 44;
  for (const [wav,size] of slots) {
    const n = (wav.length-44)/4;
    assert.ok(n<=size);
    for (let i=0; i<n; i++) {
      const scale = gain*Math.min(1,i/480,(n-i-1)/1440);
      // Match the game's Float32 mix bus before quantizing to signed PCM.
      for (const j of [4*i,4*i+2]) {
        const sample = Math.fround(wav.readInt16LE(44+j)*scale);
        audio.writeInt16LE(Math.round(sample),offset+j);
      }
    }
    offset += size*4;
  }
  return audio;
}

async function study(call) {
  const execute = ({op,...args}) => call(op, op === "sound" ? {...args,includeMedia:false} : args);
  const inputs = [], files = [], originals = new Map(), stiffness = [];
  let setup, panel, material, probe;
  for (const command of recipe) {
    const result = await execute(command);
    if (command.op === "reset") setup = [];
    if (command.op === "put" && command.name === "Panel") {
      if (command.scale) panel = command;
      material = command.physicalMaterial;
    } else if (command.op === "acoustics") {
      assert.equal(result.usesRecordedAudio,false);
      assert.equal(result.liquidReceivers.length,1);
      probe = result.liquidReceivers[0];
    } else if (command.op === "sound") {
      assert.equal(result.sampleRate,48000);
      assert.equal(result.channels,2);
      assert.equal(result.levels.fullScaleSamples,0);
      assert.equal(result.levels.silent,false);
      const pcm = await readFile(join(workspace,command.path));
      const sha256 = hash(pcm);
      originals.set(command.path, pcm);
      files.push({name:command.path,sha256,frames:result.frames,peakDBFS:result.levels.samplePeakdBFS,
                  rmsDBFS:result.levels.monoRMSdBFS});
      if (!command.receiverOnly && !command.waterOnly) {
        inputs.push({setup,panel:{...panel,physicalMaterial:material},material,probe,command,sha256});
      }
    } else if (command.op !== "assert") setup.push(command);
  }
  assert.equal(files.length,24);
  const trials = [], histories = new Map();
  for (const {setup,panel,material,probe,command,sha256} of inputs) {
    for (const op of [...setup,panel]) await execute(op);
    const event = command.path.split("-")[0];
    const start = await call("liquidReport",{name:"Water"});
    if (event === "Pour") assert.ok(Math.abs(start.mass-1) < 1e-5);
    const samples = [], ticks = Math.ceil(command.seconds*60);
    let joules = 0, impulse = 0, structural = 0, splash = 0, active = 0;
    for (let tick = 1; tick <= ticks; tick++) {
      await call("step",{ticks:1});
      const state = await call("liquidReport",{name:"Water"});
      const report = await call("acoustics",{name:"Panel"});
      assert.equal(report.tick,tick);
      const hits = report.liquidReceivers.map(hit => {
        // Coupling is material dependent. All of the measured incident
        // motion, contact positions, impulses and dissipation must match.
        const {coupling,...input} = hit.input;
        assert.equal(input.collider,"Panel");
        assert.ok(hit.splashWork+hit.structuralWork <= input.energy+1e-10);
        active++;
        joules += input.energy;
        impulse += input.impulse;
        structural += hit.structuralWork;
        splash += hit.splashWork;
        return input;
      });
      samples.push([state,hits]);
    }
    const incidentSHA256 = hash(JSON.stringify(samples));
    if (!histories.has(event)) histories.set(event,incidentSHA256);
    assert.equal(incidentSHA256,histories.get(event),"Water motion or contact changed on "+material);
    assert.ok(active>0 && joules>0 && structural>0 && splash>0);
    const trial = {event,material,ticks,active,incidentSHA256,joules,impulse,structural,splash,
                   massKg:probe.receiver.meshStrike.mass,firstModeHz:probe.modes[0].frequencyHz,
                   decayRate:probe.modes[0].decayRate};
    trials.push(trial);
    if (material === "metal") {
      for (const op of [...setup,panel]) await execute(op);
      await call("physicalMaterial",{name:"Clone",base:"metal"});
      await call("put",{name:"Panel",physicalMaterial:"Clone"});
      const same = await execute(command);
      assert.equal(hash(await readFile(join(workspace,same.path))),sha256);
      trial.stiffness = [];
      for (const gpa of [200,112.5,50]) {
        await call("physicalMaterial",{name:"Clone",youngModulus:gpa*1e9});
        const report = await call("acoustics",{name:"Panel",ticks:event === "Pour" ? 27 : 31});
        const face = report.liquidReceivers[0];
        const incident = ({coupling,...rest}) => rest;
        assert.deepEqual(incident(face.input),incident(probe.input));
        const first = face.modes[0].frequencyHz, second = face.modes[1].frequencyHz;
        assert.ok(Math.abs(first/probe.modes[0].frequencyHz - Math.sqrt(gpa/200)) < 1e-5);
        const path = "Resonance.wav";
        await execute({...command,path,receiverOnly:true});
        const pcm = await readFile(join(workspace,path));
        if (gpa === 200) assert.equal(hash(pcm),hash(originals.get(event+"-Steel-surface.wav")));
        if (event === "Pour") stiffness.push([pcm,76800]);
        const measured = peakHz(pcm,event);
        assert.ok(Math.abs(measured-second)<4, "Unexpected panel spectrum at "+gpa+" GPa");
        trial.stiffness.push({gpa,firstModeHz:first,secondModeHz:second,peakHz:measured,sha256:hash(pcm)});
      }
      await execute(command);
      assert.notEqual(hash(await readFile(join(workspace,command.path))),sha256);
      trial.identicalRename = true;
      trial.quarterStiffnessHz = trial.stiffness.at(-1).firstModeHz;
    }
  }
  assert.equal(trials.length,8);
  if (destination) {
    const all = ["Pour","Stream"].flatMap(event =>
      ["Wood","Stone","Steel","Rubber"].map(name => [originals.get(event+"-"+name+".wav"),event==="Pour"?76800:172800]));
    const comparison = sequence(all,6), panelDemo = sequence(stiffness,21);
    await mkdir(destination);
    const stems = join(destination,"WaterMaterials");
    await mkdir(stems);
    for (const [name,wav] of originals) await writeFile(join(stems,name),wav);
    await writeFile(join(destination,"Water-Materials.wav"),comparison);
    await writeFile(join(destination,"Panel-Stiffness.wav"),panelDemo);
  }
  return {recipeSHA256:hash(source),trials,files};
}

try {
  const report = await withMeridian({workspace,worker:"liquid-material-check"},study);
  console.log(JSON.stringify(report,null,2));
} finally {
  await rm(workspace,{recursive:true,force:true});
}
