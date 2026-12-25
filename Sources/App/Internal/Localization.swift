import Foundation

// ─────────────────────────────────────────────
// MARK: - AppLanguage & Live Localization
// ─────────────────────────────────────────────

/// Display language preference persisted in `config.yaml` under `preferences.language`.
/// Changing this updates SwiftUI views immediately without restarting Glide,
/// while preserving all English enum `rawValue`s used in YAML serialization.
enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system            = "system"
    case english           = "en"
    case chineseSimplified = "zh-Hans"

    var id: String { rawValue }

    var isChinese: Bool {
        switch self {
        case .english:
            return false
        case .chineseSimplified:
            return true
        case .system:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
        }
    }

    var displayName: String {
        switch self {
        case .system:            return L("Follow System", "跟随系统")
        case .english:           return "English"
        case .chineseSimplified: return "简体中文"
        }
    }

    init?(yamlValue: String?) {
        guard let raw = yamlValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }
        switch raw {
        case "system", "auto", "default":
            self = .system
        case "en", "english":
            self = .english
        case "zh", "zh-hans", "zh_hans", "zh-cn", "zh_cn", "chinese", "simplified_chinese":
            self = .chineseSimplified
        default:
            return nil
        }
    }

    static var currentIsChinese: Bool {
        Settings.shared.language.isChinese
    }
}

/// Inline bilingual lookup. Returns Simplified Chinese when the active language
/// resolves to Chinese, otherwise English.
@inline(__always)
func L(_ en: String, _ zh: String) -> String {
    AppLanguage.currentIsChinese ? zh : en
}

// ─────────────────────────────────────────────
// MARK: - Localized display names for domain enums
// ─────────────────────────────────────────────
// NOTE: Never change `rawValue` on any Codable/YAML-persisted enum.
// All UI views should read `.localizedName` instead of `.rawValue`.

extension PrefsTab {
    var localizedName: String {
        switch self {
        case .gestures:      return L("Gestures", "手势")
        case .appSwitcher:   return L("App Switcher", "应用切换器")
        case .trackPoint:    return L("TrackPoint", "小红点指针")
        case .edgeControls:  return L("Edge Controls", "边缘控制")
        case .surfaceFeel:   return L("Surface Feel", "表面触感")
        case .tuning:        return L("Tuning", "灵敏度调校")
        case .general:       return L("General", "通用")
        }
    }
}

extension GestureDirection {
    var localizedName: String {
        switch self {
        case .tap:            return L("Tap", "轻点")
        case .click:          return L("Click", "点按")
        case .forceClick:     return L("Force Click", "用力按压")
        case .tapHold:        return L("Tap & Hold", "轻触长按")
        case .doubleTap: return L("Double Tap", "双轻点")
        case .tipTapLeft: return L("TipTap Left", "左侧指尖轻点")
        case .tipTapRight: return L("TipTap Right", "右侧指尖轻点")
        case .rotateLeft: return L("Rotate Left", "逆时针旋转")
        case .circleClockwise: return L("Draw Circle Clockwise", "顺时针画圈")
        case .circleCounterclockwise: return L("Draw Circle Counterclockwise", "逆时针画圈")
        case .polyline: return L("Draw Polyline", "画折线")
        case .recorded: return L("Custom Stroke", "自定义轨迹")
        case .rotateRight: return L("Rotate Right", "顺时针旋转")
        case .pinch:          return L("Pinch", "捏合")
        case .spread:         return L("Spread", "张开")
        case .swipeLeftRight: return L("Left / Right", "左 / 右轻扫")
        case .swipeUpDown:    return L("Up / Down", "上 / 下轻扫")
        case .swipeLeft:      return L("Swipe Left", "向左轻扫")
        case .swipeRight:     return L("Swipe Right", "向右轻扫")
        case .swipeUp:        return L("Swipe Up", "向上轻扫")
        case .swipeDown:      return L("Swipe Down", "向下轻扫")
        }
    }
}

