# Glide 阶段 1–4 人工端到端验收清单与配置样例

> **交付状态区分**
> - **代码实现 & 模块自测（离线合成回放）**：阶段 1–4 全部通过（`./build.sh --release` Universal + `./build/Glide.app/Contents/MacOS/Glide --test-discrete-gestures` + `codesign --verify --strict`）。
> - **真机 / 跨应用人工验收**：以下项目必须在真实 MacBook / 外接触控板与实际应用窗口中逐项确认，不以离线测试代替真机结论。
> - **刻意保持关闭 / 未纳入默认范围的条件项**：
>   - 原生事件独占拦截（`ClickGate`）：未启用，当前全部低指/双指触发均采用 **Observe（观察）** 模式，不会吞掉原生鼠标点击、缩放或滚动。
>   - 按下保持（Physical Press-Hold）：未合并到旧 `hold`，`hold` 仍保持原有轻触静止停留语义。
>   - 实验性 `AXZoomWindow` 路径：默认关闭（生产仅走已验证的专用 `AXZoomButton` `AXPress` 或目标已验证的 `Window › Zoom` 菜单）。
>   - 默认配置不注入任何启用的新规则，需手动添加或导入。

---

## 一、快速测试配置样例

> 配置文件实际路径：`~/Library/Application Support/Glide/config.yaml`（亦可在 **偏好设置** 界面通过导入/图形编辑器配置；导入前请先备份原配置）。
> 注意：YAML 注释必须单独成行，**不要在标量值行尾追加 `# 注释`**。

```yaml
touchpad:
  preferences:
    # 验收时请分别测试 "Focused Window First" 与 "Window Under Cursor First"
    window_targeting: "Focused Window First"
    haptic_feedback: true
    # 排查阈值或 Zoom 路径时临时改为 true；日志位于 ~/Library/Logs/Glide/debug.log（默认关闭，不记录窗口标题或按键）
    debug_logging: false
  gestures:
    # 阶段 1：单指角落 Tap / Hold
    - type: tap
      fingers: 1
      zone: top_left
      enabled: true
      action: "Mission Control"
    - type: hold
      fingers: 1
      zone: bottom_left
      enabled: true
      action: "Show Desktop"

    # 阶段 2：单指角落 Click / Force Click & 双指任意区域 Force Click
    - type: click
      fingers: 1
      zone: top_right
      enabled: true
      action: "Native Zoom"
    - type: force_click
      fingers: 1
      zone: top_right
      enabled: true
      action: "Toggle Fullscreen"
    - type: force_click
      fingers: 2
      zone: any
      enabled: true
      action: "Spotlight"

    # 阶段 3：双指 / 三指捏合与张开
    - type: pinch
      fingers: 2
      enabled: true
      action: "Minimize Window"
    - type: spread
      fingers: 2
      enabled: true
      action: "Native Zoom"
    - type: pinch
      fingers: 3
      enabled: true
      action: "Show Desktop"
    - type: spread
      fingers: 3
      enabled: true
      action: "Launchpad"
```

---

## 二、一页真机验收清单

### 1. 阶段 1：单指角落 Tap / 静止 Hold
- [ ] 四角（左上 / 右上 / 左下 / 右下）轻点抬起触发一次；中央区域、边条与缓慢移动后抬起不误触。
- [ ] 开启 / 关闭系统「轻点来点按（Tap to Click）」时，Tap 与普通点击不重复异常。
- [ ] 静止 Hold 超过停留时长触发一次，抬手不补发 Tap；开启 TrackPoint 双击保持时无冲突误触。

