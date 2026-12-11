// Exercise the shipped level through a fresh MCP process. All previews advance
// private copies, then one live playhead supplies independent mechanical checks.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { basename, join } from "node:path";
import { fileURLToPath } from "node:url";
import { withMeridian } from "./MeridianMCP.mjs";

const workspace = fileURLToPath(new URL(".", import.meta.url));
const project = "Breakwater";
const directory = join(workspace, project);
const hash = data => createHash("sha256").update(data).digest("hex");
async function recipe(script) {
  return (await readFile(join(directory, "Scripts", script + ".jsonl"), "utf8")).trim().split("\n").map(JSON.parse);
}

const shots = await recipe("OceanStudy"), listen = await recipe("OceanListen");
const start = shots.find(c => c.op === "step").ticks;
const timeline = shots.find(c => c.op === "cutscene").timeline;
assert.deepEqual(Object.keys(timeline).sort(), ["cameras", "duration"]);
const takes = listen.filter(c => c.op === "sound");
const surfaces = takes.filter(c => c.oceanContacts).map(c => c.oceanContacts);
const [piles, rocks, [hull]] = surfaces;
const member = hit => hit.response.input.collider;
const watts = array => array.reduce((sum, hit) => sum + hit.water.power, 0);
const ms = tick => (tick - start) * (1000 / 60);
const round = v => Number(v.toFixed(5));

// Listen for distinct attacks in the clapper's own PCM. No event times are
// sent to the simulation. Account for 120 ms of below-threshold ring-out.
function attacks(bytes) {
  const onsets = [];
  let last = -48000;
  for (let j = 44; j < bytes.length; j += 4) {
    const frame = (j - 44) / 4;
    if (Math.max(Math.abs(bytes.readInt16LE(j)), Math.abs(bytes.readInt16LE(j+2))) > 400) {
      if (frame - last > 5760) onsets.push(frame);
      last = frame;
    }
  }
  return onsets;
}

