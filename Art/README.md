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
