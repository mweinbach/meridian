// Run with Node 22+ and a release meridian executable. No saved scene edits.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { basename, join } from "node:path";
import { fileURLToPath } from "node:url";
import { withMeridian } from "./MeridianMCP.mjs";

const workspace = fileURLToPath(new URL(".", import.meta.url));
const project = "Sluice";
const hash = value => createHash("sha256").update(value).digest("hex");
const range = values => [Math.min(...values), Math.max(...values)];

// Analyze the received PCM without using the model's predicted frequency.
function listen(wav) {
  const sampleRate = wav.readUInt32LE(24);
  assert.equal(sampleRate, 48000);
  assert.equal(wav.readUInt16LE(22), 2);
  assert.equal(wav.readUInt16LE(34), 16);
  assert.equal(wav.toString("ascii", 36, 40), "data");
  assert.equal(wav.length, 44 + sampleRate * 5 * 4);
  const mono = Float64Array.from({length: sampleRate * 5}, (_, i) =>
    (wav.readInt16LE(44+4*i) + wav.readInt16LE(46+4*i)) / 65536);
  const first = mono.findIndex(s => s !== 0);
  if (first < 0) {
    assert.ok(wav.subarray(44).every(byte => byte === 0), "Silent control had opposite stereo energy");
    return null;
  }
  // Apply a Hann window before the next strike, then refine the strongest bin.
  const samples = mono.slice(first, first + Math.round(sampleRate * 0.23));
  for (let i = 0; i < samples.length; i++) samples[i] *= 0.5 - 0.5 * Math.cos(2*Math.PI*i/(samples.length-1));
  let peak = 0, power = -1;
  function probe(hz) {
    const c = 2 * Math.cos(2 * Math.PI * hz / sampleRate);
    let x = 0, y = 0;
    for (let i = 0; i < samples.length; i++) {
      const next = samples[i] + c*x - y;
      y = x;
      x = next;
    }
    const p = x*x + y*y - c*x*y;
    if (p > power) { peak = hz; power = p; }
  }
  for (let hz = 45; hz <= 10000; hz += 3) probe(hz);
  const center = peak;
  for (let step = -60; step <= 60; step++) probe(center + step/20);
  return {onset: first/sampleRate, measuredPeakHz: peak, windowSeconds: samples.length/sampleRate};
}

async function trial(call, folder, scenario, change) {
  const level = scenario === "calm" ? "Still-water" : "main";
  await call("load", {path: "@scenes/" + level + ".scene.json", details: false});
  if (change) await call(...change);
  const settings = await call("physics");
  assert.equal(settings.usesRecordedAudio, false);
  let audio;
  if (["calm", "wave", "soft"].includes(scenario)) {
    const path = "@renders/" + basename(folder) + "/" + scenario + ".wav";
    const capture = await call("sound", {seconds: 5, solo: "Fog bell", simulate: true, path, includeMedia: false});
    assert.equal(capture.levels.fullScaleSamples, 0);
    const wav = await readFile(join(folder, scenario + ".wav"));
    audio = {sha256: hash(wav), spectrum: listen(wav)};
    assert.equal(capture.levels.silent, audio.spectrum === null);
    await call("assert", {path: "/tick", equals: 0});
  }

  const measurements = [], impacts = [], body = [], water = [];
  for (let tick = 4; tick <= 300; tick += 4) {
    await call("step", {ticks: 4});
    const events = await call("acoustics", {name: "Clapper"});
    const float = await call("bodyReport", {name: "No 4"});
    const basin = await call("basinReport", {name: "Tide race"});
    assert.equal(events.tick, tick);
    assert.equal(basin.tick, tick);
    assert.equal(float.tick, tick);
    impacts.push(...events.impacts);
    body.push(float);
    water.push(basin);
    measurements.push(float, basin);
  }
  const hits = impacts.filter(i => i.input.impactEnergy > 0);
  const first = hits[0];
  const modes = first && (first.a === "Clapper" ? first.modesB : first.modesA);
  const volumes = range(water.map(v => v.volume));
  assert.ok(volumes[1] - volumes[0] < 0.0001, "Unexpected volume drift in a sealed channel");
  return {
    scenario, physicalCheckpoints: body.length, strikes: hits.length, strikeTicks: hits.map(i => i.tick),
    slidingOrRollingUpdates: impacts.length - hits.length, firstPulseMS: (first?.duration ?? 0)*1000,
    firstPeakForceN: first?.peakForce ?? 0, firstWetModeHz: modes?.[0]?.frequencyHz ?? null,
    largestImpactN: Math.max(0, ...hits.map(i => i.peakForce)),
    floatHeightRangeM: range(body.map(r => r.position[1])), volumeRangeM3: volumes,
    maxDrops: Math.max(...water.map(v => v.droplets)), maxVolumeAloftML: Math.max(...water.map(v => v.airborneVolume))*1e6,
    peakSampledShearHeatJ: Math.max(...water.map(v => v.viscousHeat ?? 0)),
    sampledBodyAndWaterSHA256: hash(JSON.stringify(measurements)), audio
  };
}

const results = await withMeridian({workspace, project, worker: "materials-check"}, async call => {
  const info = await call("projectOverview");
  assert.equal(info.unsavedChanges, false);
  assert.equal(info.sequences.find(s => s.name === "Tidal release")?.cues, 0);
  assert.deepEqual(info.missingFiles, []);
  const folder = await mkdtemp(join(workspace, project, "Review", "physics-check-"));
  try {
    const calm = await trial(call, folder, "calm");
    const surge = await trial(call, folder, "wave");
    const soft = await trial(call, folder, "soft", ["physicalMaterial", {name: "Bell bronze", youngModulus: 28e9}]);
    const lowG = await trial(call, folder, "planet", ["physics", {gravity: 2.4516625}]);
    const thick = await trial(call, folder, "viscous", ["physics", {dynamicViscosity: 10}]);
    assert.equal(calm.strikes, 0);
    assert.equal(calm.audio.spectrum, null);
    assert.ok(surge.strikes > 0);
    assert.deepEqual(surge.strikeTicks, soft.strikeTicks);
    assert.equal(surge.sampledBodyAndWaterSHA256, soft.sampledBodyAndWaterSHA256);
    assert.ok(soft.firstPulseMS > surge.firstPulseMS && soft.firstPeakForceN < surge.firstPeakForceN);
    for (const take of [surge, soft]) {
      const measured = take.audio.spectrum;
      assert.ok(measured.onset >= take.strikeTicks[0]/60 && measured.onset < (take.strikeTicks[0]+1)/60);
      assert.ok(Math.abs(measured.measuredPeakHz - take.firstWetModeHz) < 1);
    }
    assert.ok(Math.abs(surge.audio.spectrum.measuredPeakHz / soft.audio.spectrum.measuredPeakHz - 2) < 0.005);
    assert.notDeepEqual(lowG.strikeTicks, surge.strikeTicks);
    assert.ok(thick.maxVolumeAloftML < surge.maxVolumeAloftML);
    assert.ok(thick.peakSampledShearHeatJ > surge.peakSampledShearHeatJ);
    return [calm, surge, soft, lowG, thick];
  } finally {
    await rm(folder, {recursive: true, force: true});
  }
});
console.log(JSON.stringify(results, null, 2));
