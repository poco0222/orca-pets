"""Offline Miko animation review. Frame indices are zero-based; run with the art venv."""
import argparse
import base64
from collections import Counter, defaultdict
import hashlib
import io
import json
import math
from pathlib import Path
import re
import subprocess

import numpy as np
from PIL import Image, ImageDraw
from pillow_heif import open_heif

CELL = 384
LANCZOS = Image.Resampling.LANCZOS
EDGE_PEEKS = {'edge-peek-left', 'edge-peek-right'}
SEAMS = [
    ('notice', 7, 'running', 24, True), ('landing', 0, 'dragged', 14, True),
    ('landing', 12, 'dragged', 14, True),
    *((state, frame, 'idle', 0, True) for state, frames in [
        ('notice', [0]), ('jumping', [0, 29]), ('landing', [11, 29]), ('cheer-jump', [0, 29]),
        ('waving', [0, 29]), ('petted', [0]), ('stretching', [0, 29]), ('peeking', [0]),
        ('tail-grooming', [0]), ('sneak-snack', [0, 35]), ('sleeping', [0, 30, 41]), ('startled', [29]),
        ('sitting', [0]), ('drinking', [0]), ('drowsy-sit', [0]), ('pouting', [0]),
    ] for frame in frames),
    *(('startled', 0, 'sleeping', i, False) for i in range(21, 30)),
]
PROPS = {'review': ['proof'], 'rain-shelter': ['lotus-parasol', 'thundercloud']}
CLOSEUPS = ['notice', 'running', 'review', 'rain-shelter', 'work-intense', 'cheer-jump']
# Choose a readable action pose, before exit slices or the return to idle.
POSE = {'idle': 0, 'review': 29, 'rain-shelter': 29, 'notice': 7, 'running': 12,
        'dragged': 14, 'cheer-jump': 12, 'landing': 5, 'sneak-snack': 20, 'sleeping': 25}


def sheet_frames(root, name, state):
    if not re.fullmatch(r'[\w-]+', name):
        raise ValueError(f'Unsafe state name: {name!r}')
    path = (root / state['sheet']).resolve()
    if root.resolve() not in path.parents:
        raise ValueError(f'Sheet outside asset directory: {path}')
    sheet = open_heif(path).to_pillow() if path.suffix.lower() in ('.heic', '.heif') else Image.open(path)
    sheet = sheet.convert('RGBA')
    cols, rows, n = (state[k] for k in ('columns', 'rows', 'frames'))
    if (sheet.size != (CELL * cols, CELL * rows) or not 0 < n <= rows * cols
            or len(state['frameDurationsMs']) != n or not all(d > 0 for d in state['frameDurationsMs'])):
        raise ValueError(f'{name}: sheet dimensions, grid or durations do not match the manifest')
    cells = []
    for i in range(n):
        x, y = i % cols * CELL, i // cols * CELL
        cells.append(sheet.crop((x, y, x + CELL, y + CELL)))
    return sheet, cells


def pixel_diff(a, b):
    diff = np.abs(np.asarray(a).astype(np.int16) - np.asarray(b))
    return {'mad': float(diff.mean()), 'pixels': int(diff.any(axis=2).sum()),
            'alphaPixels': int(np.count_nonzero(diff[:, :, 3])), 'max': int(diff.max())}


def loop_routes(state):
    """Return clip boundaries and actual wrap targets, including alternate blink routes."""
    start = state.get('loopStartFrame', 0)
    blink = state.get('idleBlinkStartFrame')
    slices = state.get('slices', {})
    primary = min([state['frames'], *(s['startFrame'] for s in slices.values()
                                      if s['startFrame'] > (blink or start))])
    end = state.get('workEntryStartFrame', state.get('strollTurnStartFrame', primary))
    if blink is None:
        yield '主循环', start, end, start
    else:
        yield '呼吸', 0, blink, 0
        yield '单眨', blink, end, 0
    for label, part in slices.items():
        if blink is not None or label == 'yawn':
            yield label, part['startFrame'], part['startFrame'] + part['frames'], 0


