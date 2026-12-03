"""Offline replays of the shipped HEIC frames, in 128-point sprite layers at manifest speed."""
import argparse
from bisect import bisect_right
from itertools import accumulate
import json
from pathlib import Path
import subprocess

from PIL import Image, ImageDraw
from pillow_heif import open_heif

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
    start = sleep['loopStartFrame']
    if not start <= click_frame < sleep['frames']:
        raise ValueError('Choose a frame inside the sleeping loop.')
    durations = sleep['frameDurationsMs']
    entrance = sum(durations[:start])
    breath = sum(durations[start:])
    # Mouse-up lands halfway through the requested cell, after two complete breaths.
    sleep_ms = entrance + 2 * breath + sum(durations[start:click_frame]) + durations[click_frame] // 2
    sleeping = run_clip(states, 'sleeping', sleep_ms)
    assert sleeping[-1][:2] == ('sleeping', click_frame)
    wake_ms = sum(states['startled']['frameDurationsMs'])
    wake = run_clip(states, 'startled', wake_ms)
    assert not states['startled']['loop'] and [i for _, i, _ in wake] == list(range(30))
    lead = 480
    click = lead + sleep_ms
    spans = run_clip(states, 'idle', lead) + sleeping + wake + run_clip(states, 'idle', 1500)
    return Track(spans), lead, click, click + wake_ms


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
    with subprocess.Popen(command, stdin=subprocess.PIPE) as encoder:
        for tick in range((duration * FPS + 999) // 1000):
            frame = base.copy()
            paint(frame, tick * 1000 / FPS)
            encoder.stdin.write(frame.tobytes())
        encoder.stdin.close()
        if encoder.wait():
            raise RuntimeError(f'Could not finish {destination.name}.')


def export(directory, click_frame=None):
    directory.mkdir(parents=True, exist_ok=True)
    manifest = json.loads((ROOT / 'Assets/miko-animations.json').read_text())
    states = manifest['states']
    sprites = read_cells(manifest)
    title, caption = font(12), font(10)

    def panel(canvas, cell, center, heading, status):
        sprite = sprites[cell]
        canvas.paste(sprite, ((center-SIDE//2)*SCALE, 27*SCALE), sprite)
        draw = ImageDraw.Draw(canvas)
        draw.text((center*SCALE, 9*SCALE), heading, font=title, fill='#f8edde', anchor='mt')
        draw.text((center*SCALE, 162*SCALE), status, font=caption, fill='#d0d3d1', anchor='mt')

    # The two activities start together only for this side-by-side comparison.
    pair_ms = 2 * sum(states['drinking']['frameDurationsMs'])
    sit = Track(run_clip(states, 'sitting', pair_ms))
    tea = Track(run_clip(states, 'drinking', pair_ms))

    def sitting_and_tea(canvas, ms):
        a, b = sit.at(ms), tea.at(ms)
        seated = a[1] >= states['sitting']['loopStartFrame']
        panel(canvas, a, 90, '坐下', '坐稳呼吸' if seated else '放松肩膀' if a[1] >= 9 else '屈膝坐下')
        i = b[1]
        panel(canvas, b, 262, '喝热饮', '手捧热杯' if i < 3 or i >= 26 else
              '抬杯' if i < 12 else '喝一口' if i < 18 else '慢慢放低')

    film(directory / 'Miko-Sitting-Tea-128pt.mp4', 352, pair_ms, sitting_and_tea)

    first = states['sleeping']['loopStartFrame']
    click_frame = (first + 29) // 2 if click_frame is None else click_frame
    track, lead, click, restored = sleep_track(states, click_frame)
    durations = states['sleeping']['frameDurationsMs']
    asleep = lead + sum(durations[:first])
    breath = sum(durations[first:])

    def sleeping_and_waking(canvas, ms):
        cell = track.at(ms)
        if ms < lead:
            label = '待机'
        elif ms < asleep:
            label = '坐下拢尾' if cell[1] < 10 else '靠上尾巴，闭眼'
        elif ms < click:
            label = f'熟睡 · 第 {int((ms-asleep)//breath)+1} 轮呼吸'
        elif ms < restored:
            label = '单击惊醒' if cell[1] < 6 else '松开尾巴' if cell[1] < 9 else '撑起身体' if cell[1] < 21 else '安定下来'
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
