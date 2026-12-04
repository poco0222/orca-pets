"""Offline replays of the shipped HEIC frames, in 128-point sprite layers at manifest speed."""
import argparse
from bisect import bisect_right
from itertools import accumulate
import json
from pathlib import Path
import shutil
import subprocess

from PIL import Image, ImageDraw, ImageFont
from pillow_heif import open_heif

from head_region import stable_frames
from replay import FPS, SCALE, SIDE, font, pointer
from replay_standing import run_clip

ROOT = Path(__file__).resolve().parents[2]


class Track:
    def __init__(self, spans):
        self.spans = spans
        self.ends = list(accumulate(duration for _, _, duration in spans))

    def at(self, ms):
        state, frame, _ = self.spans[bisect_right(self.ends, ms)]
        return state, frame


def sleep_track(states, click_frame):
    sleep = states['sleeping']
    loop = stable_frames(sleep)
    start = loop.start
    if click_frame not in loop:
        raise ValueError('Choose a frame inside the sleeping loop.')
    durations = sleep['frameDurationsMs']
    entrance = sum(durations[:start])
    breath = sum(durations[start:loop.stop])
    # Mouse-up lands halfway through the requested cell, after two complete breaths.
    sleep_ms = entrance + 2 * breath + sum(durations[start:click_frame]) + durations[click_frame] // 2
    sleeping = run_clip({**states, 'sleeping': {**sleep, 'frames': loop.stop}}, 'sleeping', sleep_ms)
    assert sleeping[-1][:2] == ('sleeping', click_frame)
    wake_ms = sum(states['startled']['frameDurationsMs'])
    wake = run_clip(states, 'startled', wake_ms)
    assert not states['startled']['loop'] and [i for _, i, _ in wake] == list(range(30))
    lead = 480
    click = lead + sleep_ms
    spans = run_clip(states, 'idle', lead) + sleeping + wake + run_clip(states, 'idle', 1500)
    return Track(spans), lead, click, click + wake_ms


def seated_activity(states, name, active_ms, total_ms):
    spans = run_clip(states, name, active_ms)
    clip = states[name]
    start = clip['loopStartFrame']
    outgoing = spans[-1][1]
    if name == 'drinking' and start < outgoing < clip['frames'] - 1:
        for frame in range(outgoing + 1, clip['frames']):
            spans.append((name, frame, clip['frameDurationsMs'][frame]))
    for frame in range(min(outgoing - 1, start - 1), 0, -1):
        spans.append((name, frame, clip['frameDurationsMs'][frame]))
    release_end = sum(ms for _, _, ms in spans)
    spans.extend(run_clip(states, 'idle', total_ms - release_end))
    return Track(spans)


def read_cells(manifest):
    sprites = {}
    width, height = manifest['frameWidth'], manifest['frameHeight']
    for state in ('sitting', 'drinking', 'sleeping', 'startled', 'idle'):
        anim = manifest['states'][state]
        sheet = open_heif(ROOT / 'Assets' / anim['sheet']).to_pillow()
        for index in range(anim['frames']):
            x, y = index % anim['columns'] * width, index // anim['columns'] * height
            sprites[state, index] = sheet.crop((x, y, x + width, y + height)).resize(
                (SIDE*SCALE, SIDE*SCALE), Image.Resampling.LANCZOS)
    return sprites


