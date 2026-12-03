# Miko 待机、敲键与工作状态

用 OpenBone 打开同目录的 `Miko-Idle-Work.obone`。工程内嵌角色贴图。六个时间轴共用一套骨骼，站姿、头部、耳朵、发梢和尾巴沿用认可版跳跃的绑定。

| 时间轴 | 输出图集与帧号（从 0 开始） | 播放方式 |
| --- | --- | --- |
| idle | idle 0–29 | 0–26 为一次呼吸。27–29 为可选的轻眨眼，由播放器按呼吸次数插入。 |
| work | running 0–23 | Orca 工作时循环播放。真实按键选择 0、6、10、12、22，随后按清单选取回弹帧。 |
| sit | running 24–29 | 待机进入工作时正放，工作返回待机时倒放。 |
| waiting | waiting 0–29 | 0–14 停手、抬眼，15–29 循环停顿和眨眼。等待输入、阻塞或待授权时显示。 |
| review | review 0–29 | 成功完成且未读时举起完成稿。最后一格保持到已读或其他状态接管。 |
| failed | failed 0–29 | 新的失败或中断提醒触发。先停手，两耳随后垂下，末格保持到提醒解除，默认 7 秒。 |

从敲键切入这三段时，播放器用屏幕上实际的按键或回弹姿势占据第 0 格的时长。相同的失败提醒被鼠标互动或等待状态盖住后，会从保存的位置接续。

`running-left` 和 `running-right` 分别是向左和向右走路。待机 APNG 展示一个含眨眼的完整周期。桌宠的眨眼间隔由 `SpriteAnimator` 控制。

坐姿的下巴以领口为支点。抬眼和歪头时，`seated-neckline` 上缘随头部转动，下缘固定在衣身。调整头部姿势后，可在深色背景上检查从敲键切入等待、待阅和失败时，下巴与领口始终相接。

坐姿卫衣的前片和衣摆绑定到 `seatedTorso`。调整敲键幅度时，编辑 `near-sleeve` 和 `far-hand` 的手臂绑定，保留口袋上沿的位置。

## 重新导出

在仓库根目录运行以下命令。导出器从应用清单读取每格时长，将新文件写入 `build/miko-art` 供检查。

```bash
npm install --prefix Art/Export
python3 -m venv build/miko-art-venv
build/miko-art-venv/bin/pip install -r Art/Export/requirements.txt
build/miko-art-venv/bin/python Art/Export/export.py Art/Miko-Idle-Work.obone Assets/miko-animations.json build/miko-art
```

可在命令末尾加上 `--states waiting review failed` 单独导出这三段。

完整导出包含五张 2304 × 1920 的透明 HEIC 和一张待机参考 APNG。每张图集横向 6 格、纵向 5 格，每格 384 × 384。调整剪辑节奏时，应同时更新清单中的时长并重新导出。

## 走路与被拎起

用 OpenBone 打开 `Miko-Walk-Carry.obone`。在 `head` 图层可编辑正脸、左右侧脸和转身过渡画。蝴蝶结系在 Miko 自己的左侧马尾，朝右时大部分被远处的耳朵遮住。在 `body` 和 `skirt` 图层可分别编辑左右侧面和斜侧面的卫衣、裙褶。侧面口袋只露出前缘，帽兜留在后颈，胸前星标随左胸转入或转出视线。近侧袖子从肩膀沿衣身摆动，远侧袖子藏在衣身后方。鞋子也有侧面、斜侧面和正面贴图，边缘转身时绕脚踝换向。

| 时间轴 | 帧号（从 0 开始） | 应用中的播放方式 |
| --- | --- | --- |
| running-left / running-right | 0–23 | 一圈两步，默认 128 pt 时整圈 20.8 pt，每步 10.4 pt。按窗口横移距离选帧。 |
| running-left / running-right | 24–29 | 进入该方向前的 240 ms 转身。窗口在边缘停住，让重心先移到支撑腿，尾巴最后回正。 |
| dragged | 0–29 | 第 14 格为垂直悬停。0 和 29 分别是脚和尾巴向左、向右摆到最远的姿势。鼠标速度和方向驱动阻尼摆动。反向时，尾巴从背后绕到另一侧，停稳后停止动画计时。 |

导出前先按上文安装 OpenBone 和 Python 依赖。在仓库根目录执行下面的导出命令。

```bash
python3 Art/Export/export.py Art/Miko-Walk-Carry.obone Assets/miko-animations.json build/miko-motion
```

将输出的三张图集和 `miko-animations.json` 一起复制到 `Assets` 对应位置。导出器按中立姿势的可见贴图，生成每一格的抓点位移，连同图集一起更新清单。

