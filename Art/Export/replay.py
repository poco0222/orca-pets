"""Render the two 128-pt offline previews using the application's C motion driver and shipped HEICs."""
import argparse
import base64
import ctypes as ct
from contextlib import contextmanager
import json
import math
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from pillow_heif import open_heif


ROOT = Path(__file__).resolve().parents[2]
SIDE, SCALE, FPS = 128, 2, 60
WIDTH, HEIGHT = 320, 202  # Logical desktop points, shown at Retina 2x.
SCREEN = 1440
GROUND = 168
DOUBLE = ct.c_double
INT = ct.c_int


class Walk(ct.Structure):
    _fields_ = [(key, DOUBLE) for key in ('x', 'phase', 'stride', 'turnTime')] + [('direction', INT), ('frame', INT)]


class Sway(ct.Structure):
    _fields_ = [('lean', DOUBLE), ('velocity', DOUBLE)]


def driver(directory):
    src = ROOT / 'Sources/MikoMotion'
    lib = Path(directory) / 'motion.so'
    subprocess.run(['cc', '-O2', '-dynamiclib' if sys.platform == 'darwin' else '-shared', '-fPIC',
                    '-I', str(src / 'include'), str(src / 'MikoMotion.c'), '-lm', '-o', str(lib)], check=True)
    api = ct.CDLL(str(lib))
    api.miko_walk_begin.argtypes = [DOUBLE, DOUBLE, DOUBLE, INT, DOUBLE, INT]
    api.miko_walk_begin.restype = Walk
    api.miko_walk_paint_offset.argtypes = [Walk, INT]
    api.miko_walk_paint_offset.restype = DOUBLE
    api.miko_walk_step.argtypes = [ct.POINTER(Walk), DOUBLE, DOUBLE, DOUBLE, DOUBLE, DOUBLE, INT, INT, DOUBLE]
    api.miko_walk_step.restype = None
    api.miko_sway_step.argtypes = [ct.POINTER(Sway), DOUBLE, INT, DOUBLE, DOUBLE]
    api.miko_sway_step.restype = None
    api.miko_sway_frame.argtypes = [Sway, INT, INT]
    api.miko_sway_frame.restype = INT
    return api


def font(size, mono=False):
    choices = (['/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf', '/System/Library/Fonts/Menlo.ttc']
               if mono else ['/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
                             '/System/Library/Fonts/PingFang.ttc'])
    for path in [*choices, '/System/Library/Fonts/STHeiti Light.ttc']:
        try:
            return ImageFont.truetype(path, size * SCALE)
        except OSError:
            continue
    return ImageFont.load_default()


@contextmanager
def frame_writer(command, size):
    if shutil.which('ffmpeg'):
        with subprocess.Popen(command, stdin=subprocess.PIPE) as encoder:
            try:
                yield lambda frame: encoder.stdin.write(frame.tobytes())
            finally:
                encoder.stdin.close()
            if encoder.wait():
                raise RuntimeError('FFmpeg could not encode the preview.')
        return
    import cv2
    video = cv2.VideoWriter(command[-1], cv2.VideoWriter_fourcc(*'avc1'), FPS, size)
    if not video.isOpened():
        raise RuntimeError('H.264 encoding requires FFmpeg or an OpenCV video backend.')
    try:
        yield lambda frame: video.write(cv2.cvtColor(np.asarray(frame), cv2.COLOR_RGB2BGR))
    finally:
        video.release()


def backplate(walk):
    w, h = WIDTH * SCALE, HEIGHT * SCALE
    img = Image.new('RGB', (w, h))
    d = ImageDraw.Draw(img)
    for y in range(h):
        r = y / h
        d.line((0, y, w, y), fill=(round(45-11*r), round(62-14*r), round(74-16*r)))
    # Stationary vertical marks make sub-step travel visible. The right rule is the screen edge.
    for x in range(0, WIDTH, 8):
        major = x % 32 == 0
        xp = x*SCALE
        d.line((xp, (GROUND-2)*SCALE, xp, (GROUND + (7 if major else 3))*SCALE),
               fill='#91a4a7' if major else '#647b80', width=1)
        if major:
            d.line((xp, 39*SCALE, xp, (GROUND-4)*SCALE), fill='#3b4e58', width=1)
    d.line((0, GROUND*SCALE, w, GROUND*SCALE), fill='#81979a', width=1)
    if walk:
        d.line((w-1, 30*SCALE, w-1, (GROUND+9)*SCALE), fill='#b7c6c4', width=2)
        d.text((w-9*SCALE, (GROUND+10)*SCALE), '屏幕边缘', font=font(9), fill='#bccac9', anchor='rt')
    return img


