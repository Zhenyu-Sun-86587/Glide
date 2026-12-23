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
    @ViewState private var selectedEdge: TrackpadPhysicalEdge = .right

    private var settings: EdgeControlsSettings { store.edgeControls }

    var body: some View {
        PreferencesPage(symbol: "rectangle.inset.filled",
                        title: L("Edge Controls", "边缘控制"),
                        summary: L("Slide along the rim for volume, brightness, and more.", "沿边缘滑动即可调节音量、亮度等。"),
                        isOn: binding(\.enabled)) {
            diagramCard
            edgeAssignmentsCard
            tuningCard
            if settings.usesScroll {
                scrollCard
            }
            ResetSection(title: L("Reset Edge Controls to Defaults", "恢复边缘控制默认设置")) { store.resetEdgeControls() }
        }
        .animation(.easeOut(duration: 0.2), value: settings.enabled)
    }

    // MARK: - Interactive Trackpad Diagram Card

    private var diagramCard: some View {
        Section {
            InteractiveEdgeDiagram(
                settings: settings,
                selectedEdge: $selectedEdge,
                activeEdge: controller.activeEdge
            )
            .frame(height: 200)
            .padding(.vertical, 6)
        }
    }

    // MARK: - Edge Assignments Card

    private var edgeAssignmentsCard: some View {
        Section(L("Edge Actions", "各边缘动作")) {
                edgeSection(
                    for: .top,
                    isSplit: binding(\.splitTop),
                    primaryAction: binding(\.topEdge),
                    secondaryAction: binding(\.topEdgeSecondary)
                )
                edgeSection(
                    for: .bottom,
                    isSplit: binding(\.splitBottom),
                    primaryAction: binding(\.bottomEdge),
                    secondaryAction: binding(\.bottomEdgeSecondary)
                )
                edgeSection(
                    for: .left,
                    isSplit: binding(\.splitLeft),
                    primaryAction: binding(\.leftEdge),
                    secondaryAction: binding(\.leftEdgeSecondary)
                )
                edgeSection(
                    for: .right,
                    isSplit: binding(\.splitRight),
                    primaryAction: binding(\.rightEdge),
                    secondaryAction: binding(\.rightEdgeSecondary)
                )
        }
    }

    private func edgeSection(
        for edge: TrackpadPhysicalEdge,
        isSplit: Binding<Bool>,
        primaryAction: Binding<EdgeAction>,
        secondaryAction: Binding<EdgeAction>
    ) -> some View {
        let isSelected = selectedEdge == edge
        let isActive = controller.activeEdge == edge

        let firstHalfLabel = edge.isHorizontal ? L("Left Half", "左半段") : L("Top Half", "上半段")
        let secondHalfLabel = edge.isHorizontal ? L("Right Half", "右半段") : L("Bottom Half", "下半段")
        let firstHalfIcon = edge.isHorizontal ? "arrow.left.to.line" : "arrow.up.to.line"
        let secondHalfIcon = edge.isHorizontal ? "arrow.right.to.line" : "arrow.down.to.line"

        return VStack(spacing: 8) {
            // Header Row: Edge icon & name, active badge, and Split segmented control
            HStack(spacing: 12) {
                Image(systemName: isSplit.wrappedValue ? "square.split.2x1" : primaryAction.wrappedValue.iconName)
                    .foregroundStyle(primaryAction.wrappedValue == .none && !isSplit.wrappedValue ? Color.secondary : Color.accentColor)
                    .font(.body.weight(.medium))
                    .frame(width: 24)
                    .accessibilityHidden(true)

                HStack(spacing: 6) {
                    Text(edge.localizedName)
                        .font(.body)
                        .fontWeight(isSelected ? .semibold : .regular)

                    if isActive {
                        Text(L("In use", "使用中"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                }

                Spacer()

                Picker("", selection: isSplit) {
                    Text(L("Full Edge", "整条边缘")).tag(false)
                    Text(L("Split Halves", "分为两段")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)
            }

            if !isSplit.wrappedValue {
                // Single Full Edge Action Row
                HStack(spacing: 12) {
                    Spacer()

                    actionPicker(selection: primaryAction)
                }
            } else {
                // Split Halves Rows
                VStack(spacing: 6) {
                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: firstHalfIcon)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(firstHalfLabel)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.leading, 36)

                        Spacer()

                        actionPicker(selection: primaryAction)
                    }

                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: secondHalfIcon)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(secondHalfLabel)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.leading, 36)

                        Spacer()

                        actionPicker(selection: secondaryAction)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(isSelected ? Color.accentColor.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            selectedEdge = edge
        }
    }

    private func actionPicker(selection: Binding<EdgeAction>) -> some View {
        Picker("", selection: selection) {
            ForEach(EdgeAction.allCases) { item in
                Label(item.localizedName, systemImage: item.iconName)
                    .tag(item)
            }
        }
        .labelsHidden()
        .frame(width: 210)
    }

    // MARK: - Tuning Card

    private var tuningCard: some View {
        Section(L("Sensitivity", "灵敏度")) {
            mmSlider(L("Edge depth", "边缘深度"), value: binding(\.marginMm),
                     range: EdgeControlsSettings.marginMmRange, step: 0.5, format: "%.1f mm",
                     info: L("How far in from the rim a slide can begin. Once a slide takes over it gets 10 mm more room, so finger wander doesn't drop it.", "从边缘向内可触发滑动的范围。滑动开始后会放宽范围，避免轻微偏移中断操作。"))
            mmSlider(L("Activation travel", "启动距离"), value: binding(\.activationTravelMm),
                     range: EdgeControlsSettings.activationTravelMmRange, step: 0.5, format: "%.1f mm",
                     info: L("How far you slide along an edge before it takes over — the main dial for accidental triggers. Raise it if edges fire while you're just pointing near the rim.", "沿边缘滑动多远才开始执行动作。如果移动指针时经常误触，请调高此值。"))
        }
    }

    // MARK: - Scroll Card

    private var scrollCard: some View {
        Section {
            mmSlider(L("Scroll speed", "滚动速度"), value: binding(\.scrollSpeed),
                     range: EdgeControlsSettings.scrollSpeedRange, step: 1, format: "%.0f pt/mm",
                     info: L("How far the page moves per millimetre of slide. Every edge scrolls vertically, and the pointer holds still so you scroll the window it started over.", "沿边缘每滑动一毫米，页面滚动的距离。所有边缘均为垂直滚动，指针固定在起始窗口。"))
            Toggle(isOn: binding(\.scrollMomentum)) {
                RowLabel(title: L("Glide after lifting your finger", "松手后惯性滑行"),
                         info: settings.scrollMomentum
                            ? L("A flick coasts to a stop, like two-finger scrolling.", "快速滑动后逐渐停止，类似双指滚动。")
                            : L("Scrolling stops the moment you lift.", "松手后立即停止滚动。"))
            }
            Toggle(isOn: binding(\.invertScroll)) {
                RowLabel(title: L("Reverse scroll direction", "反转滚动方向"),
                         info: settings.invertScroll
                            ? L("Sliding up a side edge (or right along top/bottom) moves up the page — the scrollbar convention.", "向上滑或在上下边缘向右滑时，页面向上滚动。")
                            : L("Sliding up a side edge (or right along top/bottom) moves down the page, like natural scrolling.", "向上滑或在上下边缘向右滑时，页面向下滚动。"))
            }
        } header: {
            Text(L("Edge Scrolling", "边缘滚动"))
        }
    }

    // MARK: - Helpers

    private func binding<T>(_ keyPath: WritableKeyPath<EdgeControlsSettings, T>) -> Binding<T> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { val in store.updateEdgeControls { $0[keyPath: keyPath] = val } }
        )
    }

    private func mmSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                          step: Double, format: String, info: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                RowLabel(title: title, info: info)
                Spacer(minLength: 16)
                Text(String(format: format, value.wrappedValue))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            // Rounded in the binding rather than `step:`, which draws tick marks.
            Slider(value: Binding(get: { value.wrappedValue },
                                  set: { value.wrappedValue = ($0 / step).rounded() * step }),
                   in: range) { Text(title) }
                .labelsHidden()
        }
        .padding(.vertical, 2)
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
            ZStack {
                // Pad surface background
                PadSurface(cornerRadius: 16)

                // Edge Strips
                edgeStrips(for: .top, in: geo)
                edgeStrips(for: .bottom, in: geo)
                edgeStrips(for: .left, in: geo)
                edgeStrips(for: .right, in: geo)

                // Trackpad center label
                VStack(spacing: 4) {
                    Image(systemName: "cursorarrow")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    Text(L("Normal pointing", "正常移动指针"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func edgeStrips(for edge: TrackpadPhysicalEdge, in geo: GeometryProxy) -> some View {
        let w = geo.size.width
        let h = geo.size.height
        let isSplit = settings.isSplit(edge)
        let gap: CGFloat = 3

        switch edge {
        case .top:
            let totalW = w - 48
            let y: CGFloat = 4
            if isSplit {
                let hw = (totalW - gap) / 2
                edgeStrip(edge: edge, action: settings.topEdge, rect: CGRect(x: 24, y: y, width: hw, height: 26))
                edgeStrip(edge: edge, action: settings.topEdgeSecondary, rect: CGRect(x: 24 + hw + gap, y: y, width: hw, height: 26))
            } else {
                edgeStrip(edge: edge, action: settings.topEdge, rect: CGRect(x: 24, y: y, width: totalW, height: 26))
            }

        case .bottom:
            let totalW = w - 48
            let y = h - 30
            if isSplit {
                let hw = (totalW - gap) / 2
                edgeStrip(edge: edge, action: settings.bottomEdge, rect: CGRect(x: 24, y: y, width: hw, height: 26))
                edgeStrip(edge: edge, action: settings.bottomEdgeSecondary, rect: CGRect(x: 24 + hw + gap, y: y, width: hw, height: 26))
            } else {
                edgeStrip(edge: edge, action: settings.bottomEdge, rect: CGRect(x: 24, y: y, width: totalW, height: 26))
            }

        case .left:
            let totalH = h - 8
            let x: CGFloat = 4
            if isSplit {
                let hh = (totalH - gap) / 2
                edgeStrip(edge: edge, action: settings.leftEdge, rect: CGRect(x: x, y: 4, width: 26, height: hh))
                edgeStrip(edge: edge, action: settings.leftEdgeSecondary, rect: CGRect(x: x, y: 4 + hh + gap, width: 26, height: hh))
            } else {
                edgeStrip(edge: edge, action: settings.leftEdge, rect: CGRect(x: x, y: 4, width: 26, height: totalH))
            }

        case .right:
            let totalH = h - 8
            let x = w - 30
            if isSplit {
                let hh = (totalH - gap) / 2
                edgeStrip(edge: edge, action: settings.rightEdge, rect: CGRect(x: x, y: 4, width: 26, height: hh))
                edgeStrip(edge: edge, action: settings.rightEdgeSecondary, rect: CGRect(x: x, y: 4 + hh + gap, width: 26, height: hh))
            } else {
                edgeStrip(edge: edge, action: settings.rightEdge, rect: CGRect(x: x, y: 4, width: 26, height: totalH))
            }
        }
    }

    private func edgeStrip(edge: TrackpadPhysicalEdge, action: EdgeAction, rect: CGRect) -> some View {
        let isSelected = selectedEdge == edge
        let isActive = activeEdge == edge
        let isConfigured = action != .none

        let fillColor: Color = {
            if isActive { return Color.accentColor.opacity(0.45) }
            if isSelected { return Color.accentColor.opacity(0.25) }
            if isConfigured { return Color.accentColor.opacity(0.10) }
            return Color.secondary.opacity(0.08)
        }()

        let strokeColor: Color = {
            if isActive { return Color.accentColor }
            if isSelected { return Color.accentColor }
            if isConfigured { return Color.accentColor.opacity(0.35) }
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
                            .font(.caption.weight(.bold))
                            .foregroundStyle(isActive || isSelected ? Color.accentColor : Color.primary.opacity(0.7))
                    }
                }
            )
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.15)) {
                    selectedEdge = edge
                }
            }
            .accessibilityElement()
            .accessibilityLabel("\(edge.localizedName): \(action.localizedName)")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