extension GestureSpeed {
    var localizedName: String {
        switch self {
        case .any:    return L("Any Speed", "任意速度")
        case .slow:   return L("Slow", "慢速")
        case .normal: return L("Normal", "正常")
        case .fast:   return L("Fast", "快速")
        }
    }
}

extension TrackpadZone {
    var localizedName: String {
        switch self {
        case .any:         return L("Anywhere", "任意位置")
        case .topLeft:     return L("Top-Left", "左上角")
        case .topRight:    return L("Top-Right", "右上角")
        case .bottomLeft:  return L("Bottom-Left", "左下角")
        case .bottomRight: return L("Bottom-Right", "右下角")
        case .topEdge:     return L("Top Edge", "顶部边缘")
        case .bottomEdge:  return L("Bottom Edge", "底部边缘")
        case .leftEdge:    return L("Left Edge", "左侧边缘")
        case .rightEdge:   return L("Right Edge", "右侧边缘")
        }
    }
}

extension WindowTargetingMode {
    var localizedName: String {
        switch self {
        case .focusedThenCursor: return L("Focused Window First", "优先聚焦窗口")
        case .cursorThenFocused: return L("Window Under Cursor First", "优先指针下窗口")
        }
    }
}

extension ModifierFilter {
    var localizedName: String {
        switch self {
        case .any:            return L("Any", "任意")
        case .shiftHeld:      return L("⇧ Shift Held", "按住 ⇧ Shift")
        case .shiftNotHeld:   return L("⇧ Shift Not Held", "未按 ⇧ Shift")
        case .controlHeld:    return L("⌃ Control Held", "按住 ⌃ Control")
        case .controlNotHeld: return L("⌃ Control Not Held", "未按 ⌃ Control")
        case .optionHeld:     return L("⌥ Option Held", "按住 ⌥ Option")
        case .optionNotHeld:  return L("⌥ Option Not Held", "未按 ⌥ Option")
        case .commandHeld:    return L("⌘ Command Held", "按住 ⌘ Command")
        case .commandNotHeld: return L("⌘ Command Not Held", "未按 ⌘ Command")
        case .noModifiers:    return L("No Modifier Keys", "无修饰键")
        }
    }
}

extension WindowStateFilter {
    var localizedName: String {
        switch self {
        case .any:           return L("Any", "任意")
        case .fullscreen:    return L("Fullscreen", "全屏")
        case .notFullscreen: return L("Not Fullscreen", "非全屏")
        case .maximized:     return L("Maximized", "最大化")
        case .notMaximized:  return L("Not Maximized", "非最大化")
        }
    }
}

extension GestureAction {
    static func localizedCategory(_ category: String) -> String {
        switch category {
        case "Apps":        return L("Apps", "应用程序")
        case "Windows":     return L("Windows", "窗口管理")
        case "Screenshots": return L("Screenshots", "截屏")
        case "Media":       return L("Media", "媒体与亮度")
        case "Custom":      return L("Custom", "自定义")
        case "System":      return L("System", "系统功能")
        case "Other":       return L("Other", "其他")
        default:            return category
        }
    }