def state_metrics(name, state, cells):
    edges, bottom, repeats, adjacent = [], [], [], []
    cuts = {p['startFrame'] for p in state.get('slices', {}).values()}
    cuts.update(state.get(k) for k in ('workEntryStartFrame', 'strollTurnStartFrame'))
    for i, cell in enumerate(cells):
        mask = np.asarray(cell.getchannel('A')) >= 128
        ys = np.flatnonzero(mask.any(axis=1))
        bottom.append(int(ys[-1]) if ys.size else None)
        sides = dict(zip(('left', 'right', 'top', 'bottom'),
                         (int(edge.sum()) for edge in (mask[:, 0], mask[:, -1], mask[0], mask[-1]))))
        if any(sides.values()):
            edges.append({'frame': i, **sides})
        if i:
            mad = pixel_diff(cells[i-1], cell)['mad']
            adjacent.append(mad)
            if mad == 0:
                context = '相同相邻帧'
                if i in cuts:
                    context = '切片边界'
                elif i == len(cells) - 1:
                    context = '末格停顿'
                elif name in EDGE_PEEKS:
                    context = '贴边动作'
                elif i >= state.get('idleBlinkStartFrame', len(cells)):
                    context = '眨眼或耳动切片'
                repeats.append({'frame': i, 'context': context})
    loops = []
    if state['loop']:
        for label, start, stop, target in loop_routes(state):
            if not 0 <= start < stop <= len(cells):
                raise ValueError(f'{name}: invalid {label} frame range [{start}, {stop})')
            inside = adjacent[start:stop-1]
            blink = state.get('idleBlinkStartFrame')
            if blink is not None and start >= blink:
                # Each blink plays after the same breath, then returns to frame zero.
                inside = adjacent[:blink-1] + [pixel_diff(cells[blink-1], cells[start])['mad']] + inside
            median, p95 = np.percentile(inside, [50, 95]).tolist() if inside else (None, None)
            seam = pixel_diff(cells[stop-1], cells[target])['mad']
            loops.append(dict(label=label, start=start, end=stop-1, target=target, median=median,
                              p95=p95, seam=seam, suspect=p95 is not None and seam > p95))
    return dict(frames=len(cells), edges=edges, edgeExempt=name in EDGE_PEEKS, bottomY=bottom,
                headHitRegion=state.get('headHitRegion'), repeats=repeats, loops=loops,
                drivenByDrag='dragNeutralFrame' in state)