def film(destination, width, duration, paint):
    height = 186
    base = Image.new('RGB', (width*SCALE, height*SCALE))
    draw = ImageDraw.Draw(base)
    for y in range(base.height):
        f = y / base.height
        draw.line((0, y, base.width, y), fill=(round(43-7*f), round(48-8*f), round(55-9*f)))
    command = ['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-r', str(FPS),
               '-s', f'{base.width}x{base.height}', '-i', '-', '-an', '-c:v', 'libx264', '-crf', '15',
               '-pix_fmt', 'yuv420p', '-movflags', '+faststart', str(destination)]
    def frames():
        for tick in range((duration * FPS + 999) // 1000):
            frame = base.copy()
            paint(frame, tick * 1000 / FPS)
            yield frame

    if not shutil.which('ffmpeg'):
        import cv2
        import numpy as np
        video = cv2.VideoWriter(str(destination), cv2.VideoWriter_fourcc(*'avc1'), FPS, base.size)
        if not video.isOpened():
            raise RuntimeError('H.264 encoding requires FFmpeg or an OpenCV video backend.')
        try:
            for frame in frames():
                video.write(cv2.cvtColor(np.asarray(frame), cv2.COLOR_RGB2BGR))
        finally:
            video.release()
        return
    with subprocess.Popen(command, stdin=subprocess.PIPE) as encoder:
        for frame in frames():
            encoder.stdin.write(frame.tobytes())
        encoder.stdin.close()
        if encoder.wait():
            raise RuntimeError(f'Could not finish {destination.name}.')


def export(directory, click_frame=None):
    directory.mkdir(parents=True, exist_ok=True)
    manifest = json.loads((ROOT / 'Assets/miko-animations.json').read_text())
    states = manifest['states']
    sprites = read_cells(manifest)
    try:
        title, caption = font(12), font(10)
    except StopIteration:
        title, caption = (ImageFont.truetype('/System/Library/Fonts/STHeiti Light.ttc', size * SCALE)
                          for size in (12, 10))

    def panel(canvas, cell, center, heading, status):
        sprite = sprites[cell]
        canvas.paste(sprite, ((center-SIDE//2)*SCALE, 27*SCALE), sprite)
        draw = ImageDraw.Draw(canvas)
        draw.text((center*SCALE, 9*SCALE), heading, font=title, fill='#f8edde', anchor='mt')
        draw.text((center*SCALE, 162*SCALE), status, font=caption, fill='#d0d3d1', anchor='mt')

    # These two idle activities are shown side by side at their normal desktop durations.
    pair_ms = 10100
    sit = seated_activity(states, 'sitting', 8500, pair_ms)
    tea = seated_activity(states, 'drinking', 8000, pair_ms)

    def sitting_and_tea(canvas, ms):
        a, b = sit.at(ms), tea.at(ms)
        seated = a[1] >= states['sitting']['loopStartFrame']
        sit_label = ('回到待机' if a[0] == 'idle' else '起身' if ms >= 8500 else
                     '坐稳呼吸' if seated else '放松肩膀' if a[1] >= 9 else '屈膝坐下')
        panel(canvas, a, 90, '坐下', sit_label)
        i = b[1]
        tea_label = ('回到待机' if b[0] == 'idle' else '收杯起身' if ms >= 8000 and i < 9 else
                     '坐下取杯' if i < 9 else '捧杯停留' if i <= 10 or i >= 27 else
                     '抬杯' if i < 18 else '喝一口' if i <= 20 else '慢慢放低')
        panel(canvas, b, 262, '喝热饮', tea_label)

    film(directory / 'Miko-Sitting-Tea-128pt.mp4', 352, pair_ms, sitting_and_tea)

    loop = stable_frames(states['sleeping'])
    first = loop.start
    click_frame = (first + loop.stop - 1) // 2 if click_frame is None else click_frame
    track, lead, click, restored = sleep_track(states, click_frame)
    durations = states['sleeping']['frameDurationsMs']
    asleep = lead + sum(durations[:first])
    breath = sum(durations[first:loop.stop])

    def sleeping_and_waking(canvas, ms):
        cell = track.at(ms)
        if ms < lead:
            label = '待机'
        elif ms < asleep:
            i = cell[1]
            label = ('屈膝伸手' if i < 8 else '掌心接住' if i < 11 else
                     '把尾巴拢进怀里' if i < 17 else '脸颊靠稳，闭眼')
        elif ms < click:
            label = f'熟睡 · 第 {int((ms-asleep)//breath)+1} 轮呼吸'
        elif ms < restored:
            i = cell[1]
            label = ('单击惊醒' if i < 4 else '抬头松手' if i < 9 else
                     '手掌落膝' if i < 14 else '扶膝承重' if i < 18 else '起身' if i < 23 else '安定下来')
        else:
            label = '回到待机'
        panel(canvas, cell, 110, '抱尾入睡与惊醒', label)
        if click - 320 <= ms < click + 410:
            # One primary-button release on the hair; the cursor leaves before the one-shot finishes.
            approach = max(0, min(1, (click - 65 - ms) / 255))
            departure = max(0, (ms - click - 85) / 325)
            x = 113 + 65 * (approach + departure)
            pointer(ImageDraw.Draw(canvas), x, 78, click-65 <= ms < click)

    film(directory / 'Miko-Sleep-Wake-128pt.mp4', 220, track.ends[-1], sleeping_and_waking)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    parser.add_argument('--click-frame', type=int, help='Zero-based cell to click during the third sleeping breath.')
    args = parser.parse_args()
    export(args.output, args.click_frame)
