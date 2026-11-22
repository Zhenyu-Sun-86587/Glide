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
    @State private var screenCaptureGranted = CGPreflightScreenCaptureAccess()

    var body: some View {
        let _ = store.language
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerCard

                if store.appSwitcher.enabled {
                    HStack(alignment: .top, spacing: 18) {
                        // Left Column: Mode Presentation & Visual Preview
                        VStack(alignment: .leading, spacing: 18) {
                            if store.appSwitcher.style == .newer {
                                overlayPreview
                                presentationSection
                            } else {
                                legacyNotice
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                        // Right Column: Tuning & Behavior Controls
                        VStack(alignment: .leading, spacing: 18) {
                            behaviorSection
                            movementSection
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeInOut(duration: 0.2), value: store.appSwitcher.style)
            .animation(.easeInOut(duration: 0.2), value: store.appSwitcher.enabled)
        }
        .onAppear { screenCaptureGranted = CGPreflightScreenCaptureAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenCaptureGranted = CGPreflightScreenCaptureAccess()
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "rectangle.3.group.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    Text(L("App Switcher", "应用切换器"))
                        .font(.title2.weight(.semibold))
                    Text(headerSubtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                Text(store.appSwitcher.enabled ? L("On", "已开启") : L("Off", "已关闭"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(store.appSwitcher.enabled ? .green : .secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: Capsule(style: .continuous))

                Toggle(L("Enable App Switcher", "启用应用切换器"), isOn: enabledBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel(L("Enable App Switcher", "启用应用切换器"))
            }

            if store.appSwitcher.enabled {
                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(L("Switcher Mode", "切换器样式"), systemImage: "square.on.square.squareshape.controlhandles")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                    }

                    Picker(L("Switcher Style", "切换器样式"), selection: switcherBinding(\.style)) {
                        ForEach(AppSwitcherStyle.allCases) { style in
                            Text(style.localizedName).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Text(store.appSwitcher.style == .newer
                         ? L("Newer mode presents Glide's visual Liquid Glass app switcher overlay with window previews and vertical window selection decks.",
                             "新版模式展示 Glide 可视化液态玻璃切换浮层，支持窗口预览与上下选择窗口。")
                         : L("Legacy mode uses macOS's native Command+Tab keyboard shortcuts approach directly during trackpad swipes.",
                             "传统模式直接将轻扫映射为系统原生 Command+Tab 切换。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
        .padding(16)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
        }
    }

    private var overlayPreview: some View {
        let violet = Color(red: 148 / 255, green: 129 / 255, blue: 201 / 255)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "drop.fill")
                    .foregroundStyle(violet)
                Text(L("Liquid Glass Overlay Preview", "液态玻璃浮层预览"))
                    .font(.callout.weight(.semibold))
                Spacer()
                Text(L("← → apps · ↑ ↓ windows", "← → 选应用 · ↑ ↓ 选窗口"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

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
            .padding(14)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("Example app switcher with Notes selected and a two-window deck", "应用切换器示意图"))
        }
        .background(.quinary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        }
    }

    private func previewApp(name: String, symbol: String, selected: Bool) -> some View {
        let violet = Color(red: 148 / 255, green: 129 / 255, blue: 201 / 255)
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
                    .font(.system(size: 24, weight: .medium))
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
        let violet = Color(red: 148 / 255, green: 129 / 255, blue: 201 / 255)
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
            return L("Swipe left or right to choose an app, then up or down to choose one of its windows. Release to open it.",
                     "三指左右轻扫选择应用，上下轻扫选择该应用的窗口，松手即切换。")
        case .legacy:
            return L("Swipe left or right to cycle through running apps using macOS native Command+Tab keyboard shortcuts.",
                     "三指左右轻扫通过系统原生 Command+Tab 在运行中的应用间切换。")
        }
    }

    private var presentationSection: some View {
        TuningSection(title: L("Presentation", "界面显示"), icon: "macwindow.on.rectangle") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: screenCaptureGranted ? "macwindow.on.rectangle" : "app.dashed")
                        .foregroundStyle(screenCaptureGranted ? Color.accentColor : Color.secondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(screenCaptureGranted
                             ? L("Window previews are ready", "窗口预览已就绪")
                             : L("Using app icons", "当前仅显示应用图标"))
                            .font(.subheadline.weight(.semibold))
                        Text(screenCaptureGranted
                             ? L("Glide shows a preview for each selectable window on the current Space as you move through apps.",
                                 "切换应用时将显示当前桌面空间中各窗口的缩略图预览。")
                             : L("The switcher works without Screen Recording. Grant access if you also want window previews.",
                                 "无需“屏幕录制”权限即可切换应用；如需窗口缩略图预览，请授予该权限。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if !screenCaptureGranted {
                        Button(L("Open Privacy Settings", "打开隐私设置")) { openScreenRecordingSettings() }
                            .controlSize(.small)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Toggle(L("Animate selection", "启用选中过渡动画"), isOn: switcherBinding(\.animationsEnabled))
                    Text(L("Springy transitions as you move between apps and windows. Off by default for the lightest, most battery-friendly switcher.",
                           "在应用和窗口间切换时显示弹性动画。默认关闭以保持最低 CPU 占用与更佳续航。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                Label(L("If the custom panel cannot open, Glide falls back to the native macOS switcher.",
                        "若自定义浮层无法显示，Glide 会自动回退到 macOS 原生切换器。"),
                      systemImage: "checkmark.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
        }
    }

    private var legacyNotice: some View {
        TuningSection(title: L("Presentation", "界面显示"), icon: "keyboard") {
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

                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("macOS System Switcher Integration", "集成 macOS 原生切换器"))
                            .font(.subheadline.weight(.semibold))
                        Text(L("Swiping converts trackpad gestures directly into Command+Tab events. The native macOS HUD handles app selection.",
                               "轻扫手势会直接转换为 Command+Tab 事件，由系统原生切换栏完成选择。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider()

                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                    Text(L("Zero screen recording permissions required. Compatible with all macOS versions.",
                           "无需屏幕录制权限，兼容所有 macOS 版本。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
    }

    private var behaviorSection: some View {
        TuningSection(title: L("Behavior", "行为设置"), icon: "gearshape") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L("Restore minimized windows in native fallback", "原生回退模式下自动还原最小化窗口"),
                       isOn: switcherBinding(\.restoreMinimizedOnCommit))
                Text(L("The custom switcher always restores only the minimized window you select. This option applies when Glide falls back to macOS’s native switcher.",
                       "自定义浮层仅会还原你选中的最小化窗口；此选项用于系统原生切换器回退时。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
        }
    }

    private var movementSection: some View {
        TuningSection(title: L("Movement", "步进灵敏度"), icon: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 12) {
                SliderRow(
                    label: L("Step Distance", "步进距离"),
                    value: tuningBinding(\.appSwitcherStepThreshold),
                    range: 0.001...0.01,
                    format: "%.3f",
                    hint: L("How far your fingers travel before the selection moves one app.", "手指滑动多远切换至下一个应用。")
                )
                Divider()
                SliderRow(
                    label: L("Step Delay", "步进间隔"),
                    value: tuningBinding(\.appSwitcherDebounce),
                    range: 0.05...0.5,
                    format: "%.2f s",
                    hint: L("The shortest pause between selection changes.", "连续切换选中项之间的最短停顿时间。")
                )
            }
            .padding(12)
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
