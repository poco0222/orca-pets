import {readFileSync} from 'node:fs';
import {Skeleton, seekAnimation} from '@openbone/runtime';

const [projectFile, manifestFile, ...selection] = process.argv.slice(2);
const project = JSON.parse(readFileSync(projectFile, 'utf8'));
const {states} = JSON.parse(readFileSync(manifestFile, 'utf8'));
const animations = new Map(project.animations.map(clip => [clip.id, clip]));
const mainClip = name => ({running: 'work', jumping: 'jump'}[name] ?? name);
const layeredHead = ['earL', 'earR'].every(id => project.skeleton.slots.some(slot => slot.id === id));

function segments(name, state) {
  const {frames, rows, columns, frameDurationsMs: durations} = state;
  if (![frames, rows, columns].every(n => Number.isSafeInteger(n) && n > 0) ||
      frames > rows * columns || durations.length !== frames ||
      !durations.every(n => Number.isSafeInteger(n) && n > 0)) {
    throw Error(`Invalid grid or frame durations for ${name}`);
  }
  if (state.slices != null && (typeof state.slices !== 'object' || Array.isArray(state.slices))) {
    throw Error(`Invalid slice dictionary for ${name}`);
  }
  const slices = Object.values(state.slices ?? {});
  if (slices.some(s => s === null || typeof s !== 'object')) throw Error(`Invalid slice in ${name}`);
  slices.sort((a, b) => a.startFrame - b.startFrame);
  let end = 0;
  const stitched = slices.some(s => s.clip != null);
  for (const [i, s] of slices.entries()) {
    if (!Number.isSafeInteger(s.startFrame) || !Number.isSafeInteger(s.frames) ||
        s.frames <= 0 || s.startFrame < end || s.startFrame + s.frames > frames ||
        (stitched && i > 0 && s.startFrame !== end) ||
        (s.clip != null && (typeof s.clip !== 'string' || !s.clip))) {
      throw Error(`Invalid slice in ${name} at frame ${s.startFrame}`);
    }
    end = s.startFrame + s.frames;
  }
  if (stitched) {
    if (end !== frames) throw Error(`Uncovered tail in ${name}`);
    const prefix = slices[0].startFrame;
    return [...(prefix ? [{startFrame: 0, frames: prefix}] : []), ...slices];
  }
  if (name === 'running') {
    const split = state.workEntryStartFrame;
    if (!Number.isInteger(split) || split <= 0 || split >= frames) throw Error('Invalid work entry');
    return [{startFrame: 0, frames: split, clip: 'work'}, {startFrame: split, frames: frames - split, clip: 'sit'}];
  }
  return [{startFrame: 0, frames}];
}

function headPoints(item) {
  if (layeredHead) {
    const points = [];
    for (let i = 0; i < item.vertices.length; i += 2) {
      points.push([project.originX + item.vertices[i], project.originY - item.vertices[i + 1]]);
    }
    return {[item.slot.data.id]: points};
  }
  const groups = {head: [], earL: [], earR: []};
  for (const [i, influences] of (item.attachment.weights ?? []).entries()) {
    const weights = Object.fromEntries(influences.map(w => [w.bone, w.weight]));
    const sum = Object.keys(groups).reduce((n, id) => n + (weights[id] ?? 0), 0);
    if (sum < 0.6 || (weights.hairL ?? 0) + (weights.hairR ?? 0) > 0.25) continue;
    const group = Object.keys(groups).reduce((a, b) => (weights[b] ?? 0) > (weights[a] ?? 0) ? b : a);
    groups[group].push([project.originX + item.vertices[i * 2], project.originY - item.vertices[i * 2 + 1]]);
  }
  return groups;
}

function drawPose(skeleton) {
  return skeleton.drawList().map(item => ({
    slot: item.slot.data.id,
    image: item.image.id,
    xy: Array.from(item.vertices),
    uv: Array.from(item.uvs),
    triangles: Array.from(item.indices),
    ...(item.slot.data.id === 'head' || (layeredHead && ['earL', 'earR'].includes(item.slot.data.id))
      ? {headPoints: headPoints(item)} : {}),
  }));
}

const sheets = {};
const owned = Object.keys(states).filter(name => animations.has(mainClip(name)) ||
  Object.values(states[name].slices ?? {}).some(s => s?.clip && animations.has(s.clip)));
for (const name of selection.length ? selection : owned) {
  const state = states[name];
  if (!state) throw Error(`Unknown state: ${name}`);
  const poses = [];
  for (const part of segments(name, state)) {
    const clip = part.clip ?? mainClip(name);
    const animation = animations.get(clip);
    if (!animation) throw Error(`Missing OpenBone animation: ${clip}`);
    const skeleton = new Skeleton(project);
    const durations = state.frameDurationsMs;
    let elapsedMs = part.clip ? 0 : durations.slice(0, part.startFrame).reduce((a, b) => a + b, 0);
    for (const duration of durations.slice(part.startFrame, part.startFrame + part.frames)) {
      seekAnimation(skeleton, animation, elapsedMs / 1000);
      poses.push(drawPose(skeleton));
      elapsedMs += duration;
    }
  }
  sheets[name] = poses;
}
if (sheets.dragged) sheets.setupPose = drawPose(new Skeleton(project));
process.stdout.write(JSON.stringify(sheets));