def pointer(draw, x, y, pressed):
    # The tip is the recorded pointer location. The small pip signals a held primary button.
    pts = [(0,0),(1,17),(5,13),(8,20),(11,18.8),(8,12),(14,12)]
    xy = [(round((x+a)*SCALE), round((y+b)*SCALE)) for a,b in pts]
    draw.polygon(xy, fill='#17242c')
    draw.line(xy+[xy[0]], fill='#ffffff', width=2, joint='curve')
    if pressed:
        draw.ellipse(((x+3)*SCALE,(y+6)*SCALE,(x+6)*SCALE,(y+9)*SCALE),fill='#ffd78f')


def drag_path(t):
    # Primary down at .30. Ease into a rightward pull, change direction without a dwell,
    # then stop at full leftward speed and hold through one damped return.
    def ramp(t, duration):
        u = min(1, max(0, t/duration))
        return duration*(u**3 - .5*u**4) + max(0, t-duration)
    u = min(max(t-.30, 0), 1.88)
    dx = 172*ramp(u, .16) - 349*ramp(u-.89, .24)
    lift = min(1, u/.65)
    lower = max(0, min(1, (u-1.03)/.85))
    dy = 26 * (lower**2*(3-2*lower) - lift**2*(3-2*lift))
    return dx, dy


def grid_offset(raw, frac):
    grid = np.frombuffer(base64.b64decode(raw), dtype="<i2").reshape(25,25,2)
    x,y = np.clip(frac,0,1)*24
    col,row = min(23,int(x)),min(23,int(y))
    u,v = x-col,y-row
    return ((1-v)*((1-u)*grid[row,col]+u*grid[row,col+1])+
            v*((1-u)*grid[row+1,col]+u*grid[row+1,col+1]))*SIDE/384


def render(api, output, walking):
    command = ['ffmpeg','-hide_banner','-loglevel','error','-y','-f','rawvideo','-pix_fmt','rgb24',
               '-s',f'{WIDTH*SCALE}x{HEIGHT*SCALE}','-r',str(FPS),'-i','pipe:0','-an','-c:v',
               'libx264','-preset','medium','-crf','15','-pix_fmt','yuv420p','-movflags','+faststart', str(output)]
    with frame_writer(command, (WIDTH*SCALE, HEIGHT*SCALE)) as write:
        return render_frames(api, walking, write)


