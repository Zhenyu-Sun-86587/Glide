import Combine
import SwiftUI
import ServiceManagement

struct GeneralTab: View {
    @EnvironmentObject var store: PreferencesStore
    @ObservedObject private var updater = UpdateChecker.shared

    @ViewState private var logActionFeedback: String?

    var body: some View {
        Form {
            permissionSection

            Section(L("Behavior", "通用行为")) {
                Picker(L("Language", "语言"), selection: Binding(get: { store.language }, set: store.updateLanguage)) {
                    ForEach(AppLanguage.allCases) { lang in Text(lang.displayName).tag(lang) }
                }

                Toggle(L("Launch Glide at login", "登录时启动 Glide"), isOn: Binding(get: { store.launchAtLoginEnabled }, set: store.updateLaunchAtLogin))
                Picker(selection: Binding(get: { store.windowTargetingMode == .focusedThenCursor }, set: { b in store.updateWindowTargetingMode(b ? .focusedThenCursor : .cursorThenFocused) })) {
                    Text(L("Focused window first", "优先使用焦点窗口")).tag(true)
                    Text(L("Window under pointer first", "优先使用指针下的窗口")).tag(false)
                } label: {
                    RowLabel(title: L("Window actions target", "窗口操作目标"), info: L("Which window snap, close, and minimize act on.", "选择窗口吸附、关闭、最小化等动作的目标。"))
                }
            }

            hapticsCard
            nativeGesturesCard
            backupSection
            aboutCard
            diagnosticsSection
            Section(L("Debug Logging", "调试日志")) {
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
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .onAppear {
            store.reload()
            updater.checkIfDue()
        }
        .onChange(of: store.configAlert) { _, alert in
            if alert != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    if store.configAlert == alert {
                        store.configAlert = nil
                    }
                }
            }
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

    // MARK: - Permission

    private var permissionSection: some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: store.accessibilityGranted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.title2)
                    .foregroundStyle(store.accessibilityGranted ? Color.accentColor : Color.orange)
                    .frame(width: 44, height: 44)
                    .background((store.accessibilityGranted ? Color.accentColor : Color.orange).opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(store.accessibilityGranted ? L("Glide has the access it needs", "Glide 已获得所需权限") : L("Glide needs Accessibility access", "Glide 需要辅助功能权限"))
                        .font(.title3.weight(.semibold))
                    Text(store.accessibilityGranted
                         ? L("Nothing leaves your Mac.", "手势数据仅在本机处理。")
                         : L("Turn Glide on in System Settings.", "请前往系统设置启用 Glide。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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
            .padding(.vertical, 6)
        }
    }

    // MARK: - Haptics

    private var hapticsCard: some View {
        Section {
            Toggle(isOn: Binding(get: { store.hapticFeedbackEnabled }, set: store.updateHapticFeedback)) {
                RowLabel(title: L("Haptic feedback", "触感反馈"), info: L("A tap on the trackpad when Glide recognizes a gesture. Set each gesture's haptic and intensity in Tuning, or in the gesture itself.", "识别到手势时，触控板会轻震。可在“调校”或具体手势中设置触感与力度。"))
            }

            if store.hapticFeedbackEnabled {
                DisclosureGroup(L("Action and App Switcher haptics", "动作和应用切换器触感")) {
                    ForEach(HapticEvent.allCases, id: \.self) { event in
                        HapticRow(
                            title: event.localizedName,
                            pattern: Binding(
                                get: { store.hapticAssignments[event] ?? event.defaultPattern },
                                set: { if let p = $0 { store.updateHapticPattern(p, for: event) } }),
                            level: Binding(
                                get: { store.hapticLevel(for: event.rawValue) },
                                set: { store.updateHapticLevel($0, for: event.rawValue) }),
                            resolved: { store.hapticAssignments[event] ?? event.defaultPattern })
                    }
                    HStack {
                        Spacer()
                        Button(L("Reset Haptics", "重置触感")) { store.resetHapticAssignments() }
                    }
                }
            }
        } header: {
            Text(L("Haptics", "触感反馈"))
        }
    }

    // MARK: - Native Gesture Conflicts

    private var nativeGesturesCard: some View {
        Section(L("macOS Gesture Conflicts", "macOS 原生手势冲突")) {
                Toggle(isOn: Binding(get: { store.autoDisableNativeGestures },
                                     set: store.updateAutoDisableNativeGestures)) {
                    RowLabel(title: L("Turn off clashing macOS gestures", "关闭冲突的 macOS 手势"),
                             info: L("When a built-in macOS gesture shares a trigger with one of yours.", "系统手势与自定义手势使用同一触发方式时，自动停用冲突的系统手势。"))
                }

                if store.nativeConflicts.isEmpty {
                    StatusLabel(text: L("No conflicts — no macOS gesture shares a trigger with yours.", "没有与自定义手势冲突的 macOS 手势。"), kind: .ok)
                } else {
                    ForEach(store.nativeConflicts) { conflict in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(conflict.native.title)
                                    .font(.callout.weight(.medium))
                                Text("Collides with: \(conflict.glideTriggers.joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                if !conflict.native.appliesWithoutLogout {
                                    Text(L("May need a log out & back in to fully take effect.", "可能需要注销并重新登录后才能完全生效。"))
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Button(L("Disable", "关闭")) { store.disableNativeConflict(conflict) }
                                .help(L("Turns the native macOS gesture off (restarts the Dock)", "关闭该 macOS 原生手势（会重启程序坞）"))
                        }
                    }

                    if store.nativeConflicts.count > 1 {
                        HStack {
                            Spacer()
                            Button(L("Disable All Conflicts", "停用所有冲突手势")) { store.disableAllNativeConflicts() }
                        }
                    }
                }

                // ── Re-enable anything Glide turned off ──
                if !store.disabledNativeGestures.isEmpty {
                    HStack {
                        Text(L("Turned off by Glide", "已由 Glide 关闭"))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if store.disabledNativeGestures.count > 1 {
                            Button(L("Re-enable All", "全部恢复")) { store.reEnableAllNativeGestures() }
                        }
                    }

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
                                .help(L("Restores the native macOS gesture to how it was before Glide disabled it", "恢复该 macOS 原生手势到被 Glide 关闭前的状态"))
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
        Section(L("About", "关于")) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Glide").font(.headline)
                            Text("v\(appVersion)").font(.caption.weight(.medium)).materialPill()
                        }
                        Text(L("Free and open source. Everything stays on your Mac.", "免费开源，全部处理均在你的 Mac 本地运行。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Welcome Tour", "欢迎引导")) {
                        OnboardingController.shared.show()
                    }
                    Button("GitHub") {
                        NSWorkspace.shared.open(URL(string: "https://github.com/Zhenyu-Sun-86587/Glide")!)
                    }
                }
                .padding(.vertical, 4)

                updateRow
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
            StatusLabel(text: L("You're on the latest version", "当前已是最新版本"), kind: .ok)

        case .available(let update):
            Label(L("Update available — \(update.tag)", "发现新版本 — \(update.tag)"), systemImage: "arrow.down.circle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .materialPill()
                .shimmer(active: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)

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
            StatusLabel(text: L("Updated to v\(version) — relaunch to finish", "已更新到 v\(version) — 重启后生效"), kind: .ok)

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

    // MARK: - Diagnostics

    private var diagnosticsSection: some View {
        Section {
            DisclosureGroup(L("Gesture statistics", "手势统计")) {
                statRow(L("Total gestures", "手势总数"), "\(store.rules.count)")
                statRow(L("Active gestures", "已启用的手势"), "\(store.rules.filter(\.isActive).count)")
                statRow(L("Finger counts in use", "已配置的手指数"), "\(store.diagnostics.configuredFingerCounts)")
                statRow(L("Open App gestures missing an app", "未指定目标的打开应用手势"), "\(store.diagnostics.openAppRulesMissingTarget)",
                        warn: store.diagnostics.openAppRulesMissingTarget > 0)
                statRow(L("Reverse-undo pairs", "反向撤销组合"), "\(store.rules.filter { $0.reciprocalEnabled && $0.direction.hasSpeed }.count)")
                statRow(L("Gestures needing a modifier key", "需要修饰键的手势"), "\(store.rules.filter { $0.modifierFilter != .any }.count)")
            }
        } header: {
            Text(L("Diagnostics", "诊断"))
        }
    }

    private func statRow(_ label: String, _ value: String, warn: Bool = false) -> some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                if warn {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel(L("Needs attention", "需要处理"))
                }
                Text(value).monospacedDigit()
            }
        }
    }

    // MARK: - Backup

    private var configPath: String {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return support.appendingPathComponent("Glide/config.yaml").path
    }

    private var backupSection: some View {
        Section {
            LabeledContent {
                Button(L("Show in Finder", "在访达中显示")) { openConfigFolder() }
            } label: {
                RowLabel(title: L("Configuration file", "配置文件"), caption: configPath)
                    .textSelection(.enabled)
            }

            if let alert = store.configAlert {
                switch alert {
                case .exportSuccess(let path):
                    StatusLabel(text: L("Exported to \(path)", "已导出至 \(path)"), kind: .ok)
                case .importSuccess:
                    StatusLabel(text: L("Configuration imported.", "已导入配置。"), kind: .ok)
                case .error(let msg):
                    StatusLabel(text: msg, kind: .warning)
                }
            }

            HStack {
                Button(L("Export…", "导出…")) { store.exportConfig() }
                    .help(L("Save your gestures and settings as a .yaml file", "将手势和设置保存为 YAML 文件"))
                Button(L("Import…", "导入…")) { store.importConfig() }
                    .help(L("Replace your gestures and settings with a saved .yaml file", "用已保存的 YAML 文件替换手势和设置"))
                Spacer()
                Button(L("Reset Gestures…", "重置手势…"), role: .destructive) { confirmReset() }
            }
        } header: {
            Text(L("Backup", "备份"))
        }
    }

    private func confirmReset() {
        let alert = NSAlert()
        alert.messageText = L("Reset to Default Gestures?", "确定恢复默认手势？")
        alert.informativeText = L("This will replace all your gestures with the built-in defaults. This cannot be undone.", "这会用内置默认规则替换你当前的所有手势，且无法撤销。")
        alert.addButton(withTitle: L("Reset", "重置"))
        alert.addButton(withTitle: L("Cancel", "取消"))
        alert.alertStyle = .warning
        if alert.runModal() == .alertFirstButtonReturn {
            store.resetRules()
        }
    }

    private func openConfigFolder() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let glideDir = support.appendingPathComponent("Glide")
        try? FileManager.default.createDirectory(at: glideDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(glideDir)
    }
}