    var localizedName: String {
        switch self {
        case .quitApp:                 return L("Quit App Under Cursor", "退出指针下应用")
        case .forceQuitApp:            return L("Force Quit App Under Cursor", "强制退出指针下应用")
        case .quitFrontmost:           return L("Quit Frontmost App", "退出当前应用")
        case .hideApp:                 return L("Hide App Under Cursor", "隐藏指针下应用")
        case .hideOthers:              return L("Hide Other Apps", "隐藏其他应用")
        case .openApp:                 return L("Open App…", "打开应用…")
        case .appSwitcherNext:         return L("Next App (App Switcher)", "下一个应用（切换器）")
        case .appSwitcherPrev:         return L("Previous App (App Switcher)", "上一个应用（切换器）")
        case .switchAppNext:           return L("Activate Next App", "切换到下一个应用")
        case .switchAppPrev:           return L("Activate Previous App", "切换到上一个应用")
        case .minimizeWindow:          return L("Minimize Window", "最小化窗口")
        case .minimizeAllApps:         return L("Minimize All Apps", "最小化所有应用")
        case .restoreMinimizedApps:    return L("Restore Minimized Apps", "恢复已最小化应用")
        case .maximizeWindow:          return L("Maximize Window", "最大化窗口")
        case .restoreWindow:           return L("Restore/Un-maximize Window", "还原/取消最大化窗口")
        case .nativeZoom:              return L("Native Zoom", "原生缩放窗口")
        case .closeWindow:             return L("Close Window", "关闭窗口")
        case .enterFullscreen:         return L("Enter Fullscreen", "进入全屏")
        case .exitFullscreen:          return L("Exit Fullscreen", "退出全屏")
        case .toggleFullscreen:        return L("Toggle Fullscreen", "切换全屏")
        case .cycleWindows:            return L("Cycle Windows (⌘`)", "切换同类窗口 (⌘`)")
        case .snapLeft:                return L("Snap: Left Half", "贴靠：左半屏")
        case .snapRight:               return L("Snap: Right Half", "贴靠：右半屏")
        case .snapTopLeft:             return L("Snap: Top-Left", "贴靠：左上四分之一")
        case .snapTopRight:            return L("Snap: Top-Right", "贴靠：右上四分之一")
        case .snapBottomLeft:          return L("Snap: Bottom-Left", "贴靠：左下四分之一")
        case .snapBottomRight:         return L("Snap: Bottom-Right", "贴靠：右下四分之一")
        case .centerWindow:            return L("Center Window", "窗口居中")
        case .moveNextDisplay:         return L("Move to Next Display", "移至下一显示器")
        case .missionControl:          return L("Mission Control", "调度中心")
        case .appExpose:               return L("App Exposé", "应用程序窗口")
        case .showDesktop:             return L("Show Desktop", "显示桌面")
        case .launchpad:               return L("Launchpad", "启动台")
        case .spotlight:               return L("Spotlight", "聚焦搜索")
        case .notifCenter:             return L("Notification Center", "通知中心")
        case .lockScreen:              return L("Lock Screen", "锁定屏幕")
        case .sleep:                   return L("Sleep", "睡眠")
        case .screenshotArea:          return L("Screenshot (Area)", "区域截屏")
        case .screenshotFull:          return L("Screenshot (Full)", "全屏截屏")
        case .screenshotAreaClipboard: return L("Screenshot (Area → Clipboard)", "区域截屏（复制到剪贴板）")
        case .screenshotFullClipboard: return L("Screenshot (Full → Clipboard)", "全屏截屏（复制到剪贴板）")
        case .screenshotToolbar:       return L("Screenshot Toolbar", "截屏工具栏")
        case .customMenuItem:          return L("Menu Item…", "菜单项…")
        case .customShortcut:          return L("Keyboard Shortcut…", "键盘快捷键…")
        case .advancedKeyboard:        return L("Advanced Keyboard…", "高级键盘序列…")
        case .runShortcut:             return L("Run Shortcut…", "运行快捷指令…")
        case .runShellCommand:         return L("Shell Command…", "Shell 命令…")
        case .runAppleScript:          return L("AppleScript…", "AppleScript 脚本…")
        case .playPause:               return L("Play / Pause", "播放 / 暂停")
        case .nextTrack:               return L("Next Track", "下一曲")
        case .previousTrack:           return L("Previous Track", "上一曲")
        case .volumeUp:                return L("Volume Up", "调高音量")
        case .volumeDown:              return L("Volume Down", "调低音量")
        case .muteToggle:              return L("Mute / Unmute", "静音 / 取消静音")
        case .brightnessUp:            return L("Brightness Up", "调高亮度")
        case .brightnessDown:          return L("Brightness Down", "调低亮度")
        case .emptyTrash:              return L("Empty Trash", "清倒废纸篓")
        case .openFinder:              return L("Open Finder", "打开访达")
        case .openDownloads:           return L("Open Downloads", "打开下载文件夹")
        case .middleClick: return L("Middle Click", "鼠标中键点按")
        case .doNothing:               return L("Do Nothing", "无操作")
        }
    }
}

