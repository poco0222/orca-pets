"""Replay the shipped standing sheets at manifest speed in a 128-point sprite layer."""
import argparse
from bisect import bisect_right
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from PIL import Image, ImageDraw
from pillow_heif import open_heif
from replay import font, pointer

ROOT = Path(__file__).resolve().parents[2]
SCALE, FPS, SIDE = 2, 60, 128
WIDTH, HEIGHT = 286, 204
LEFT, TOP = (WIDTH - SIDE) // 2, 37
SHOTS = [
    ('waving', '挥手', '单击', None),
    ('petted', '摸头', '头部悬停', 'two-loops'),
    ('stretching', '伸懒腰', '闲置触发', None),
    ('peeking', '托腮看你', '闲置触发', 6500),
    ('listening', '哼歌摇摆', '闲置触发', 7000),
    ('petted', '摸头 · 中途移出', '头部悬停', 731),
]


def run_clip(states, name, limit):
    anim = states[name]
    frame = elapsed = 0
    spans = []
    while elapsed < limit:
        dt = min(anim['frameDurationsMs'][frame], limit - elapsed)
        spans.append((name, frame, dt))
        elapsed += dt
        if elapsed == limit:
            break
        frame += 1
        if frame == anim['frames']:
            if not anim['loop']:
                break
            frame = anim.get('loopStartFrame', 0)
    return spans


def make_shot(states, name, cutoff):
    lead = 400
    anim = states[name]
    durations = anim['frameDurationsMs']
    if cutoff == 'two-loops':
        cutoff = sum(durations) + sum(durations[anim['loopStartFrame']:]) + 145
    hold = cutoff or sum(durations)
    main = run_clip(states, name, hold)
    seq = run_clip(states, 'idle', lead) + main
    if name in ('petted', 'peeking'):
        # SpriteAnimator ends the interaction at the event and unwinds the entrance only on return to idle.
        first = min(main[-1][1] - 1, anim['loopStartFrame'] - 1)
        for frame in range(first, 0, -1):
            dt = durations[frame] // 2 if name == 'petted' else durations[frame]
            seq.append((name, frame, dt))
    seq.extend(run_clip(states, 'idle', 570))
    return seq, lead, lead + hold


def cursor_at(name, t, start, stop):
    if name == 'waving':
        travel = min(1, max(0, (t - start - 110) / 190))
        return .51 + .64 * travel * travel * (3 - 2 * travel), .70, start - 100 <= t < start
    if name != 'petted':
        return None
    # Mouse enters from the sweatshirt, rests on the hair, then moves back onto the sweatshirt.
    points = [(0, .76), (start - 120, .76), (start, .519), (start + 135, .20),
              (stop - 115, .20), (stop - 1, .515), (stop, .551), (stop + 115, .76)]
    for (a, y0), (b, y1) in zip(points, points[1:]):
        if a <= t < b:
            y = y0 + (y1 - y0) * (t - a) / (b - a)
            x = .47 - .075 * min(1, max(0, (.515 - y) / .315))
            return x, y, False
    return .47, .76, False


def export(destination):
    states = json.loads((ROOT / 'Assets/miko-animations.json').read_text())['states']
    sprites = {}
    for name in {'idle', *(shot[0] for shot in SHOTS)}:
        anim = states[name]
        sheet = open_heif(ROOT / 'Assets' / anim['sheet']).to_pillow()
        for i in range(anim['frames']):
            x, y = i % anim['columns'] * 384, i // anim['columns'] * 384
            sprites[name, i] = sheet.crop((x, y, x + 384, y + 384)).resize(
                (SIDE * SCALE,) * 2, Image.Resampling.LANCZOS)

    # 2× pixels on the recording canvas correspond to one logical desktop point.
    base = Image.new('RGB', (WIDTH * SCALE, HEIGHT * SCALE))
    g = ImageDraw.Draw(base)
    for y in range(base.height):
        f = y / base.height
        g.line((0, y, base.width, y), fill=(round(43 - f*9), round(48 - f*8), round(55 - f*7)))
    title, caption, unit = font(16), font(11), font(10, mono=True)
    destination.parent.mkdir(parents=True, exist_ok=True)
    chapters = [';FFMETADATA1']
    offset = 0
    with TemporaryDirectory() as scratch:
        movie = Path(scratch) / 'video.mp4'
        args = ['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-r', str(FPS),
                '-s', f'{base.width}x{base.height}', '-i', '-', '-an', '-c:v', 'libx264', '-preset', 'fast',
                '-crf', '15', '-pix_fmt', 'yuv420p', str(movie)]
        with subprocess.Popen(args, stdin=subprocess.PIPE) as encoder:
            for name, label, trigger, cutoff in SHOTS:
                seq, start, stop = make_shot(states, name, cutoff)
                ends = []
                total = 0
                for _, _, duration in seq:
                    total += duration
                    ends.append(total)
                count = (total * FPS + 999) // 1000
                chapters.extend(('[CHAPTER]', f'TIMEBASE=1/{FPS}', f'START={offset}', f'END={offset+count}', f'title={label}'))
                offset += count
                panel = base.copy()
                d = ImageDraw.Draw(panel)
                d.text((16*SCALE, 10*SCALE), label, font=title, fill='#f1eae0')
                d.text(((WIDTH-16)*SCALE, 15*SCALE), '128 pt', font=unit, fill='#c0c9cc', anchor='rt')
                for tick in range(count):
                    t = tick * 1000 / FPS
                    state, index, _ = seq[bisect_right(ends, t)]
                    canvas = panel.copy()
                    sprite = sprites[state, index]
                    canvas.paste(sprite, (LEFT*SCALE, TOP*SCALE), sprite)
                    draw = ImageDraw.Draw(canvas)
                    pos = cursor_at(name, t, start, stop)
                    if pos:
                        x, y, pressed = pos
                        pointer(draw, LEFT + SIDE*x, TOP + SIDE*y, pressed)
                    status = trigger
                    if t < start:
                        status = '待机'
                    elif t >= stop:
                        status = '光标已移到卫衣' if name == 'petted' else '回到待机'
                    draw.text((WIDTH*SCALE/2, 179*SCALE), status, font=caption, fill='#d3d4cf', anchor='mt')
                    encoder.stdin.write(canvas.tobytes())
            encoder.stdin.close()
            if encoder.wait():
                raise RuntimeError('FFmpeg could not encode the preview.')
        meta = Path(scratch) / 'chapters.txt'
        meta.write_text('\n'.join(chapters) + '\n')
        subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', str(movie), '-i', str(meta), '-map', '0:v',
                        '-map_metadata', '1', '-map_chapters', '1', '-c', 'copy', '-movflags', '+faststart',
                        str(destination)], check=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    export(parser.parse_args().output)