def load_pack(root, wanted, out, folder):
    manifest = json.loads((root / 'miko-animations.json').read_text())
    if (manifest['frameWidth'], manifest['frameHeight']) != (CELL, CELL):
        raise ValueError(f'{root}: expected 384 × 384 cells')
    states = manifest['states']
    names = list(states) if wanted is None else wanted
    metrics, samples, poses, player = {}, {}, {}, {}
    pairs = [p for p in SEAMS if p[0] in states and p[2] in states and (p[0] in names or p[2] in names)]
    needed = defaultdict(set)
    for a, i, b, j, _ in pairs:
        needed[a].add(i)
        needed[b].add(j)
    (out / folder).mkdir(parents=True, exist_ok=True)
    for name in dict.fromkeys([*names, *needed]):
        if name not in states:
            continue
        state = states[name]
        if name not in names and not (root / state['sheet']).is_file():
            continue  # Partial candidate exports may omit an unselected reference sheet.
        sheet, cells = sheet_frames(root, name, state)
        for i in needed[name]:
            if i < len(cells):
                samples[name, i] = cells[i]
        if name not in names:
            continue
        path = Path(folder) / (name + '.png')
        sheet.save(out / path, compress_level=3)
        metrics[name] = state_metrics(name, state, cells)
        index = min(POSE.get(name, len(cells) // 2), len(cells)-1)
        poses[name] = (index, cells[index])
        player[name] = dict(sheet=path.as_posix(), columns=state['columns'], durations=state['frameDurationsMs'],
                            region=state.get('headHitRegion'))
    seams = {}
    for a, i, b, j, exact in pairs:
        key = f'{a}[{i}] → {b}[{j}]'
        seam = seams[key] = {'exact': exact, 'passed': None}
        if (a, i) in samples and (b, j) in samples:
            x, y = samples[a, i], samples[b, j]
            seam['384'] = pixel_diff(x, y)
            seam['128'] = pixel_diff(x.resize((128, 128), LANCZOS), y.resize((128, 128), LANCZOS))
            if exact:
                seam['passed'] = seam['384']['pixels'] == 0
        else:
            seam['unavailable'] = '参照帧或图集缺失'
    return {'assets': str(root), 'declaredStates': list(states), 'states': metrics, 'seams': seams}, poses, player


def density(item, texture):
    triangles = np.array(item['triangles']).reshape(-1, 3)
    def area(vertices):
        a, b, c = np.moveaxis(vertices[triangles], 1, 0)
        u, v = b-a, c-a
        return np.abs(u[:, 0]*v[:, 1] - u[:, 1]*v[:, 0]).sum()
    uv = np.array(item['uv']).reshape(-1, 2) * [texture.shape[1], texture.shape[0]]
    world = area(np.array(item['xy']).reshape(-1, 2))
    return math.sqrt(area(uv) / world) if world else None


def measure_props(project, path, manifest, name):
    from export import CELL, SCALE, draw_mesh
    pose = json.loads(subprocess.check_output(['node', str(Path(__file__).with_name('poses.mjs')),
                                              str(path), str(manifest), name]))[name][29]
    images = {p['image'] for p in pose}
    textures = {img['id']: np.array(Image.open(io.BytesIO(base64.b64decode(img['src'].split(',', 1)[1]))).convert('RGBa'))
                for img in project['images'] if img['id'] in images}
    slots = PROPS[name]
    def mask(exclude):
        canvas = Image.new('RGBA', (CELL*SCALE, CELL*SCALE))
        for part in pose:
            if part['slot'] not in exclude:
                draw_mesh(canvas, part, textures[part['image']], (project['originX'], project['originY']))
        cell = canvas.resize((CELL, CELL), LANCZOS)
        return np.asarray(cell.resize((128, 128), LANCZOS).getchannel('A')) >= 128
    full = mask([])
    groups = [[s] for s in slots] + ([slots] if len(slots) > 1 else [])
    gains = {'+'.join(group): int((full & ~mask(group)).sum()) for group in groups}
    densities = {p['slot']: density(p, textures[p['image']]) for p in pose if p['slot'] in ['head', 'seated-hoodie', *slots]}
    return dict(frame=29, project=path.name, addedPixels=gains, texelsPerPixel=densities,
                missingSlots=sorted(set(slots) - {p['slot'] for p in pose}))


def inspect_art(art, manifest, names):
    projects, props, shared = {}, {}, defaultdict(dict)
    cohorts = defaultdict(set)
    for path in sorted(art.glob('*.obone')):
        project = json.loads(path.read_text())
        sk = project['skeleton']
        layered = {'earL', 'earR'} <= {slot['id'] for slot in sk['slots']}
        prefix = 'master-v2/' if layered else ''
        if layered and any(img['id'] == 'body-torso' for img in project['images']):
            prefix = 'master-v3-3q/'
        cohorts[prefix].add(path.name)
        curves = Counter(dict.fromkeys(('linear', 'stepped', 'bezier', 'easing'), 0))
        easings = Counter()
        for clip in project['animations']:
            for timeline in clip['timelines']:
                for key in timeline['keys']:
                    curve = key.get('curve', 'linear')
                    kind = 'bezier' if isinstance(curve, list) else curve
                    if kind in ('linear', 'stepped', 'bezier'):
                        curves[kind] += 1
                    else:
                        curves['easing'] += 1
                        easings[kind] += 1
            if clip['id'] in PROPS and clip['id'] in names:
                props[clip['id']] = measure_props(project, path, manifest, clip['id'])
        for img in project['images']:
            shared[prefix + img['id']][path.name] = hashlib.sha256(base64.b64decode(img['src'].split(',', 1)[1])).hexdigest()
        projects[path.name] = dict(bytes=path.stat().st_size, textures=len(project['images']),
                                   origin=[project['originX'], project['originY']], curves=dict(curves), easings=dict(easings),
                                   constraints={k: len(sk.get(k, [])) for k in ('ik', 'transform', 'path', 'physics')})
    if not projects:
        raise ValueError(f'No .obone projects in {art}')
    required = {'': ['head', 'body', 'skirt', 'legL', 'legR', 'armL', 'armR', 'tail'],
                'master-v2/': ['head-base', 'ear-L', 'ear-R', 'twintail-L', 'twintail-R', 'ribbon-L',
                               'expr-neutral', 'torso-with-neck', 'skirt', 'leg-L', 'leg-R',
                               'arm-L-down', 'arm-R-down', 'tail'],
                'master-v3-3q/': ['head-base', 'ear-L', 'ear-R', 'twintail-L', 'twintail-R', 'ribbon-L',
                                  'body-torso', 'skirt', 'leg-L', 'leg-R', 'arm-rest-L', 'arm-rest-R', 'tail']}
    core = {prefix + name: members for prefix, members in cohorts.items() for name in required[prefix]}
    hashes = {k: v for k, v in shared.items() if len(v) > 1 or k in core}
    return dict(projects=projects, sharedTextureSHA256=hashes,
                mismatched=[k for k,v in hashes.items() if len(set(v.values())) > 1],
                missingCore={k: sorted(members-shared[k].keys()) for k, members in core.items()
                             if shared[k].keys()!=members},
                props=props, missingProps=sorted((set(names) & PROPS.keys()) - props.keys()))

def compare_packs(out, new, old, new_player, old_player):
    rows = {}
    for name, cur in new['states'].items():
        if name not in old_player:
            rows[name] = {'added': True}
            continue
        before = old['states'][name]
        a, b = new_player[name], old_player[name]
        counts, mads = [], []
        with Image.open(out/a['sheet']) as ca, Image.open(out/b['sheet']) as cb:
            for i in range(min(cur['frames'], before['frames'])):
                cells = []
                for sheet, data in ((ca, a), (cb, b)):
                    x, y = i % data['columns'] * CELL, i // data['columns'] * CELL
                    cells.append(sheet.crop((x, y, x+CELL, y+CELL)))
                d = pixel_diff(*cells)
                counts.append(d['pixels'])
                mads.append(d['mad'])
        rows[name] = dict(framesDelta=cur['frames']-before['frames'], changedFrames=sum(bool(n) for n in counts),
                          changedPixels=sum(counts), maxFrameMAD=max(mads), timingChanged=a['durations']!=b['durations'],
                          edgeFramesDelta=len(cur['edges'])-len(before['edges']), edgesChanged=cur['edges']!=before['edges'],
                          bottomChanged=cur['bottomY']!=before['bottomY'], headChanged=cur['headHitRegion']!=before['headHitRegion'],
                          loopsChanged=cur['loops']!=before['loops'])
    delta = {key: {size: v[size]['mad']-old['seams'][key][size]['mad'] for size in ('384','128')}
             for key, v in new['seams'].items() if '384' in v and '384' in old['seams'].get(key, {})}
    return dict(states=rows, seamMadDelta=delta,
                removedStates=sorted(set(old['declaredStates'])-set(new['declaredStates'])))


def cards(out, names, selected, packs, metrics):
    def draw_card(path, keys, sizes, bg, fg, columns, silhouette=False):
        pad = 12
        group = sum(sizes) + pad*(len(sizes)-1)
        w = (group+pad)*len(packs) + pad
        h = max(sizes) + 54
        card = Image.new('RGB', (min(columns,len(keys))*w, math.ceil(len(keys)/columns)*h), bg)
        pen = ImageDraw.Draw(card)
        for k, name in enumerate(keys):
            x, y = k % columns*w+pad, k//columns*h+6
            pen.text((x, y), f'{k+1:02}' if silhouette else name, fill=fg)
            for label, poses in packs:
                if name not in poses:
                    pen.text((x, y+22), f'{label} unavailable', fill=fg)
                else:
                    idx, im = poses[name]
                    if not silhouette:
                        pen.text((x,y+17), f'{label} [{idx}]   ' + ' / '.join(map(str,sizes)), fill=fg)
                    for size in sizes:
                        thumb = im.resize((size,size), LANCZOS)
                        if silhouette:
                            thumb = thumb.getchannel('A').point(lambda v: 0 if v>=128 else 255).convert('RGB')
                            card.paste(thumb,(x,y+30))
                        else:
                            card.paste(thumb,(x,y+32+max(sizes)-size),thumb)
                        x += size+pad
                    continue
                x += group+pad
        card.save(out/path)
    clipped = [k for k, v in metrics.items() if v['edges'] and not v['edgeExempt']]
    close = names if selected else list(dict.fromkeys([*clipped, *(n for n in CLOSEUPS if n in names)])) or names[:6]
    for suffix, bg, fg in [('dark','#262A30','#E6E8EC'),('light','#E6E8EC','#262A30')]:
        draw_card(f'contact_96_128_{suffix}.png', names,[96,128],bg,fg, max(1,4//len(packs)))
        draw_card(f'closeup_384_{suffix}.png', close,[384],bg,fg, max(1,3//len(packs)))
    draw_card('silhouette_128.png',names,[128],'white','black',max(1,6//len(packs)),True)


def findings(report):
    blockers, observations = [], []
    for key, seam in report['seams'].items():
        if seam['passed'] is False:
            blockers.append(f"{key} 等姿接缝有 {seam['384']['pixels']:,} 个差异像素，要求为零。")
        elif seam['exact'] and 'unavailable' in seam:
            blockers.append(f"{key} 等姿接缝未测：{seam['unavailable']}。")
    for n, s in report['states'].items():
        if s['edges'] and not s['edgeExempt']:
            blockers.append(f"{n} 非预期触边，涉及 {len(s['edges'])} 帧（逐帧计数见下表）。")
        for loop in s['loops']:
            if loop['suspect'] and not s['drivenByDrag']:
                observations.append(f"{n}[{loop['end']}] → [{loop['target']}] 的 RGBA MAD 超过片内 P95。")
    if 'art' in report:
        art = report['art']
        proof = art['props'].get('review',{}).get('addedPixels',{}).get('proof')
        if proof is not None and proof < 220:
            blockers.append(f'review[29] 的 proof 仅向外增加 {proof} px，目标为至少 220 px。')
        if art['mismatched'] or art['missingCore']:
            observations.append('跨工程贴图存在内容或覆盖范围差异，详见工程表。')
        if art['missingProps']:
            observations.append('未找到道具对应动画工程：' + ', '.join(art['missingProps']))
        for n,p in art['props'].items():
            if p['missingSlots']:
                blockers.append(f"{n}[29] 未绘制槽位 {', '.join(p['missingSlots'])}。")
            density = p['texelsPerPixel']
            for slot in PROPS[n]:
                if density.get('head') and density.get(slot) and density[slot] > 2*density['head']:
                    observations.append(f"{n}[29] 的 {slot} 采样密度为同帧 head 的 {density[slot]/density['head']:.2f} 倍。")
    return {'measuredChecks':'BLOCKED' if blockers else 'PASS', 'blockers':blockers, 'observations':observations}


def markdown(report):
    states = report['states']
    f = report['findings']
    lines = ['# Miko 动画审片', '', f"候选 `{report['assets']}` · {len(states)} 态 · "
             f"{sum(s['frames'] for s in states.values())} 帧 · 自动卡点 **{f['measuredChecks']}**",
             '', '[离线播放](review.html) · [深底缩略图](contact_96_128_dark.png) · [浅底缩略图](contact_96_128_light.png) · '
             '[原尺寸深底](closeup_384_dark.png) · [原尺寸浅底](closeup_384_light.png) · [剪影盲辨](silhouette_128.png)',
             '', '## 阻断项', '', *['- '+s for s in f['blockers'] or ['无量化阻断。']],
             '', '## 观察项', '', *['- '+s for s in f['observations'] or ['无。']],
             '', '## 脚底基线、命中区与重复帧', '',
             '帧号从 0 起算。底部取 Alpha ≥ 128 的最低可见像素 y（含道具），站姿参考 y=361–362。'
             '剪影编号按本表顺序。重复帧列为与前一格完全相同的帧号。', '',
             '|剪影|状态|帧|首帧底部 y|全片底部 y|headHitRegion 中心 / maxY|重复帧|',
             '|---:|---|---:|---:|---|---|---|']
    for i,(n,s) in enumerate(states.items(),1):
        r = s['headHitRegion']
        region = f"{r['centerX']:.3f}, {r['centerY']:.3f} / {r['maxY']:.3f}" if r else '运行时默认'
        ys = [y for y in s['bottomY'] if y is not None]
        span = f'{min(ys)}–{max(ys)}' if ys else '空'
        groups = defaultdict(list)
        for rep in s['repeats']:
            groups[rep['context']].append(str(rep['frame']))
        note = '；'.join(f"{k} {','.join(v)}" for k,v in groups.items()) or '—'
        lines.append(f"|{i}|{n}|{s['frames']}|{s['bottomY'][0]}|{span}|{region}|{note}|")
    lines += ['', '## 触边像素', '', 'Alpha ≥ 128。四边各自计数，角点可同时计入两边。未列状态的触边帧数为零。', '',
              '|状态|帧|左|右|上|下|判定|','|---|---:|---:|---:|---:|---:|---|']
    for n,s in states.items():
        for e in s['edges']:
            lines.append(f"|{n}|{e['frame']}|{e['left']}|{e['right']}|{e['top']}|{e['bottom']}|"
                         + ('有意贴边|' if s['edgeExempt'] else '阻断|'))
    lines += ['', '## 跨状态接缝', '', '使用解码后的直通 RGBA，MAD 是每通道平均绝对差（0–255）。128 pt 使用 Lanczos 缩放。', '',
              '等姿接缝按 384 px 原帧的差异像素数为零判定。连续过渡只记录差值，未判定时 passed 为 null。', '',
              '|播放边界|exact|passed|384 MAD|384 差异像素|128 MAD|128 差异像素|','|---|---|---|---:|---:|---:|---:|']
    for key,v in report['seams'].items():
        row = f"|{key}|{json.dumps(v['exact'])}|{json.dumps(v['passed'])}|"
        if '384' in v:
            lines.append(row + f"{v['384']['mad']:.5f}|{v['384']['pixels']}|{v['128']['mad']:.5f}|{v['128']['pixels']}|")
        else:
            lines.append(row + f"{v['unavailable']}|—|—|—|")
    lines += ['', '## 循环接缝', '', '按同一状态、同一播放路径内部相邻帧的 384 px RGBA MAD 计算分位数。'
              'idle 各眨眼分支包含共用的 0–26 呼吸前段。'
              '转身、入座与退出尾片单独存放，不接回常规循环。dragged 由拖拽驱动，其片尾对片首仅供诊断。', '',
              '|状态 / 片段|帧段|接回帧|中位|P95|接缝 MAD|观察|','|---|---|---:|---:|---:|---:|---|']
    for n,s in states.items():
        for d in s['loops']:
            fmt = lambda v: '—' if v is None else f'{v:.5f}'
            lines.append(f"|{n} / {d['label']}|{d['start']}–{d['end']}|{d['target']}|{fmt(d['median'])}|"
                         f"{fmt(d['p95'])}|{fmt(d['seam'])}|{'超过 P95' if d['suspect'] else '—'}|")
    if 'art' in report:
        a = report['art']
        lines += ['', '## OpenBone 工程', '', '|工程|MiB|贴图|原点|约束 IK / transform / path / physics|关键帧曲线|',
                  '|---|---:|---:|---|---|---|']
        for n,p in a['projects'].items():
            counts = ' / '.join(str(v) for v in p['constraints'].values())
            curves = ', '.join(f'{k}: {v}' for k,v in p['curves'].items())
            lines.append(f"|{n}|{p['bytes']/2**20:.2f}|{p['textures']}|{p['origin']}|{counts}|{curves}|")
        lines += ['', f"按嵌入贴图原始字节核验 {len(a['sharedTextureSHA256'])} 组同名母件。"
                  f"哈希不一致：{', '.join(a['mismatched']) or '无'}。核心母件缺失：{a['missingCore'] or '无'}。",
                  '', '### 道具剪影与密度', '', '同帧依次移除所列槽位。向外增量为 128 pt 轮廓中移除后消失的像素（Alpha ≥ 128）。'
                  '线性密度按网格三角形 UV 贴图面积与 384 px 姿势投影面积之比开平方，单位为 texel/px。','']
        for n,p in a['props'].items():
            gains = '、'.join(f'{k} +{v} px' for k,v in p['addedPixels'].items())
            ratios = '、'.join(f'{k} {v:.2f}×' if v is not None else f'{k} 无面积' for k,v in p['texelsPerPixel'].items())
            lines.append(f"- {n}[29]　{gains}。{ratios}。")
    if 'comparison' in report:
        lines += ['', '## Baseline → Candidate', '', f"基线 `{report['baseline']['assets']}`。同帧号比较共同帧，另列帧数增减。", '',
                  '|状态|帧数 Δ|变化帧|变化像素累计|触边帧 Δ|变动指标|','|---|---:|---:|---:|---:|---|']
        for n,d in report['comparison']['states'].items():
            if d.get('added'):
                lines.append(f'|{n}|新增|—|—|—|无基线|')
            else:
                changed = '、'.join(k for k in ('timing','edges','bottom','head','loops') if d[k+'Changed'])
                lines.append(f"|{n}|{d['framesDelta']:+d}|{d['changedFrames']}|{d['changedPixels']}|"
                             f"{d['edgeFramesDelta']:+d}|{changed or '—'}|")
        for key,d in report['comparison']['seamMadDelta'].items():
            lines.append(f"\n{key}　接缝 MAD Δ（384 / 128）为 {d['384']:+.5f} / {d['128']:+.5f}。")
        if report['comparison']['removedStates']:
            lines.append('\n候选清单移除的状态：'+', '.join(report['comparison']['removedStates']))
    return '\n'.join(lines)+'\n'

PAGE = """<!doctype html>
<html lang="zh-Hans"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Miko 动画审片</title>
<style>
*{box-sizing:border-box}
body{margin:0;background:#f7f6f2;color:#252b29;font:16px/1.5 -apple-system,BlinkMacSystemFont,sans-serif}
main{max-width:1120px;margin:0 auto;padding:32px clamp(14px,4vw,48px)}
header,.controls,.transport{display:flex;align-items:center;gap:10px 16px;flex-wrap:wrap}
header{justify-content:space-between;margin-bottom:20px} h1{font-size:24px;margin:0}
a{color:#286353}button,select{font:inherit;color:inherit;background:white;border:1px solid #b6bdb9;border-radius:6px;padding:5px 9px}
button{cursor:pointer}button:focus-visible,select:focus-visible{outline:3px solid #248778}
button[aria-current=true],#play{background:#285e51;color:white} label{white-space:nowrap}
details{margin:12px 0}summary{cursor:pointer}#grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(130px,1fr));gap:5px;margin:8px 0}
#stage{--ink:#e6e8ec;display:flex;flex-wrap:wrap;justify-content:space-evenly;align-items:center;gap:16px;
min-height:360px;background:#262a30;color:var(--ink);border-radius:10px;padding:22px 8px;margin:14px 0}
#stage.light{--ink:#262a30;background:#e6e8ec}
#stage.checker{--ink:#262a30;background:repeating-conic-gradient(#c7cac9 0 25%,#e6e8ec 0 50%) 0 0/24px 24px}
figure{display:grid;justify-items:center;gap:6px;margin:0}figcaption{font-weight:600}canvas{display:block;max-width:100%;height:auto}
output{font:14px ui-monospace,monospace}.transport{justify-content:center}#error{color:#983921}
</style>
<main><header><h1>Miko 动画审片</h1><a href="report.md">量化报告</a></header>
<div class="controls">
<label>状态 <select id="state"></select></label>
<label>尺寸 <select id="size"><option>96</option><option selected>128</option><option>192</option><option>256</option></select> pt</label>
<label>底色 <select id="bg"><option value="dark">深底</option><option value="light">浅底</option><option value="checker">棋盘格</option></select></label>
<label><input type="checkbox" id="sil"> 纯剪影</label><label><input type="checkbox" id="hit"> 头部命中区</label>
</div><details><summary>状态网格</summary><div id="grid"></div></details>
<div id="stage"></div><div id="error" role="alert"></div>
<div class="transport"><button id="prev" aria-label="上一帧">←</button><button id="play">暂停</button>
<button id="next" aria-label="下一帧">→</button>
<label>速度 <select id="speed"><option value="1">1×</option><option value="0.25">0.25×</option></select></label>
</div><p>按图集顺序审片，含独立入口和尾切片。左右键逐帧查看，帧号从 0 开始。</p></main>
<script id="data" type="application/json">__PACKS__</script>
<script>
'use strict';
const packs = JSON.parse(document.getElementById('data').textContent);
const el = id => document.getElementById(id);
const names = Object.keys(packs.Candidate);
let panels = [], position = 0, started = 0, length = 1, playing = true, rate = 1, token = 0, raf;
function time(now){return (position + (playing ? (now-started)*rate : 0)) % length}
function locate(p, t){
  const i = p.ends.findIndex(end => t < end);
  return i < 0 ? p.ends.length-1 : i;
}
function fallbackRegion(name){
  const chin = ['running','work-intense','waiting','review','failed','rain-shelter'].includes(name) ? .625 :
    ['sleeping','startled'].includes(name) ? .59 : ['sitting','drinking','drowsy-sit'].includes(name) ? .565 : .52;
  return {centerX:.48,centerY:chin-.22,radiusX:.28,radiusY:.23,maxY:chin,earMinX:.24,earMaxX:.65,earMaxY:chin-.24};
}
function overlay(c, r){
  c.save(); c.scale(384,384);
  c.beginPath(); c.rect(0,0,1,r.maxY); c.clip();
  c.fillStyle='rgba(242,92,35,.36)'; c.strokeStyle='#94381e'; c.lineWidth=.006;
  c.beginPath(); c.ellipse(r.centerX,r.centerY,r.radiusX,r.radiusY,0,0,2*Math.PI);
  if(r.earMinX != null){c.rect(r.earMinX,0,r.earMaxX-r.earMinX,r.earMaxY)}
  c.fill(); c.stroke(); c.restore();
}
function paint(now, force=false){
  const name=el('state').value, t=time(now);
  for(const p of panels){
    const i=locate(p,t);
    if(!force && p.frame===i)continue;
    p.frame=i;
    const c=p.canvas.getContext('2d'), data=p.data;
    c.clearRect(0,0,384,384);
    c.drawImage(p.img,(i%data.columns)*384,Math.floor(i/data.columns)*384,384,384,0,0,384,384);
    if(el('sil').checked){
      c.globalCompositeOperation='source-in';c.fillStyle=el('bg').value==='dark'?'white':'black';
      c.fillRect(0,0,384,384);c.globalCompositeOperation='source-over';
    }
    if(el('hit').checked)overlay(c,data.region || fallbackRegion(name));
    p.canvas.style.width=el('size').value+'px';
    p.info.textContent='['+i+'/'+(data.durations.length-1)+']  '+data.durations[i]+' ms';
  }
}
function tick(now){paint(now);if(playing && panels.length)raf=requestAnimationFrame(tick)}
function setPlaying(value){
  const now=performance.now();
  position=time(now);started=now;playing=value;
  el('play').textContent=playing?'暂停':'播放';
  cancelAnimationFrame(raf);if(playing && panels.length)raf=requestAnimationFrame(tick);
}
async function select(name){
  const current=++token;
  cancelAnimationFrame(raf);panels=[];el('state').value=name;el('stage').replaceChildren();el('error').textContent='';
  for(const b of el('grid').children)b.setAttribute('aria-current',String(b.textContent===name));
  try{
    const loaded=await Promise.all(Object.entries(packs).map(async ([label,states])=>{
      const data=states[name], fig=document.createElement('figure'), title=document.createElement('figcaption');
      title.textContent=label;fig.append(title);el('stage').append(fig);
      if(!data){fig.append('无对应状态');return null}
      const img=new Image();img.src=data.sheet;await img.decode();
      const canvas=document.createElement('canvas'),info=document.createElement('output');
      canvas.width=canvas.height=384;canvas.setAttribute('aria-label',label+' '+name);fig.append(canvas,info);
      let end=0;const ends=data.durations.map(d=>end+=d);
      return {label,data,canvas,info,img,ends,frame:-1};
    }));
    if(current!==token)return;
    panels=loaded.filter(Boolean);length=Math.max(...panels.map(p=>p.ends.at(-1)));
    position=0;started=performance.now();paint(started,true);
    if(playing)raf=requestAnimationFrame(tick);
  }catch(e){if(current===token)el('error').textContent='图集读取失败：'+name+' · '+e.message}
}
function step(direction){
  if(!panels.length)return;setPlaying(false);
  const p=panels.find(p=>p.label==='Candidate'), n=p.ends.length;
  const next=(locate(p,position)+direction+n)%n;
  position=next===0?0:p.ends[next-1];paint(performance.now(),true);
}
for(const name of names){
  el('state').add(new Option(name,name));
  const b=document.createElement('button');b.textContent=name;b.onclick=()=>select(name);el('grid').append(b);
}
el('state').onchange=e=>select(e.target.value);
el('play').onclick=()=>setPlaying(!playing);
el('prev').onclick=()=>step(-1);el('next').onclick=()=>step(1);
el('speed').onchange=e=>{const now=performance.now();position=time(now);started=now;rate=Number(e.target.value)};
for(const id of ['sil','hit','size','bg'])el(id).onchange=()=>{
  el('stage').className=el('bg').value;paint(performance.now(),true);
};
document.addEventListener('keydown',e=>{
  if(e.target.matches('select,input') || e.altKey || e.metaKey || e.ctrlKey)return;
  if(e.key==='ArrowRight'||e.key==='ArrowLeft'){e.preventDefault();step(e.key==='ArrowRight'?1:-1)}
});
select(names[0]);
</script></html>"""


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--assets', type=Path, required=True)
    cli.add_argument('--baseline', type=Path)
    cli.add_argument('--art', type=Path)
    cli.add_argument('--states', nargs='+')
    cli.add_argument('--out', type=Path, required=True)
    args = cli.parse_args()
    selected = list(dict.fromkeys(args.states)) if args.states else None
    report, poses, player = load_pack(args.assets, selected, args.out, 'sheets')
    names = list(player)
    if not names or (selected and set(selected) != set(names)):
        cli.error('No matching candidate sheet for: ' + ', '.join(set(selected or [])-set(names)))
    packs, card_packs = {}, []
    if args.baseline:
        old, old_poses, old_player = load_pack(args.baseline, names, args.out, 'baseline/sheets')
        report['baseline'] = old
        report['comparison'] = compare_packs(args.out, report, old, player, old_player)
        packs['Baseline'] = old_player
        card_packs.append(('Baseline', old_poses))
    packs['Candidate'] = player
    card_packs.append(('Candidate', poses))
    if args.art:
        report['art'] = inspect_art(args.art, args.assets/'miko-animations.json', names)
    report['findings'] = findings(report)
    cards(args.out, names, selected, card_packs, report['states'])
    (args.out/'report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False)+'\n')
    (args.out/'report.md').write_text(markdown(report))
    (args.out/'review.html').write_text(PAGE.replace('__PACKS__',json.dumps(packs).replace('<','\\u003c')))
    print(f"{args.out}: {len(names)} states, {sum(s['frames'] for s in report['states'].values())} frames; "
          f"measured checks {report['findings']['measuredChecks']}")


if __name__ == '__main__':
    main()
