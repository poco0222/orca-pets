import {readFileSync} from 'node:fs';
import {Skeleton, seekAnimation} from '@openbone/runtime';

const [projectFile, manifestFile, ...selection] = process.argv.slice(2);
const project = JSON.parse(readFileSync(projectFile, 'utf8'));
const {states} = JSON.parse(readFileSync(manifestFile, 'utf8'));
const split = states.running.workEntryStartFrame;
const clips = {};
for (const animation of project.animations) {
  const state = animation.id === 'jump' ? 'jumping' : animation.id;
  if (states[state]) clips[state] = [[animation.id, states[state].frameDurationsMs]];
}
if (project.animations.some(clip => clip.id === 'work')) {
  clips.running = [
    ['work', states.running.frameDurationsMs.slice(0, split)],
    ['sit', states.running.frameDurationsMs.slice(split)],
  ];
}

function drawPose(skeleton) {
  return skeleton.drawList().map(item => ({
    slot: item.slot.data.id,
    image: item.image.id,
    xy: Array.from(item.vertices),
    uv: Array.from(item.uvs),
    triangles: Array.from(item.indices),
  }));
}

const sheets = {};
for (const state of selection.length ? selection : Object.keys(clips)) {
  if (!clips[state]) throw Error(`No editable clip for ${state}`);
  const poses = [];
  for (const [name, durations] of clips[state]) {
    const animation = project.animations.find(clip => clip.id === name);
    if (!animation) throw Error(`Missing OpenBone animation: ${name}`);
    const skeleton = new Skeleton(project);
    let elapsedMs = 0;
    for (const duration of durations) {
      seekAnimation(skeleton, animation, elapsedMs / 1000);
      poses.push(drawPose(skeleton));
      elapsedMs += duration;
    }
  }
  sheets[state] = poses;
}
if (clips.dragged) sheets.setupPose = drawPose(new Skeleton(project));
process.stdout.write(JSON.stringify(sheets));
