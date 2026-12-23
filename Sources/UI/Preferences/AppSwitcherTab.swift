import SwiftUI
import CoreGraphics

private struct AppSwitcherPreviewDeckShape: Shape {
    func path(in rect: CGRect) -> Path {
        let neckWidth: CGFloat = 16
        let neckHeight: CGFloat = 14
        let radius: CGFloat = 18
        let midX = rect.midX
        var path = Path()

        path.move(to: CGPoint(x: midX - neckWidth / 2, y: rect.minY))
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + neckHeight + radius),
            control1: CGPoint(x: midX + neckWidth / 2, y: rect.minY),
            control2: CGPoint(x: rect.maxX, y: rect.minY + neckHeight)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addArc(
            center: CGPoint(x: rect.maxX - radius, y: rect.maxY - radius),
            radius: radius,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addArc(
            center: CGPoint(x: rect.minX + radius, y: rect.maxY - radius),
            radius: radius,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + neckHeight + radius))
        path.addCurve(
            to: CGPoint(x: midX - neckWidth / 2, y: rect.minY),
            control1: CGPoint(x: rect.minX, y: rect.minY + neckHeight),
            control2: CGPoint(x: midX - neckWidth / 2, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

struct AppSwitcherTab: View {
    @EnvironmentObject var store: PreferencesStore
    @ViewState private var screenCaptureGranted = CGPreflightScreenCaptureAccess()

    var body: some View {
        PreferencesPage(symbol: "rectangle.2.swap",
                        title: L("App Switcher", "应用切换器"),
                        summary: headerSubtitle,
                        isOn: enabledBinding) {
            Section {
                Picker(selection: switcherBinding(\.style)) {
                    ForEach(AppSwitcherStyle.allCases) { style in
                        Text(style.localizedName).tag(style)
                    }
                } label: {
                    RowLabel(title: L("Style", "样式"), info: L("Newer: Glide's own switcher, with window previews and each app's windows stacked below.\n\nLegacy: swipes send ⌘Tab and macOS draws its own switcher.\n\nIf Glide's panel can't open, it falls back to the macOS switcher.", "新版切换器显示窗口预览，并在每个应用下方列出窗口。\n\n传统模式通过 ⌘Tab 使用系统切换器。\n\n如果 Glide 面板无法打开，将自动使用系统切换器。"))
                }
                .pickerStyle(.segmented)
            }

            if store.appSwitcher.style == .newer {
                Section { overlayPreview }
                presentationSection
            } else {
                legacyNotice
            }
            behaviorSection
            movementSection
        }
        .onAppear { screenCaptureGranted = CGPreflightScreenCaptureAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenCaptureGranted = CGPreflightScreenCaptureAccess()
        }
    }

    private var overlayPreview: some View {
        let violet = Color.accentColor
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(L("Preview", "试震"))
                    .font(.headline)
                Spacer()
                Text(L("← → apps · ↑ ↓ windows", "← → 选应用 · ↑ ↓ 选窗口"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    previewApp(name: L("Mail", "邮件"), symbol: "envelope.fill", selected: false)
                    previewApp(name: L("Notes", "备忘录"), symbol: "note.text", selected: true)
                    previewApp(name: "Safari", symbol: "safari.fill", selected: false)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                }

                VStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: "note.text")
                            .foregroundStyle(violet)
                        Text(L("Notes", "备忘录"))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text(L("• 2 windows", "• 2 个窗口"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ZStack(alignment: .top) {
                        previewWindow(title: L("Quick Notes", "快速备忘录"), selected: false)
                            .scaleEffect(0.92)
                            .offset(y: 18)
                        previewWindow(title: L("Project Notes", "项目笔记"), selected: true)
                    }
                    .frame(height: 108)
                }
                .padding(.top, 21)
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
                .background(.regularMaterial, in: AppSwitcherPreviewDeckShape())
                .frame(width: 220)
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("Example app switcher with Notes selected and a two-window deck", "应用切换器示意图"))
        }
    }

    private func previewApp(name: String, symbol: String, selected: Bool) -> some View {
        let violet = Color.accentColor
        return VStack(spacing: 4) {
            ZStack {
                if selected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(violet.opacity(0.18))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(violet, lineWidth: 2.5)
                        }
                }
                Image(systemName: symbol)
                    .font(.title.weight(.medium))
                    .foregroundStyle(selected ? violet : Color.secondary)
            }
            .frame(width: 52, height: 48)

            Text(name)
                .font(.caption2.weight(selected ? .bold : .medium))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 64)
        }
    }

    private func previewWindow(title: String, selected: Bool) -> some View {
        let violet = Color.accentColor
        return VStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.07))
                .frame(width: 142, height: 58)
                .overlay {
                    Image(systemName: "text.alignleft")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            Text(title)
                .font(.caption2.weight(selected ? .semibold : .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 142)
        }
        .padding(7)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(selected ? violet : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1)
        }
    }
    private var headerSubtitle: String {
        switch store.appSwitcher.style {
        case .newer:
            return L("Swipe to pick an app, then a window.", "滑动选择应用，再选择窗口。")
        case .legacy:
            return L("Swipe to cycle apps with ⌘Tab.", "滑动通过 ⌘Tab 切换应用。")
        }
    }

    private var presentationSection: some View {
        Section(L("Presentation", "界面显示")) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: screenCaptureGranted ? "macwindow.on.rectangle" : "app.dashed")
                        .foregroundStyle(screenCaptureGranted ? Color.accentColor : Color.secondary)
                        .frame(width: 20)
                    RowLabel(title: screenCaptureGranted ? L("Window previews are on", "已开启窗口预览") : L("Showing app icons", "正在显示应用图标"),
                             info: screenCaptureGranted
                                ? L("Each window on the current Space gets a live preview.", "实时预览当前空间中的各个窗口。")
                                : L("Allow Screen Recording to see window previews. The switcher works fine without it.", "允许录屏权限即可预览窗口。没有权限也能正常切换应用。"))
                    Spacer(minLength: 8)
                    if !screenCaptureGranted {
                        Button(L("Open Privacy Settings", "打开隐私设置")) { openScreenRecordingSettings() }
                    }
                }

                Toggle(isOn: switcherBinding(\.animationsEnabled)) {
                    RowLabel(title: L("Animate selection", "启用选中过渡动画"),
                             info: L("Uses about twice the CPU while you swipe. Leave off for the lightest switcher.", "滑动时的 CPU 占用约为关闭时的两倍。"))
                }

        }
    }

    private var legacyNotice: some View {
        Section(L("Presentation", "界面显示")) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        keyCapView(symbol: "command", label: "Cmd")
                        Text("+")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        keyCapView(symbol: "arrow.right.to.line", label: "Tab")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                    }

                    RowLabel(title: "Native macOS switcher", caption: L("macOS draws the switcher.", "系统负责显示切换器。"))
                }

                StatusLabel(text: L("No Screen Recording needed.", "无需录屏权限。"), kind: .ok)
            }
            .padding(.vertical, 4)
        }
    }

    private var behaviorSection: some View {
        Section(L("Behavior", "通用行为")) {
            Toggle(isOn: switcherBinding(\.restoreMinimizedOnCommit)) {
                RowLabel(title: L("Restore minimized windows in fallback", "使用备用切换器时恢复最小化的窗口"),
                         info: L("Glide\'s switcher always restores just the window you pick. This is for when it falls back to the macOS switcher.", "Glide 自带的切换器只恢复选中的窗口。此设置仅用于系统切换器。"))
            }
        }
    }

    private var movementSection: some View {
        Section(L("Movement", "步进灵敏度")) {
                SliderRow(
                    label: L("Step Distance", "步进距离"),
                    value: tuningBinding(\.appSwitcherStepThreshold),
                    range: 0.001...0.01,
                    format: "%.3f",
                    info: L("How far your fingers travel before the selection moves one app.", "手指滑动多远切换至下一个应用。")
                )
                SliderRow(
                    label: L("Step Delay", "步进间隔"),
                    value: tuningBinding(\.appSwitcherDebounce),
                    range: 0.05...0.5,
                    format: "%.2f s",
                    info: L("The shortest pause between selection changes.", "连续切换选中项之间的最短停顿时间。")
                )
        }
    }

    private func keyCapView(symbol: String, label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
            Text(label)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.primary.opacity(0.15), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.06), radius: 1, x: 0, y: 1)
    }

    private func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { store.appSwitcher.enabled },
            set: { newValue in store.updateAppSwitcher { $0.enabled = newValue } }
        )
    }

    private func switcherBinding<T>(_ keyPath: WritableKeyPath<AppSwitcherSettings, T>) -> Binding<T> {
        Binding(
            get: { store.appSwitcher[keyPath: keyPath] },
            set: { newValue in store.updateAppSwitcher { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func tuningBinding<T>(_ keyPath: WritableKeyPath<GestureTuning, T>) -> Binding<T> {
        Binding(
            get: { store.tuning[keyPath: keyPath] },
            set: { newValue in store.updateTuning { $0[keyPath: keyPath] = newValue } }
        )
    }
}