const result = await withMeridian({workspace,project,worker:"ocean-contacts"}, async call => {
  const original = await call("projectOverview");
  assert.deepEqual(original.missingFiles, []);
  assert.equal(original.unsavedChanges, false);
  for (const asset of ["Sound Water at piles", "Sound Buoy bronze"]) {
    assert.ok(!original.assets[asset]);
  }
  await call("runScript", {path:"@scripts/OceanStudy.jsonl"});
  await call("assert", {path:"/tick", equals:start});
  const modes = {};
  for (const name of ["Quay Rinse pile 4", rocks[0], hull, hull+" cup"]) {
    const response = await call("vibrationReport", {name});
    assert.ok(response.mass > 0 && response.frequenciesHz[0] > 0);
    modes[name] = {triangles:response.triangles, massKg:round(response.mass),
                   frequenciesHz:response.frequenciesHz.map(round)};
  }
  const folder = await mkdtemp(join(directory,"Review","ocean-check-"));
  try {
    async function preview(name, parameters) {
      const path = "@renders/" + basename(folder) + "/" + name;
      const status = await call("sound", {...parameters,path,includeMedia:false});
      const wav = await readFile(join(folder,name));
      assert.equal(wav.readUInt32LE(24),48000);
      assert.equal(wav.readUInt16LE(22),2);
      assert.equal(wav.readUInt16LE(34),16);
      assert.equal(wav.length,44 + 4*status.frames);
      return {status,wav};
    }

    let starts = [];
    const tracks = {};
    for (const {op,path,...options} of takes) {
      const name = basename(path), {status,wav} = await preview(name,options);
      const levels = status.levels;
      assert.equal(status.frames,timeline.duration*800);
      assert.equal(levels.silent,false);
      assert.equal(levels.fullScaleSamples,0);
      if (options.solo) starts = attacks(wav);
      tracks[name] = {frames:status.frames, sha256:hash(wav), peakDBFS:round(levels.samplePeakdBFS),
                      monoRMSdBFS:round(levels.monoRMSdBFS), loudestQuarterSecond:levels.loudestWindow.startSeconds};
    }
    assert.ok(starts.length >= 2);
    assert.equal(new Set(Object.values(tracks).map(t => t.sha256)).size,takes.length);
    await call("assert",{path:"/tick",equals:start});

    const landmarks = [633,668,735,786,807,816,825,853,1144,1242];
    const heard = new Map(starts.map(frame => [start + Math.floor(frame/800),frame/48]));
    const ticks = [...new Set([...landmarks,...heard.keys()])].sort((a,b)=>a-b);
    const pressure = [], strikes = [];
    let clock = start, worstBalance = 0, peakReturn = 0, simultaneous = 0;
    for (const tick of ticks) {
      const state = await call("step",{ticks:tick-clock});
      clock = tick;
      assert.equal(state.tick,tick);
      const report = await call("acoustics");
      const dynamic = await call("bodyReport",{name:hull});
      assert.equal(report.usesRecordedAudio,false);
      const hits = report.oceanReceivers;
      const pier = hits.filter(h => piles.includes(member(h)));
      const ledge = hits.filter(h => rocks.includes(member(h)));
      const float = hits.filter(h => h.body === hull);
      for (const hit of hits) {
        const r = hit.response;
        assert.ok(r.input.impulse > 0 && r.input.energy > 0);
        assert.ok(Math.abs(hit.water.power/60-r.input.energy) < 1e-8);
        assert.ok(r.splashWork+r.structuralWork <= r.input.energy+1e-9);
        assert.deepEqual(r.point,hit.water.point);
      }
      for (const group of [pier,ledge,float]) {
        if (group.length) assert.ok(group.some(h => h.response.structuralWork > 0));
      }
      if ([pier,ledge,float].every(group => watts(group)>0)) simultaneous++;
      const residual = report.fluids[hull]?.power ?? 0;
      const error = Math.abs((residual + watts(float))/60 - dynamic.hydraulicWork);
      assert.ok(error < 1e-8);
      worstBalance = Math.max(worstBalance,error);
      const returns = Object.values(report.oceanReturns).reduce((s,h) => s+h.power,0);
      peakReturn = Math.max(returns,peakReturn);
      if (landmarks.includes(tick)) pressure.push({
        tick, timeS:round(ms(tick)/1000), timberW:round(watts(pier)), rockW:round(watts(ledge)),
        landedOnRockW:round(watts(ledge.filter(h=>h.breaker != null))), returnW:round(returns),
        shellW:round(watts(float.filter(h=>member(h)===hull))), tireW:round(watts(float.filter(h=>member(h)!==hull))),
        residualDragW:round(residual), acceptedDragW:round(60*dynamic.hydraulicWork)
      });
      if (heard.has(tick)) {
        const hit = report.impacts.find(h=>h.a===hull+" clapper" && h.input.b.shellID===hull+" cup" && h.input.impactEnergy>0.001);
        assert.ok(hit,"Audible attack without a measured rim strike at "+tick);
        const delay = heard.get(tick)-ms(hit.tick);
        assert.ok(delay>=0 && delay<50);
        strikes.push({tick:hit.tick,face:hit.b,impulseNs:round(hit.input.normalImpulse),
                      collisionJ:round(hit.input.impactEnergy),audioOnsetS:round(heard.get(tick)/1000),delayMs:round(delay)});
      }
    }
    assert.ok(simultaneous>=3 && peakReturn>0);
    assert.ok(pressure.some(p=>p.landedOnRockW>0));
    assert.ok(pressure.some(p=>p.shellW>0 && p.tireW>0));

    // Keep the real scene and playhead. Remove the forcing, then remove the
    // water itself. A solid contact group never includes clapper or free surf.
    await call("physics",{gravity:0});
    assert.deepEqual((await call("acoustics")).oceanReceivers,[]);
    const group = {simulate:true,seconds:0.5,oceanContacts:[...new Set(surfaces.flat())]};
    const zeroG = await preview("zero-g.wav",group);
    assert.ok(zeroG.status.levels.silent);
    await call("physics",{gravity:original.physics.gravity});
    await call("environment",{ocean:null});
    const dry = await preview("dry.wav",group);
    assert.ok(dry.status.levels.silent);
    // Re-run the fixed camera without any authored wave packet or director.
    // Check the negative control changed only the incoming breaker list.
    const ordinary = await recipe("OceanSwell");
    const source = JSON.parse(await readFile(join(directory,original.activeScene),"utf8"));
    assert.deepEqual(ordinary.find(c=>c.op==="environment").ocean,{...source.environment.ocean,breakers:[]});
    assert.ok(!ordinary.some(c=>c.op==="cutscene"));
    for (const {op,...args} of ordinary) {
      if (op==="renderMovie") break;
      await call(op,args);
    }
    // Rebind one post in place. An alias must be sample-identical. A
    // stiffness edit changes its vibration while the incident wave stays put.
    async function testPile() {
      const name = "Quay Rinse pile 4";
      const alias = "Test specimen";
      const original = await call("physicalMaterial",{name:"wood"});
      const read = async () => {
        const response = (await call("acoustics",{name})).oceanReceivers[0].response;
        const audio = await preview("post.wav",{simulate:true,seconds:0.7,oceanContacts:[name],receiverOnly:true});
        assert.equal(audio.status.levels.silent,false);
        return {joules:response.input.energy, impulseNs:response.input.impulse, position:response.point,
                firstHz:response.modes[0].frequencyHz, pcm:hash(audio.wav)};
      };
      const wood = await read();
      await call("physicalMaterial",{name:alias,base:"wood"});
      await call("put",{name,physicalMaterial:alias});
      assert.deepEqual(await read(),wood);
      const young = original.youngModulus;
      assert.ok(young>0);
      await call("physicalMaterial",{name:alias,youngModulus:young/4});
      const softer = await read();
      assert.equal(wood.joules,softer.joules);
      assert.equal(wood.impulseNs,softer.impulseNs);
      assert.deepEqual(wood.position,softer.position);
      assert.notEqual(wood.pcm,softer.pcm);
      assert.ok(Math.abs(wood.firstHz/softer.firstHz-2)<1e-6);
      await call("put",{name,physicalMaterial:"wood"});
      await call("physicalMaterial",{name:alias,remove:true});
      await call("assert",{path:"/tick",equals:668});
      return {name, tick:668, aliasIdentical:true, youngModulusPa:young, wood, quarterStiffness:softer};
    }
    const swell = [];
    let control;
    clock = start;
    for (const tick of [633,668,888,1144,1242]) {
      await call("step",{ticks:tick-clock});
      clock = tick;
      const r = await call("acoustics");
      assert.equal(r.usesRecordedAudio,false);
      const hits = r.oceanReceivers;
      assert.ok(hits.every(hit=>hit.breaker==null));
      assert.deepEqual(r.oceanReturns,{});
      const timberW = round(watts(hits.filter(h=>piles.includes(member(h)))));
      const rockW = round(watts(hits.filter(h=>rocks.includes(member(h)))));
      const shellW = round(watts(hits.filter(h=>member(h)===hull)));
      const tireW = round(watts(hits.filter(h=>h.body===hull && member(h)!==hull)));
      assert.ok(timberW>0 && rockW>0 && shellW+tireW>0);
      swell.push({tick,timberW,rockW,shellW,tireW});
      if (tick===668) control = await testPile();
    }
    assert.ok(swell.some(row=>row.shellW>0));
    assert.ok(swell.some(row=>row.shellW===0 && row.tireW>0));
    return {scene:original.activeScene,entities:original.entityCount,startTick:start,durationTicks:timeline.duration,
            usesRecordedAudio:false,simultaneousSamples:simultaneous,sampledTicks:ticks.length,
            maxHullBalanceErrorJ:worstBalance,zeroGravitySilent:true,noOceanSilent:true,
            modes,pressure,strikes,swell,control,tracks};
  } finally {
    await rm(folder,{recursive:true,force:true});
  }
});
console.log(JSON.stringify(result,null,2));