两段预览使用应用的 C 运动计算和发布图集。离线桌面输入为 26 pt/s 的 3.2 秒散步，以及带有鼠标停顿和松手事件的一次拖拽。可用以下命令重播，需要 C 编译器和 FFmpeg。

```bash
python3 Art/Export/replay.py build/miko-previews
```

## 站姿互动

在 OpenBone 打开 `Miko-Standing.obone`。脸、领口、前衣片、袖子、手腕和哼歌的音符都有独立图层。抬臂的袖形可在 `armL`、`armR` 的网格变形轨调整，手掌角度由 `wristL`、`wristR` 控制。托腮时近侧前臂使用 `cupping-forearm`。音符可在 `music-note` 图层隐藏，以便单看承重和节拍。

| 动作 | 时间轴（从 0 计数） | 桌宠触发 |
| --- | --- | --- |
| waving | 0–29，收手后结束 | 清醒时单击 |
| petted | 0–6 迎上来，7–29 循环 | 光标停在头部。移到衣服或窗口外就结束悬停。回待机时短暂倒放进入段，遇到工作状态则直接恢复。 |
| stretching | 0–29，最高处延长停顿 | 闲置活动或持续工作至少 10 秒后回到空闲 |
| peeking | 0–9 举手托住脸，10–29 保持接触 | 闲置活动持续 6.5 秒，回待机时放下手 |
| listening | 0–29 每圈两拍 | 闲置活动持续 7 秒 |

重新导出五张图集和原速预览时，从仓库根目录执行以下命令。预览读取运行时图集，每个 128 pt 单元以 2× 像素输出。单击和鼠标轨迹是离线输入。

```bash
python3 Art/Export/export.py Art/Miko-Standing.obone Assets/miko-animations.json Assets
python3 Art/Export/replay_standing.py build/Miko-Standing-128pt.mp4
```

## 坐姿、热饮、抱尾与惊醒

用 OpenBone 打开 `Miko-Rest.obone`。四条时间轴共用待机脸和领口。杯沿是 `mug` 的旋转支点，两侧手指随杯移动。抱尾沿用坐姿卫衣前片。Miko 先屈膝坐稳，再用近侧手从下方接住尾巴。肘部内收时手腕跟住同一块绒毛，另一只手从外侧接住。脸颊靠稳后闭眼，熟睡时保留轻微呼吸。在 OpenBone 中，`near-sleeve` 与 `far-sleeve` 是袖子，`near-palm` 与 `far-palm` 的附件控制手指开合。`embrace-base` 和 `embrace-front` 共用同一条尾巴的网格位置，分别控制尾根与怀中段的遮挡。

| 动作 | 帧号（从 0 计数） | 桌宠中的播放方式 |
| --- | --- | --- |
| sitting | 0–12 屈膝坐下并松肩，13–29 呼吸、移开视线并眨眼 | 只循环坐稳段。活动结束回待机时倒放坐下段起身。 |
| drinking | 0–8 坐下取杯，9–10 捧稳，11–17 抬杯，18–20 贴嘴轻倾，21–26 放低，27–29 停留 | 取杯只演一次。喝一口用 3.74 秒，8 秒的闲置活动能喝两口，收杯后起身。 |
| sleeping | 0–7 屈膝伸手，8–10 接住收指，11–16 拢进怀里并用另一只手托住，17–20 脸颊靠稳并闭眼，21–29 熟睡 | 入睡段 2.285 秒，之后每 2.72 秒呼吸一轮。光标移到头上仍可单击惊醒。 |
| startled | 0 承接熟睡，1–4 竖耳睁眼并抬头，4–9 先后松手，10–13 尾巴回落、手掌落膝，14–17 扶膝承重，18–29 起身站稳 | 睡眠中单击后播放一次，2.03 秒后由现有状态控制器恢复当前状态。 |

在仓库根目录执行以下命令可重导图集和两段 128 pt 离线回放。预览以 2× 像素、60 fps 录制，按清单中的逐格时长显示。睡眠片段在两轮完整呼吸后的第三轮模拟单击，默认模拟单击帧号 25（从 0 计数）。可给回放命令加上 `--click-frame 29`，指定熟睡段内的任一帧。

```bash
python3 Art/Export/export.py Art/Miko-Rest.obone Assets/miko-animations.json Assets
python3 Art/Export/replay_rest.py build/miko-rest
```

完整工程的另四个 OpenBone 文件分别包含跳跃（`Miko-Jump.obone`）、待机与工作状态（`Miko-Idle-Work.obone`）、散步与拖拽（`Miko-Walk-Carry.obone`）、站姿互动（`Miko-Standing.obone`）。应用运行时使用 `Assets/states` 下的 18 张透明 HEIC。
