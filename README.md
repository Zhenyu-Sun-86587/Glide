<div align="center">

<img src="assets/hero.png" alt="Glide" width="640">

# Glide

**Free, lightweight trackpad gestures, physical edge sliders, TrackPoint mode, and global shortcuts for macOS.**

[![Release](https://img.shields.io/github/v/release/Zhenyu-Sun-86587/Glide?label=release)](https://github.com/Zhenyu-Sun-86587/Glide/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![macOS 27.3+](https://img.shields.io/badge/macOS-27.3%2B-black)](#installation)

[Download DMG](https://github.com/Zhenyu-Sun-86587/Glide/releases/latest) · [Usage Manual](USAGE.md) · [Report an Issue](https://github.com/Zhenyu-Sun-86587/Glide/issues)

</div>

---

## Glide for macOS 27.3+

这是基于 [Vatsal057/Glide](https://github.com/Vatsal057/Glide) 的独立分支。2.6.0 合入上游 2.5.0 的新功能，保留原有的中英文界面、自定义触发区和窗口操作。旧版用户请从本仓库下载一次，之后应用内检查更新会指向这里。

- 2.7.2 起需要 macOS 27.3 或更高版本。在「偏好设置 → 通用」查看[控制范围与监听状态](docs/10-permissions.md)，按需选择指定 App 或请求全局控制。
- 2.8.1 支持[单指与双指自定义轨迹、画圈和折线](docs/13-drawing-gestures.md)。在「偏好设置 → 手势 → 自定义轨迹」中录制、试画并绑定动作，抬手触发。
- 单指角落轻点、按下、重按和长按支持独立调整触发区宽度和高度。保留双指长按与重按、多指轻点、双击、TipTap、旋转、捏合与张开，以及鼠标中键和原生窗口缩放。
- 每条边可以分成两段。默认边宽仍为 12 mm，沿用原有角落避让和触发距离。手指从中间划入边缘不会启动滑条。
- 三至五指分别调整点击和重按阈值。按住超过长按时间会取消待触发的普通点击。触感可以按动作、手势和单条规则设置。
- 表面触感默认关闭。可在偏好设置中选择十种纹理、单指或双指滚动范围，按需开启纹理音效。

This macOS 27.3 fork combines the [upstream project](https://github.com/Vatsal057/Glide) with the Stage 1–5 gesture extensions. It includes English and Simplified Chinese, configurable corner zones, native window zoom, middle click, split edge controls and optional surface textures. See the [changelog](CHANGELOG.md) and [gesture acceptance guide](docs/stage1-4-manual-acceptance.md).

## Demo

https://github.com/user-attachments/assets/d9021004-81c0-4d8d-956f-e4a5051f9c3e

<div align="center">
<sub>Gestures · the 2D app switcher · edge sliders · TrackPoint mode · a gesture wired to a shell script</sub>
</div>

## Default Gestures

Glide runs quietly in the menu bar (`hand.draw` icon). These inputs work out of the box:

| Input | Action |
| :--- | :--- |
| **Slide finger along right edge** | **System volume up / down** |
| **Slide finger along left edge** | **Display brightness up / down** |
| **3-finger swipe left / right** | **2D App Switcher** (horizontal apps, vertical window decks) |
| **3-finger swipe up** | **Mission Control** |
| **3-finger swipe down** | **Minimize all windows** |
| **3-finger click** | **Quit frontmost app** (or close window) |
| **3-finger force-click top corners** | **Screenshot to clipboard** (left: full screen, right: area selection) |
| **4-finger swipe up** | **Maximize window** (repeat on maximized window: enter fullscreen) |
| **4-finger swipe down** | **Restore window** (repeat: minimize) |
| **4-finger swipe left / right** | **Snap window left / right half** |
| **Double-tap & hold trackpad** | **TrackPoint mode** (velocity pointer; add second finger to scroll) |

> **Edge Sliders:** Controls activate only when touch begins directly on the physical outer rim of the trackpad. Cursor motion that drifts across the edge is ignored.
>
> **Window Ladders:** 4-finger swipes up and down adapt to the active window's current state (normal ↔ maximized ↔ fullscreen) without needing separate gesture triggers.

Everything is customizable. Press `⌘,` with the app focused or click the menu bar icon to open **Preferences**.

## Core Features

- **Multi-Finger Gestures:** 3, 4, and 5-finger swipes, clicks, force-clicks, and holds with configurable flick vs. glide speed classification.
- **Physical Rim Sliders:** Slide along the trackpad's physical border to adjust volume, brightness, keyboard backlight, scroll the window under the cursor, or scrub the App Switcher.
- **TrackPoint (A First on macOS):** Brings ThinkPad-style pointing stick mechanics to the Mac trackpad. Rest or double-tap an anchor finger, then lean in any direction to steer the cursor with continuous, vector-based velocity across multi-monitor setups without lifting your hand. Place a second finger down for high-speed inertia scrolling.
- **State-Aware Ladders & Reciprocals:** Swipes adapt to current window state (maximize → fullscreen), and opposite gestures reverse actions automatically.
- **2D Spatial App Switcher:** Swipe horizontally across running applications and vertically through window decks with live thumbnails.
- **Smart Conditions & Filters:** Restrict any gesture or shortcut by active application, modifier keys, or window state.
- **Global Shortcuts & Automation:** Trigger window snaps, application menu items, keystroke sequences, AppleScripts, shell commands, or macOS Shortcuts.
- **Tuning & Live Previews:** One-click presets (**Relaxed**, **Balanced**, **Precise**), customizable edge dead-zones, palm rejection, and real-time animated touch previews.

## Installation

### Direct Download (Recommended)

1. Download the DMG and matching SHA-256 file from [this fork’s releases](https://github.com/Zhenyu-Sun-86587/Glide/releases/latest). Both files should be in the same folder. Run `shasum -a 256 -c Glide-v2.8.1.dmg.sha256` there for version 2.8.1.
2. Quit Glide and drag the app from the disk image to Applications. The release uses an ad-hoc signature and has no Apple notarization.
3. Review [System & App Protection Override](docs/10-permissions.md) in Glide → Preferences → General. Screen recording is optional for window thumbnails.
4. Open Preferences from the hand icon. The first save of an older configuration preserves the original as `~/Library/Application Support/Glide/config.before-2.6.yaml`.

### Build from Source

Build on macOS 27.3 or later with the macOS 27.3 SDK or later. The standalone Command Line Tools 27.3 are sufficient.

```sh
git clone https://github.com/Zhenyu-Sun-86587/Glide.git
cd Glide
./build.sh
```

To create a release DMG:

```sh
./build.sh --dmg
```

### In-App Updates

Glide includes built-in release checking. Open **Preferences → General** and click **Check for Updates**, or select **Check for Updates…** from the menu bar icon. Updates download, verify checksums, and relaunch automatically in place.

## Documentation

Detailed documentation is available in the [docs/](docs/) directory:

- [Usage Manual Overview](USAGE.md) — Complete feature and settings guide.
- [Core Concepts](docs/01-core-concepts.md) — Fingers, swipe speeds, clicks, and conflict resolution.
- [Smart Filters & Conditions](docs/02-filters-and-conditions.md) — Modifiers, app filters, and window state ladders.
- [Action Catalog](docs/03-actions.md) — Complete reference of all window, app, media, and system actions.
- [Global Keyboard Shortcuts](docs/04-keyboard-shortcuts.md) — Hotkey binding and macro execution.
- [App Switcher Guide](docs/05-app-switcher.md) — 2D spatial navigation and window deck switching.
- [TrackPoint Guide](docs/06-trackpoint.md) — Trackpad pointer stick velocity mode and scroll controls.
- [Tuning & Calibration](docs/07-tuning.md) — Sensitivity, diagonal strictness, and palm rejection.
- [General Preferences](docs/08-general-preferences.md) — Window targeting, haptics, and system gesture conflicts.
- [Configuration File](docs/09-configuration-file.md) — Editing, exporting, and importing `config.yaml`.
- [Permissions](docs/10-permissions.md) — Control scope, input status and screen recording.
- [Troubleshooting](docs/11-troubleshooting.md) — Common questions and resolution steps.
- [Trackpad Edge Controls](docs/12-edge-controls.md) — Edge slider architecture and sensitivity tuning.

## Contributing

Bug reports, feature requests, and pull requests are welcome. Please check [open issues](https://github.com/Zhenyu-Sun-86587/Glide/issues) before opening a new issue.

## License

Glide is open source under the [MIT License](LICENSE).

