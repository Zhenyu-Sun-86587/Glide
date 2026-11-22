import SwiftUI

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - EdgeControlsTab
//
// Interactive preferences tab for Trackpad Edge Controls.
// Features an interactive trackpad diagram and per-edge action pickers.
// ─────────────────────────────────────────────────────────────────────────────

struct EdgeControlsTab: View {
    @EnvironmentObject var store: PreferencesStore
    @ObservedObject private var controller = EdgeControlsController.shared
    @State private var selectedEdge: TrackpadPhysicalEdge = .right

    private var settings: EdgeControlsSettings { store.edgeControls }

    var body: some View {
        let _ = store.language
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                introCard

                if settings.enabled {
                    diagramCard
                    edgeAssignmentsCard
                    tuningCard

                    if settings.usesScroll {
                        scrollCard
                    }

                    HStack {
                        Spacer()
                        Button(L("Reset Edge Controls to Defaults", "恢复边缘控制默认设置")) {
                            withAnimation { store.resetEdgeControls() }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding()
            .animation(.easeInOut(duration: 0.2), value: settings.enabled)
        }
    }

    // MARK: - Intro Card

    private var introCard: some View {
        TuningSection(title: L("Edge Controls", "边缘控制"), icon: "rectangle.inset.filled") {
            Toggle(L("Enable trackpad edge sliding controls", "启用触控板边缘滑动控制"), isOn: Binding(
                get: { settings.enabled },
                set: { val in store.updateEdgeControls { $0.enabled = val } }
            ))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            explainer(L("Slide a single finger along any outer edge of your trackpad to smoothly adjust volume, display brightness, scroll the window under the cursor, or scrub through open apps.\n\nThe pointer holds still once an edge gesture takes over, and ordinary cursor movement near the rim is left alone until you clearly commit to sliding along it.\n\nVolume and brightness use the native macOS bezel overlays with zero idle CPU overhead.",
                        "单指沿触控板任意外边缘滑动，即可平滑调节音量、屏幕亮度、滚动指针下窗口或切换应用。\n\n边缘控制接管时会冻结光标位置；若只是靠近边缘正常移动光标则不会被误触发。"))
        }
    }

    // MARK: - Interactive Trackpad Diagram Card

    private var diagramCard: some View {
        TuningSection(title: L("Trackpad Surface", "触控板示意图"), icon: "aspectratio") {
            VStack(spacing: 12) {
                Text(L("Click an edge or slide on your trackpad to highlight it:", "点击下方边缘或在触控板上滑动以高亮对应边："))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                InteractiveEdgeDiagram(
                    settings: settings,
                    selectedEdge: $selectedEdge,
                    activeEdge: controller.activeEdge
                )
                .frame(height: 180)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
    }

    // MARK: - Edge Assignments Card

    private var edgeAssignmentsCard: some View {
        TuningSection(title: L("Edge Actions", "各边缘动作"), icon: "slider.horizontal.below.rectangle") {
            VStack(spacing: 0) {
                edgeRow(for: .top, action: binding(\.topEdge))
                Divider().padding(.leading, 36)
                edgeRow(for: .bottom, action: binding(\.bottomEdge))
                Divider().padding(.leading, 36)
                edgeRow(for: .left, action: binding(\.leftEdge))
                Divider().padding(.leading, 36)
                edgeRow(for: .right, action: binding(\.rightEdge))
            }
        }
    }

    private func edgeRow(for edge: TrackpadPhysicalEdge, action: Binding<EdgeAction>) -> some View {
        let isSelected = selectedEdge == edge
        let isActive = controller.activeEdge == edge

        return HStack(spacing: 12) {
            Image(systemName: action.wrappedValue.iconName)
                .foregroundColor(action.wrappedValue == .none ? .secondary : .accentColor)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(edge.localizedName)
                        .font(.body)
                        .fontWeight(isSelected ? .semibold : .regular)

                    if isActive {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 7, height: 7)
                        Text(L("Active", "触发中"))
                            .font(.caption2)
                            .foregroundColor(.green)
                    }
                }
                Text(edge.isHorizontal
                     ? L("Slide horizontally (left ⇄ right)", "水平滑动（左 ⇄ 右）")
                     : L("Slide vertically (up ⇄ down)", "垂直滑动（上 ⇄ 下）"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Picker("", selection: action) {
                ForEach(EdgeAction.allCases) { item in
                    Label(item.localizedName, systemImage: item.iconName)
                        .tag(item)
                }
            }
            .labelsHidden()
            .frame(width: 210)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isSelected ? Color.accentColor.opacity(0.08) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            selectedEdge = edge
        }
    }

    // MARK: - Tuning Card

    private var tuningCard: some View {
        TuningSection(title: L("Sensitivity & Margin", "灵敏度与边缘宽度"), icon: "ruler") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L("Edge Margin Depth", "边缘感应宽度"))
                            .font(.body)
                        Spacer()
                        Text("\(String(format: "%.1f", settings.marginMm)) mm")
                            .font(.body.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { settings.marginMm },
                            set: { val in store.updateEdgeControls { $0.marginMm = val } }
                        ),
                        in: EdgeControlsSettings.marginMmRange,
                        step: 0.5
                    )
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)

                explainer(L("How far inward from each physical edge a swipe can begin. Drifting past it before the gesture takes over hands control straight back to normal cursor motion.\n\nOnce a gesture has taken over it gets 10 mm more room than this, so ordinary finger wander partway through a slide doesn't drop it.",
                            "从触控板物理外沿向内多少毫米可触发边缘滑动。接管后会额外放宽 10 mm，避免滑动途中轻易断触。"))

                Divider().padding(.horizontal, 12)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L("Activation Travel", "激活滑动距离"))
                            .font(.body)
                        Spacer()
                        Text("\(String(format: "%.1f", settings.activationTravelMm)) mm")
                            .font(.body.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { settings.activationTravelMm },
                            set: { val in store.updateEdgeControls { $0.activationTravelMm = val } }
                        ),
                        in: EdgeControlsSettings.activationTravelMmRange,
                        step: 0.5
                    )
                }
                .padding(.horizontal, 12)

                explainer(L("How far you must slide along an edge before it takes over. Raise it if edge controls fire while you are just moving the pointer near the rim, lower it if they feel slow to engage.",
                            "沿边缘滑动多远才正式接管。若靠近边缘移动光标容易误触，请调大此值。"))
            }
            .padding(.bottom, 6)
        }
    }

    // MARK: - Scroll Card

    private var scrollCard: some View {
        TuningSection(title: L("Edge Scrolling", "边缘滚动"), icon: "arrow.up.arrow.down") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L("Scroll Speed", "滚动速度"))
                            .font(.body)
                        Spacer()
                        Text("\(String(format: "%.0f", settings.scrollSpeed)) pt/mm")
                            .font(.body.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { settings.scrollSpeed },
                            set: { val in store.updateEdgeControls { $0.scrollSpeed = val } }
                        ),
                        in: EdgeControlsSettings.scrollSpeedRange,
                        step: 1
                    )
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)

                explainer(L("How much the page moves for each millimetre your finger travels along the edge. Lower is more precise, higher covers a long document in one slide.",
                            "手指沿边缘每滑动 1 毫米对应的页面滚动点数。"))

                Divider().padding(.horizontal, 12)

                Toggle(L("Glide after lifting your finger", "松手后惯性滑行"), isOn: binding(\.scrollMomentum))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                explainer(settings.scrollMomentum
                          ? L("A flick keeps scrolling and coasts to a stop, the way two-finger scrolling does.", "快速轻扫后保留惯性减速滚动。")
                          : L("Scrolling stops the moment you lift, for tighter control over exactly where you land.", "抬起手指立即停止，定位更精准。"))

                Divider().padding(.horizontal, 12)

                Toggle(L("Reverse scroll direction", "反转滚动方向"), isOn: binding(\.invertScroll))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                explainer(settings.invertScroll
                          ? L("Sliding up a side edge, or right along a top or bottom edge, moves up the page — the scrollbar convention.", "向上/向右滑动使页面向上滚动（滚动条方向）。")
                          : L("Sliding up a side edge, or right along a top or bottom edge, moves down the page, matching the system's natural scrolling.", "向上/向右滑动使页面向下滚动（自然滚动方向）。"))

                explainer(L("Every edge scrolls vertically, including the top and bottom. The pointer holds still while you scroll, so it always lands on the window it started over.",
                            "四条边缘均驱动垂直滚动，且滚动期间指针保持静止。"))
                    .padding(.bottom, 2)
            }
            .padding(.bottom, 6)
        }
    }

    // MARK: - Helpers

    private func binding<T>(_ keyPath: WritableKeyPath<EdgeControlsSettings, T>) -> Binding<T> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { val in store.updateEdgeControls { $0[keyPath: keyPath] = val } }
        )
    }

    private func explainer(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundColor(.secondary)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Interactive Trackpad Diagram
// ─────────────────────────────────────────────────────────────────────────────

private struct InteractiveEdgeDiagram: View {
    let settings: EdgeControlsSettings
    @Binding var selectedEdge: TrackpadPhysicalEdge
    let activeEdge: TrackpadPhysicalEdge?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack {
                // Pad surface background
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 1.5)
                    )

                // Top Edge Strip
                edgeStrip(edge: .top, action: settings.topEdge, rect: CGRect(x: 24, y: 4, width: w - 48, height: 26))

                // Bottom Edge Strip
                edgeStrip(edge: .bottom, action: settings.bottomEdge, rect: CGRect(x: 24, y: h - 30, width: w - 48, height: 26))

                // Left Edge Strip
                edgeStrip(edge: .left, action: settings.leftEdge, rect: CGRect(x: 4, y: 4, width: 26, height: h - 8))

                // Right Edge Strip
                edgeStrip(edge: .right, action: settings.rightEdge, rect: CGRect(x: w - 30, y: 4, width: 26, height: h - 8))

                // Trackpad center label
                VStack(spacing: 4) {
                    Image(systemName: "hand.point.up.fill")
                        .font(.system(size: 20))
                        .foregroundColor(.secondary.opacity(0.5))
                    Text(L("Standard Cursor Area", "常规光标操作区"))
                        .font(.caption2)
                        .foregroundColor(.secondary.opacity(0.6))
                }
            }
        }
    }

    private func edgeStrip(edge: TrackpadPhysicalEdge, action: EdgeAction, rect: CGRect) -> some View {
        let isSelected = selectedEdge == edge
        let isActive = activeEdge == edge
        let isConfigured = action != .none

        let fillColor: Color = {
            if isActive { return Color.green.opacity(0.35) }
            if isSelected { return Color.accentColor.opacity(0.25) }
            if isConfigured { return Color.accentColor.opacity(0.12) }
            return Color.secondary.opacity(0.08)
        }()

        let strokeColor: Color = {
            if isActive { return Color.green }
            if isSelected { return Color.accentColor }
            if isConfigured { return Color.accentColor.opacity(0.4) }
            return Color.clear
        }()

        return RoundedRectangle(cornerRadius: 8)
            .fill(fillColor)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(strokeColor, lineWidth: (isActive || isSelected) ? 2 : 1)
            )
            .overlay(
                HStack(spacing: 4) {
                    if isConfigured {
                        Image(systemName: action.iconName)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(isActive ? .green : (isSelected ? .accentColor : .primary.opacity(0.7)))
                    }
                }
            )
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.15)) {
                    selectedEdge = edge
                }
            }
    }
}