extension GestureRule {
    var localizedDisplayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        if action == .customShortcut, let s = customShortcut, s.isValid {
            return L("Shortcut: \(s.displayString)", "快捷键：\(s.displayString)")
        }
        if action == .advancedKeyboard, !advancedKeyboard.isEmpty {
            return L("Advanced Keyboard", "高级键盘序列")
        }
        return menuItemLabel ?? action.localizedName
    }
}

extension AppSwitcherStyle {
    var localizedName: String {
        switch self {
        case .newer:  return L("Newer (App Switcher UI)", "新版（可视化切换浮层）")
        case .legacy: return L("Legacy (Keyboard Shortcuts)", "传统（系统 ⌘Tab 快捷键）")
        }
    }
}

extension TrackPointActivationMode {
    var localizedName: String {
        switch self {
        case .twoFingerHold: return L("Two-Finger Hold", "双指按住")
        case .cornerZone:    return L("Corner Hold", "角落按住")
        case .anywhere:      return L("One-Finger Hold", "单指按住")
        case .doubleTapHold: return L("Double-Tap & Hold", "双击并按住")
        }
    }
}

extension EdgeAction {
    var localizedName: String {
        switch self {
        case .none:              return L("None", "无")
        case .appSwitcher:       return L("App Switcher Scrub", "滑动切换应用")
        case .scroll:            return L("Scroll", "滚动页面")
        case .volume:            return L("Volume", "音量")
        case .brightness:        return L("Display Brightness", "屏幕亮度")
        case .keyboardBacklight: return L("Keyboard Backlight", "键盘背光")
        case .microphone:        return L("Microphone Gain", "麦克风增益")
        case .nightShift:        return L("Night Shift Warmth", "夜览色温")
        }
    }
}

extension TrackpadPhysicalEdge {
    var localizedName: String {
        switch self {
        case .top:    return L("Top Edge", "顶部边缘")
        case .bottom: return L("Bottom Edge", "底部边缘")
        case .left:   return L("Left Edge", "左侧边缘")
        case .right:  return L("Right Edge", "右侧边缘")
        }
    }
}

extension HapticPattern {
    var localizedName: String {
        switch self {
        case .none:       return L("None", "无")
        case .softTick:   return L("Soft Tick", "轻柔微震")
        case .tap:        return L("Tap", "轻点")
        case .knock:      return L("Knock", "清脆敲击")
        case .doubleTap:  return L("Double Tap", "双震")
        case .tripleBuzz: return L("Triple Buzz", "三连震")
        case .rising:     return L("Rising", "渐强")
        case .falling:    return L("Falling", "渐弱")
        case .deepThunk:   return L("Deep Thunk", "低沉敲击")
        case .heavyImpact: return L("Heavy Impact", "重击")
        case .coinDrop:    return L("Coin Drop", "硬币落下")
        case .rebound:     return L("Rebound", "回弹")
        case .fireworks:   return L("Fireworks", "烟花")
        case .spring:      return L("Spring", "弹簧")
        case .heartbeat:  return L("Heartbeat", "心跳")
        }
    }
}

extension HapticEvent {
    var localizedName: String {
        switch self {
        case .destructiveAction: return L("Quit & Close Actions", "退出与关闭操作")
        case .windowSnap:        return L("Window Snap", "窗口吸附")
        case .windowAction:      return L("Window Actions", "窗口操作")
        case .otherAction:       return L("Other Actions", "其他操作")
        case .switcherOpen:      return L("App Switcher Open", "打开应用切换器")
        case .switcherStep:      return L("App Switcher Step", "应用切换器步进")
        case .switcherCommit:    return L("App Switcher Commit", "确认切换应用")
        case .reciprocal:        return L("Reciprocal Gesture", "反向撤销手势")
        }
    }
}

extension SpeedLogic {
    var localizedName: String {
        switch self {
        case .simple:  return L("Simple", "简洁模式")
        case .classic: return L("Classic", "经典模式")
        }
    }
}