def render_frames(api, walking, write):
    states = json.loads((ROOT/'Assets/miko-animations.json').read_text())['states']
    sheet_names = ['running-right','running-left','idle'] if walking else ['dragged','idle']
    sprites = {}
    for name in sheet_names:
        sheet = open_heif(ROOT/'Assets'/states[name]['sheet']).to_pillow()
        frames = []
        for k in range(30):
            x, y = 384*(k%6),384*(k//6)
            frames.append(sheet.crop((x,y,x+384,y+384)).resize((SIDE*SCALE,SIDE*SCALE),Image.Resampling.LANCZOS))
        sprites[name] = frames
    base = backplate(walking)
    text, numbers = font(13), font(9,True)
    cycle = states['running-right']['strollTurnStartFrame']
    turn_s = states['running-right']['frameDurationsMs'][cycle]/1000
    right = SCREEN - 16 - SIDE
    walk = api.miko_walk_begin(right-40.3,16,right,1,SIDE,cycle)
    drag = states['dragged']
    neutral, sway = drag['dragNeutralFrame'], Sway()
    grip = np.array([178,77])/384
    pickup = grid_offset(drag['dragPickupOffsets']['idle'][0],grip)
    offsets = [pickup + grid_offset(frame,grip+pickup/SIDE) for frame in drag['dragGripOffsets']]
    # Poll 120-Hz mouse events separately from the 17-ms screen-pose timer.
    prev_x = 0
    anchor_x = 0
    sign = 1
    next_tick = None
    next_event = 0
    active = False
    release = 4.12
    duration = 3.65 if walking else 4.95
    idle_durations = np.cumsum(states['idle']['frameDurationsMs']) / 1000
    trace = []
    for i in range(round(duration*FPS)):
        t=i/FPS
        img=base.copy()
        baseline_y = GROUND-363/3
        if walking:
            if i and i%2==0 and t <= 3.2:
                api.miko_walk_step(ct.byref(walk),1/30,26,16,right,SIDE,cycle,30-cycle,turn_s)
            name = 'running-right' if walk.direction==1 else 'running-left'
            idx=walk.frame
            label=('向右走' if walk.direction==1 else '向左走') if idx<cycle else '边缘转身'
            if t>=3.2:
                name='idle'; idx=int(np.searchsorted(idle_durations,t-3.2,side='right'));label='散步结束'
            x,y=walk.x-(SCREEN-WIDTH),baseline_y
            if name != 'idle': x += api.miko_walk_paint_offset(walk,cycle)
            status='26 pt/s' if name != 'idle' and idx < cycle else '0 pt/s'
            trace.append((t,x,name,idx))
        else:
            while min(next_event, next_tick if next_tick is not None else math.inf)<=t+1e-9:
                if next_tick is not None and next_tick < next_event-1e-9:
                    dx,_ = drag_path(max(0,next_event-1/120))
                    api.miko_sway_step(ct.byref(sway),dx-prev_x,sign,.017,SIDE)
                    prev_x=dx
                    next_tick=(next_tick+.017 if sway.lean or sway.velocity else None)
                else:
                    ev=next_event
                    dx,dy=drag_path(ev)
                    if not active and ev < release and math.hypot(dx,dy)>=4:
                        active=True;anchor_x=dx;prev_x=0;next_tick=ev+.017
                    if active and abs(dx-anchor_x)>=2:
                        sign=1 if dx>=anchor_x else -1;anchor_x=dx
                    if active and next_tick is None and dx!=prev_x:
                        next_tick=ev+.017
                    if ev>=release:
                        active=False;next_tick=None
                    next_event+=1/120
            dx,dy=drag_path(t)
            x,y=36+dx,baseline_y+dy
            cursor=(x+SIDE*grip[0],y+SIDE*grip[1])
            if active:
                name='dragged';idx=api.miko_sway_frame(sway,neutral,drag['frames'])
                x,y=np.array([x,y])-offsets[idx]
            else:
                name='idle';idx=int(np.searchsorted(idle_durations,max(0,t-release) if t>=release else t,side='right'))
                if t<release:
                    x,y=36,baseline_y
                else:
                    x,y=np.array([x,y])-pickup
            if t>=release:
                cursor=(cursor[0]+min(1,(t-release)/.34)*26,cursor[1]-min(1,(t-release)/.34)*14)
            label=('按下' if t<.38 else '向右拖' if t<1.32 else '反向拖' if t<2.18 else
                   '停住，仍按着' if t<release else '松手')
            if t<.30: label='抓取前'
            status='DOWN' if .3<=t<release else 'UP'
            trace.append((t,x,name,idx,tuple(cursor),sway.lean))
        sprite=sprites[name][idx]
        img.paste(sprite,(round(x*SCALE),round(y*SCALE)),sprite)
        d=ImageDraw.Draw(img)
        if not walking: pointer(d,*cursor,.3<=t<release)
        d.text((13*SCALE,9*SCALE),label,font=text,fill='#f3f4eb',anchor='lt')
        d.text(((WIDTH-12)*SCALE,13*SCALE),status+'    128 pt  /  1x',font=numbers,fill='#ccd8d6',anchor='rt')
        write(img)
    return trace


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('output',type=Path)
    args=parser.parse_args();args.output.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        api=driver(tmp)
        render(api,args.output/'Miko-Walk-128pt.mp4',True)
        render(api,args.output/'Miko-Drag-128pt.mp4',False)
