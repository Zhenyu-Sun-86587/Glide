import Combine
import SwiftUI
import ServiceManagement

struct GeneralTab: View {
    @EnvironmentObject var store: PreferencesStore
    @ObservedObject private var updater = UpdateChecker.shared
    @State private var logActionFeedback: String? = nil

    var body: some View {
        let _ = store.language
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {

                // Accessibility card
                accessibilityCard

                // Behavior section
                GroupBox(label: Label(L("Behavior", "通用行为"), systemImage: "gearshape")) {
                    VStack(alignment: .leading, spacing: 0) {
                        SettingsRow(label: L("Language", "语言")) {
                            Picker("", selection: Binding(
                                get: { store.language },
                                set: { store.updateLanguage($0) }
                            )) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .frame(maxWidth: 260)
                        }
                        Divider().padding(.leading, 12)

                        SettingsRow(label: L("Window Targeting", "目标窗口策略")) {
                            Picker("", selection: Binding(
                                get: { store.windowTargetingMode == .focusedThenCursor },
                                set: { b in store.updateWindowTargetingMode(b ? .focusedThenCursor : .cursorThenFocused) }
                            )) {
                                Text(WindowTargetingMode.focusedThenCursor.localizedName).tag(true)
                                Text(WindowTargetingMode.cursorThenFocused.localizedName).tag(false)
                            }
                            .frame(maxWidth: 260)
                        }
                        Divider().padding(.leading, 12)

                        SettingsRow(label: L("Debug Logging", "调试日志")) {
                            VStack(alignment: .leading, spacing: 8) {
                                Toggle(L("Write gesture & input diagnostics to debug.log",
                                         "将手势、压力与小红点诊断信息写入日志文件"),
                                       isOn: Binding(get: { store.debugLoggingEnabled }, set: store.updateDebugLogging))

                                HStack(spacing: 8) {
                                    Text(AppLogger.logFileDisplayPath)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                HStack(spacing: 8) {
                                    Button(L("Open Log", "打开日志")) {
                                        AppLogger.openLogFile()
                                    }
                                    .controlSize(.small)

                                    Button(L("Reveal in Finder", "在访达中显示")) {
                                        AppLogger.revealLogInFinder()
                                    }
                                    .controlSize(.small)

                                    Button(L("Copy Recent", "复制最近日志")) {
                                        let copied = AppLogger.copyRecentLogs()
                                        showLogFeedback(copied
                                            ? L("Copied recent log lines.", "已复制最近日志。")
                                            : L("Log file is empty.", "日志文件为空。"))
                                    }
                                    .controlSize(.small)

                                    Button(L("Clear", "清空")) {
                                        showLogFeedback(AppLogger.clearLog()
                                            ? L("Log cleared.", "日志已清空。")
                                            : L("Couldn’t clear the log.", "无法清空日志。"))
                                    }
                                    .controlSize(.small)

                                    if let feedback = logActionFeedback {
                                        Text(feedback)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        Divider().padding(.leading, 12)

                        SettingsRow(label: L("Launch at Login", "登录时启动")) {
                            Toggle(L("Start Glide automatically when you log in", "登录 macOS 时自动启动 Glide"),
                                   isOn: Binding(get: { store.launchAtLoginEnabled }, set: store.updateLaunchAtLogin))
                        }
                    }
                }

                // Haptics
                hapticsCard

                // Native gesture conflicts
                nativeGesturesCard

                // Stats dashboard
                statsDashboard

                // About
                aboutCard
            }
            .padding()
        }
        .onAppear {
            store.reload()
            updater.checkIfDue()
        }
    }

    private func showLogFeedback(_ text: String) {
        logActionFeedback = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if logActionFeedback == text {
                logActionFeedback = nil
            }
        }
    }

    // MARK: - Accessibility Card

    private var accessibilityCard: some View {
        GroupBox(label: Label(L("Accessibility Permission", "辅助功能权限"), systemImage: "hand.raised")) {
            HStack(spacing: 16) {
                Image(systemName: store.accessibilityGranted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.largeTitle)
                    .foregroundStyle(store.accessibilityGranted ? .green : .orange)

                VStack(alignment: .leading, spacing: 4) {
                    Text(store.accessibilityGranted
                         ? L("Permission granted", "已授予权限")
                         : L("Permission required", "需要授予权限"))
                        .font(.headline)
                    Text(store.accessibilityGranted
                         ? L("Glide has all the permissions it needs to intercept trackpad gestures.",
                             "Glide 已具备检测和拦截触控板手势所需的全部权限。")
                         : L("Glide needs Accessibility access to detect trackpad gestures. Click below to grant it.",
                             "Glide 需要“辅助功能”权限来检测触控板手势，请点击右侧按钮前往系统设置授权。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if !store.accessibilityGranted {
                    Button(L("Open System Settings", "打开系统设置")) {
                        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(8)
        }
    }

    // MARK: - Haptics

    private var hapticsCard: some View {
        GroupBox(label: Label(L("Haptics", "触感反馈"), systemImage: "waveform")) {
            VStack(alignment: .leading, spacing: 0) {
                SettingsRow(label: L("Haptic Feedback", "触感反馈")) {
                    Toggle(L("Vibrate trackpad on gesture recognition", "识别到手势时触发触控板震动反馈"),
                           isOn: Binding(get: { store.hapticFeedbackEnabled }, set: store.updateHapticFeedback))
                }

                ForEach(HapticEvent.allCases, id: \.self) { event in
                    Divider().padding(.leading, 12)
                    SettingsRow(label: event.localizedName) {
                        Picker("", selection: Binding(
                            get: { store.hapticAssignments[event] ?? event.defaultPattern },
                            set: { store.updateHapticPattern($0, for: event) })) {
                            ForEach(HapticPattern.allCases, id: \.self) { pattern in
                                Text(pattern.localizedName).tag(pattern)
                            }
                        }
                        .frame(maxWidth: 200)
                        .disabled(!store.hapticFeedbackEnabled)
                    }
                }

                Divider().padding(.leading, 12)
                HStack {
                    Text(L("Selecting a pattern plays it on the trackpad.", "选择震动样式时会立即在触控板上试震。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Reset to Defaults", "恢复默认")) { store.resetHapticAssignments() }
                        .disabled(!store.hapticFeedbackEnabled)
                }
                .padding(12)
            }
        }
    }

    // MARK: - Native Gesture Conflicts

    private var nativeGesturesCard: some View {
        GroupBox(label: Label(L("macOS Gesture Conflicts", "macOS 原生手势冲突"), systemImage: "exclamationmark.arrow.triangle.2.circlepath")) {
            VStack(alignment: .leading, spacing: 0) {
                SettingsRow(label: L("Auto-Disable", "自动关闭冲突")) {
                    Toggle(L("Turn off macOS gestures that collide with Glide gestures",
                             "自动关闭与 Glide 规则冲突的 macOS 原生手势"),
                           isOn: Binding(get: { store.autoDisableNativeGestures },
                                         set: store.updateAutoDisableNativeGestures))
                }

                if store.nativeConflicts.isEmpty {
                    Divider().padding(.leading, 12)
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(L("No conflicts — no active macOS gesture shares a trigger with your Glide gestures.",
                               "无冲突 — 当前没有启用中的 macOS 原生手势与你的 Glide 规则重叠。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                } else {
                    ForEach(store.nativeConflicts) { conflict in
                        Divider().padding(.leading, 12)
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(conflict.native.title)
                                    .font(.callout.weight(.medium))
                                Text(L("Collides with: \(conflict.glideTriggers.joined(separator: ", "))",
                                       "冲突规则：\(conflict.glideTriggers.joined(separator: "、"))"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                if !conflict.native.appliesWithoutLogout {
                                    Text(L("May need a log out & back in to fully take effect.",
                                           "可能需要注销并重新登录后才能完全生效。"))
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Button(L("Disable", "关闭")) { store.disableNativeConflict(conflict) }
                                .help(L("Turns the native macOS gesture off (restarts the Dock)",
                                        "关闭该 macOS 原生手势（会重启程序坞）"))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }

                    if store.nativeConflicts.count > 1 {
                        Divider().padding(.leading, 12)
                        HStack {
                            Spacer()
                            Button(L("Disable All Native Conflicts", "关闭全部冲突手势")) { store.disableAllNativeConflicts() }
                        }
                        .padding(12)
                    }
                }

                // ── Re-enable anything Glide turned off ──
                if !store.disabledNativeGestures.isEmpty {
                    Divider().padding(.leading, 12)
                    HStack {
                        Text(L("Disabled by Glide", "已被 Glide 关闭的原生手势"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if store.disabledNativeGestures.count > 1 {
                            Button(L("Re-enable All", "全部恢复")) { store.reEnableAllNativeGestures() }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                    ForEach(store.disabledNativeGestures) { gesture in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "slash.circle")
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                            Text(gesture.title)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L("Re-enable", "恢复启用")) { store.reEnableNativeGesture(gesture) }
                                .help(L("Restores the native macOS gesture to how it was before Glide disabled it",
                                        "恢复该 macOS 原生手势到被 Glide 关闭前的状态"))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }

    // MARK: - About

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var aboutCard: some View {
        GroupBox(label: Label(L("About", "关于"), systemImage: "info.circle")) {
            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Glide").font(.headline)
                            Text("v\(appVersion)").font(.caption.weight(.medium)).materialPill()
                        }
                        Text(L("Free and open source. Everything stays on your Mac.",
                               "免费开源，全部处理均在你的 Mac 本地运行。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Welcome Tour", "欢迎引导")) {
                        OnboardingController.shared.show()
                    }
                    Button("GitHub") {
                        NSWorkspace.shared.open(URL(string: "https://github.com/Vatsal057/Glide")!)
                    }
                }

                SquiggleDivider()

                updateRow
            }
            .padding(8)
        }
    }

    // MARK: - Updates

    private var updateRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                updateStatus
                Spacer()
                updateActions
            }

            if case .downloading(let fraction) = updater.state {
                // Indeterminate when GitHub didn't send a content length.
                if let fraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
        }
    }

    @ViewBuilder
    private var updateActions: some View {
        switch updater.state {
        case .available(let update):
            HStack(spacing: 8) {
                Button(L("Release Notes", "更新日志")) { NSWorkspace.shared.open(update.pageURL) }
                Button(update.canSelfInstall ? L("Download & Install", "下载并安装") : L("Download", "下载")) {
                    updater.downloadAndInstall(update)
                }
                .buttonStyle(.borderedProminent)
            }

        case .installed:
            Button(L("Relaunch Now", "立即重启")) { updater.relaunch() }
                .buttonStyle(.borderedProminent)

        case .manualInstall(let dmg, _):
            Button(L("Open Installer", "打开安装包")) { updater.revealDownload(dmg) }
                .buttonStyle(.borderedProminent)

        case .downloading, .installing:
            EmptyView()

        case .idle, .checking, .upToDate, .failed:
            Button(L("Check for Updates", "检查更新")) { updater.check() }
                .disabled(updater.state.isBusy)
        }
    }

    @ViewBuilder
    private var updateStatus: some View {
        switch updater.state {
        case .idle:
            EmptyView()

        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L("Checking…", "正在检查…")).font(.callout).foregroundStyle(.secondary)
            }

        case .upToDate:
            Label(L("You're on the latest version", "当前已是最新版本"), systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)

        case .available(let update):
            Label(L("Update available — \(update.tag)", "发现新版本 — \(update.tag)"), systemImage: "arrow.down.circle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.blue)
                .materialPill()
                .shimmer()

        case .downloading(let fraction):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(fraction.map { L("Downloading… \(Int($0 * 100))%", "正在下载… \(Int($0 * 100))%") } ?? L("Downloading…", "正在下载…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

        case .installing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L("Installing…", "正在安装…")).font(.callout).foregroundStyle(.secondary)
            }

        case .installed(let version):
            Label(L("Updated to v\(version) — relaunch to finish", "已更新到 v\(version) — 重启后生效"), systemImage: "checkmark.circle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.green)

        case .manualInstall(_, let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Stats Dashboard

    private var statsDashboard: some View {
        GroupBox(label: Label(L("Stats", "统计概览"), systemImage: "chart.bar")) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
                StatCard(
                    value: "\(store.rules.count)",
                    label: L("Total Gestures", "手势总数"),
                    icon: "hand.draw",
                    color: .blue
                )
                StatCard(
                    value: "\(store.rules.filter(\.isActive).count)",
                    label: L("Active Gestures", "生效手势"),
                    icon: "bolt",
                    color: .green
                )
                StatCard(
                    value: "\(store.diagnostics.configuredFingerCounts)",
                    label: L("Finger Sets Used", "已用指数组"),
                    icon: "hand.raised",
                    color: .purple
                )
                StatCard(
                    value: "\(store.diagnostics.openAppRulesMissingTarget)",
                    label: L("Missing Apps", "缺失目标应用"),
                    icon: "exclamationmark.triangle",
                    color: .orange
                )
                StatCard(
                    value: "\(store.rules.filter { $0.reciprocalEnabled && $0.direction.hasSpeed }.count)",
                    label: L("Reciprocal Pairs", "反向撤销规则"),
                    icon: "arrow.left.and.right",
                    color: .teal
                )
                StatCard(
                    value: "\(store.rules.filter { $0.modifierFilter != .any }.count)",
                    label: L("Modifier Gestures", "修饰键手势"),
                    icon: "command",
                    color: .indigo
                )
            }
            .padding(8)
        }
    }
}

// MARK: - Settings Row

struct SettingsRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .center) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 150, alignment: .trailing)
            content()
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - Stat Card

struct StatCard: View {
    let value: String
    let label: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)

            Text(value)
                .font(.title.bold())
                .monospacedDigit()

            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(color.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