### 2. 阶段 2：单指角落 Click / Force Click & 双指 Force Click（含 `#8` 硬件压力标定）
- [ ] 单指角落物理按压松开仅触发 Click；深压二段仅触发 Force Click，松开不补发 Click。
- [ ] 手指不离开触控板连续两次物理点击/深压，第二次能正常识别。
- [ ] 角落拖拽、文本选择、滑块拖动时取消 Click / Force Click，不误触。
- [ ] **双指 Force Click（`#8` 实机压力标定）**：
  - [ ] 开启系统双指右键时，双指任意区域普通轻按右键仅出菜单、不触发二段；继续用力按压给出清脆二段触感并触发动作。
  - [ ] 关键负例：一指重压 + 另一指轻放、第二指晚到、外接鼠标右键同时两指轻放，观察是否误触并记录 `debug.log` 中的 `baseline / peak`。
  - [ ] 外接 Magic Trackpad：确认非 `0x72` 家族按原生 stage 2 处理，且双触控板震动仅作用于当前输入板。

### 3. 阶段 3：双指 / 三指 Pinch & Spread 与三指滑动互斥
- [ ] 双指捏合 / 张开单次触发；正常双指滚动、网页/PDF 缩放不误触。
- [ ] 三指捏合 / 张开单次触发；三指轻扫与 App Switcher 正常且互斥（单次手势只触发一方）。
- [ ] 四指/掌缘加入、纯平移、纯旋转不误触；系统辅助功能三指双击缩放保留不被吞掉。

### 4. 阶段 4：原生窗口 Zoom（`Native Zoom`，对应参考文档 §12.5）
- **环境信息记录**：macOS 版本 / Build `________` · 菜单语言 `________` · 显示器排列与缩放比例（含上下堆叠/跨屏/多 Space）`________`
- **硬性负例核验**：
  - [ ] 绝不误把窗口切入全屏（`AXFullScreen` 保持 `false`），无 `AXZoomButton` 时绝不按 `AXFullScreenButton`。
  - [ ] 绝不回退为手动写 `AXPosition`/`AXSize`（与 `Maximize Window` 行为明确区分）。
  - [ ] 已全屏、已最小化、缺失/禁用缩放按钮或不可调整尺寸对话框保持无副作用 no-op，不意外激活/抬起后台弹窗。
  - [ ] 同应用多窗口下，指针悬停后台窗口使用「指针下优先」时，绝不误缩放另一个前台窗口；按下后源窗口关闭时返回 `target_changed` 而不回落到兄弟窗口。
  - [ ] 开启 `debug.log` 可分别核对 AX 调用返回（`[Window] nativeZoom req=#... win=... src=... path=... result=... axErr=... before=[...] fs=...`）与动作后观测值（`observed after=[...] fs=...`），日志不含窗口标题。

| 应用 / 场景 | 目标模式 | 菜单语言 / 缩放按钮状态 | 初始目标 PID & 窗口 ID | AX role / subrole / action names | 触发路径 (`path=`) | AX 返回 (`result=` / `axErr=`) | 前/后 Frame & `AXFullScreen` | 二次触发能否还原 | 对照人工 `Option+绿钮` / `窗口›缩放` |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Finder（多窗口） | 焦点 / 指针下 | | | | | | | | |
| TextEdit / Preview | 焦点 / 指针下 | | | | | | | | |
| Safari | 焦点 / 指针下 | | | | | | | | |
| Terminal / Xcode | 焦点 / 指针下 | | | | | | | | |
| Chrome / Electron | 焦点 / 指针下 | | | | | | | | |
| SwiftUI / 自绘标题栏 | 焦点 / 指针下 | | | | | | | | |
| 不可调大小弹窗 / 禁用绿钮 | 焦点 / 指针下 | 禁用/缺失 | | | `none` | `unsupported(...)` / `n/a` | 不变 / `false` | — | 无副作用 |
| 跨屏 / 上下堆叠显示器 / 多 Space | 指针下优先 | | | | | | | | |

### 5. 稳定性与退出恢复
- [ ] 禁用所有新规则、暂停/退出 Glide、系统睡眠唤醒、或撤销再恢复辅助功能权限后，所有原生触控板与指针输入完全恢复正常。
