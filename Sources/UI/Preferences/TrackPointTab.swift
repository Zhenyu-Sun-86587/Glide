import SwiftUI

// ─────────────────────────────────────────────
// MARK: - TrackPointTab
//
// Same two-layer shape as TuningTab: plain-language sliders over the raw
// TrackPointSettings fields, with the exact numbers under Advanced.
// ─────────────────────────────────────────────

struct TrackPointTab: View {
    @EnvironmentObject var store: PreferencesStore
    @ViewState private var showAdvanced = false

    private var settings: TrackPointSettings { store.trackPoint }

    var body: some View {
        PreferencesPage(symbol: "dot.circle.and.hand.point.up.left.fill",
                        title: L("TrackPoint", "小红点指针"),
                        summary: L("Push to move the pointer, like a pointing stick.", "像使用指点杆一样推动手指移动指针。"),
                        isOn: binding(\.enabled)) {
            activationModeSection
            if settings.activationMode == .cornerZone {
                anchorSection
            }
            feelSection
            scrollSection
            engageSection
            advancedSection
            ResetSection(title: L("Reset TrackPoint to Defaults", "恢复小红点默认设置")) { store.resetTrackPoint() }
        }
        .animation(.easeOut(duration: 0.2), value: settings.enabled)
    }

    // MARK: - Activation

    private var activationModeSection: some View {
        Section {
            Picker(selection: binding(\.activationMode)) {
                ForEach(TrackPointActivationMode.allCases, id: \.self) { mode in
                    Text(mode.localizedName).tag(mode)
                }
            } label: {
                RowLabel(title: L("Start with", "激活方式"), info: activationDetail)
            }
            .pickerStyle(.segmented)
        } header: {
            Text(L("Activation", "激活方式"))
        } footer: {
            Hint(activationSummary)
        }
    }

    private var activationSummary: String {
        switch settings.activationMode {
        case .twoFingerHold: return L("Rest two fingers, then lift one.", "静置两指，再抬起一指。")
        case .cornerZone:    return L("Rest a finger in a corner, hold, then push.", "在角落静置一指，稍后推动。")
        case .anywhere:      return L("Rest a finger anywhere, hold, then push.", "在任意位置静置一指，稍后推动。")
        case .doubleTapHold: return L("Tap, then tap and hold, then push.", "轻点两次，第二次按住再推动。")
        }
    }

    private var activationDetail: String {
        switch settings.activationMode {
        case .twoFingerHold: return L("Rest two fingers still anywhere. You'll feel a tick when armed — lift either finger and the other becomes the stick. Moving early leaves the touch to macOS as a normal scroll.", "在任意位置静置两指，感觉到轻震后抬起任意一指，用另一指控制指针。提前移动则正常滚动。")
        case .cornerZone:    return L("Rest one finger in the chosen corner, hold for a moment, then push. Moving before the hold ends leaves the touch to macOS.", "将手指放在选定角落，静置后推动。提前移动将交由系统处理。")
        case .anywhere:      return L("Rest one finger still anywhere, hold for a moment, then push. Moving before the hold ends leaves the touch to macOS.", "在任意位置静置一指，稍后推动。提前移动将交由系统处理。")
        case .doubleTapHold: return L("Tap once, then tap again and keep the finger down. Hold still for a moment and it becomes the stick. With tap-to-click on, the two taps still count as a double-click.", "轻点两次，第二次按住不动，稍后推动。开启轻点来点按时，两次轻点仍算双击。")
        }
    }

    // MARK: - Anchor

    private var anchorSection: some View {
        Section {
            TrackPointZonePicker(
                selection: settings.zone,
                reach: Double(settings.zoneSize),
                onSelect: { zone in
                    withAnimation(.easeInOut(duration: 0.15)) {
                        store.updateTrackPoint { $0.zone = zone }
                    }
                }
            )
            .frame(height: 190)
            .padding(.vertical, 4)

            FriendlySlider(
                title: L("Zone size", "角落范围"),
                info: L("How much of the corner counts. Bigger is easier to find; smaller leaves more of the trackpad for normal use.", "角落触发区域大小。越大越容易按中，越小则保留更多普通操作面积。"),
                leftLabel: L("Snug", "紧凑"), rightLabel: L("Generous", "宽大"),
                value: mapped(\.zoneSize, from: TrackPointSettings.zoneSizeRange)
            )
        } header: {
            Text(L("Anchor Corner", "激活角落"))
        } footer: {
            Hint(L("Click a corner to choose it.", "点选角落。"))
        }
    }

    // MARK: - Feel

    private var feelSection: some View {
        Section(L("Feel", "手感调校")) {
            FriendlySlider(
                title: L("Top speed", "最高速度"),
                info: L("How fast the cursor travels at full push.", "推到底时指针的最大移动速度。"),
                leftLabel: L("Strolling", "缓慢"), rightLabel: L("Flying", "极速"),
                value: mapped(\.maxSpeed, from: TrackPointSettings.maxSpeedRange)
            )
            FriendlySlider(
                title: L("Push distance", "满速推程"),
                info: L("How far your finger travels to reach top speed.", "手指偏移多远即可达到最高速度。"),
                leftLabel: L("Long push", "长推程"), rightLabel: L("Slight nudge", "轻推即满"),
                value: mapped(\.pushRange, left: 0.12, right: 0.025)
            )
            FriendlySlider(
                title: L("Fine control", "精细控制曲线"),
                info: L("Higher keeps small pushes slow, so you can land on a pixel and still reach top speed when you lean into it.", "数值越高，小幅推动越细腻（方便精准点选），同时大幅推动仍可达到高速。"),
                leftLabel: L("Even", "线性"), rightLabel: L("Delicate", "细腻"),
                value: mapped(\.acceleration, from: TrackPointSettings.accelerationRange)
            )
            FriendlySlider(
                title: L("Steadiness", "中心死区"),
                info: L("Push this small is ignored, so a resting finger doesn't drift.", "忽略锚点附近的微小抖动，防止停放时指针漂移。"),
                leftLabel: L("Twitchy", "灵敏"), rightLabel: L("Planted", "沉稳"),
                value: mapped(\.deadZone, from: TrackPointSettings.deadZoneRange)
            )
            FriendlySlider(
                title: L("Smoothing", "平滑时间常数"),
                info: L("Eases finger tremor out of the push. A stick works over a few millimetres, where a tiny wobble swings the aim a long way — smoothing trades a little immediacy for a cursor that goes where you point it.", "过滤手指轻微抖动，让指针更稳定，但响应会略有延迟。"),
                leftLabel: L("Immediate", "即时"), rightLabel: L("Glassy", "顺滑"),
                value: mapped(\.smoothing, from: TrackPointSettings.smoothingRange)
            )
        }
    }

    // MARK: - Scrolling

    private var scrollSection: some View {
        Section(L("Scrolling", "指点杆滚动")) {
            Toggle(isOn: binding(\.scrollEnabled)) {
                RowLabel(title: L("Rest a second finger on the pad to scroll", "激活后放上第二根手指切换为滚动"),
                         info: settings.scrollEnabled
                            ? L("Engage the stick, then add a finger anywhere: the same push now scrolls whatever the pointer rests on. Lift it to point again — you'll feel a tick each switch.", "激活后再放下一指即可滚动指针下的内容，抬起第二指恢复移动指针。切换时会有轻震。")
                            : nil)
            }

            if settings.scrollEnabled {
                FriendlySlider(
                    title: L("Scroll speed", "滚动速度"),
                    info: L("How fast the page moves at full push.", "推到底时页面的滚动速度。"),
                    leftLabel: L("Measured", "舒缓"), rightLabel: L("Racing", "快速"),
                    value: mapped(\.scrollSpeed, from: TrackPointSettings.scrollSpeedRange)
                )


                Toggle(isOn: binding(\.invertScroll)) {
                    RowLabel(title: L("Reverse scroll direction", "反转滚动方向"),
                             info: settings.invertScroll
                                ? L("Pushing up moves down the page, like dragging content.", "向上推时页面向下滚动，类似拖动内容。")
                                : L("Pushing up moves up the page, like a scrollbar or arrow key.", "向上推时页面向上滚动，类似滚动条。"))
                }
            }
        }
    }

    // MARK: - Engaging

    private var engageSection: some View {
        Section {
            SliderRow(
                label: L("Hold to engage", "按住激活延迟"),
                value: binding(\.activationDelay),
                range: TrackPointSettings.activationDelayRange,
                format: "%.2f s",
                info: settings.activationMode == .twoFingerHold
                    ? L("Time both fingers must rest still before lifting one to engage.", "双指需保持静止多久才进入就绪状态。")
                    : L("Zero engages instantly; longer leaves normal drags or swipes alone.", "设为 0 可立即激活；调大可减少对普通拖动的干扰。")
            )

            if settings.activationMode == .doubleTapHold {
                SliderRow(
                    label: L("Double-tap window", "双击间隔窗口"),
                    value: binding(\.doubleTapWindow),
                    range: TrackPointSettings.doubleTapWindowRange,
                    format: "%.2f s",
                    info: L("Longest pause between the two taps. Shorter is harder to trigger by accident.", "两次轻点之间允许的最大间隔，越小越不易误触。")
                )
            }

            Toggle(L("Haptic tick on engage and release", "激活和松开时轻震"), isOn: binding(\.hapticFeedback))
        } header: {
            Text(L("Engaging", "激活判定"))
        }
    }

    // MARK: - Advanced

    private var advancedSection: some View {
        FineTuneSection(isExpanded: $showAdvanced) {
                percentRow(\.zoneSize, label: L("Zone Size", "角落尺寸"),
                           range: TrackPointSettings.zoneSizeRange,
                           info: L("Zone depth along each axis, as a share of the trackpad.", "角落区域占各轴的比例。"))
                percentRow(\.pushRange, label: L("Push Range", "推程范围"),
                           range: TrackPointSettings.pushRangeRange,
                           info: L("Finger travel that maps to top speed.", "达到最高速度所需的手指偏移比例。"))
                percentRow(\.deadZone, label: L("Dead Zone", "中心死区"),
                           range: TrackPointSettings.deadZoneRange,
                           info: L("Push ignored around the anchor. Capped at 60% of the push range.", "锚点周围忽略的微移范围（上限为推程的 60%）。"))
                percentRow(\.activationMovement, label: L("Activation Movement", "静止容差"),
                           range: 0.004...0.05,
                           info: L("Push that cancels engagement during the hold.", "按住等待期间超过该位移则取消激活。"))
                SliderRow(label: L("Max Speed", "最大速度"), value: binding(\.maxSpeed),
                          range: TrackPointSettings.maxSpeedRange,
                          format: "%.0f pt/s",
                          info: L("Cursor speed at full push.", "满推程下的指针速度。"))
                SliderRow(label: L("Scroll Speed", "滚动速度"), value: binding(\.scrollSpeed),
                          range: TrackPointSettings.scrollSpeedRange,
                          format: "%.0f pt/s",
                          info: L("Scroll speed at full push, with a second finger down.", "双指滚动模式下的满速滚动速度。"))
                SliderRow(label: L("Smoothing", "平滑时间常数"), value: binding(\.smoothing),
                          range: TrackPointSettings.smoothingRange,
                          format: "%.3f s",
                          info: L("Time constant for easing the push. 0 disables it.", "滤波时间常数，0 表示禁用。"))
                SliderRow(label: L("Acceleration Curve", "加速曲线指数"), value: binding(\.acceleration),
                          range: TrackPointSettings.accelerationRange,
                          format: "%.2f",
                          info: L("Exponent applied to the push. 1.00 is linear.", "推动响应指数，1.00 为线性。"))
        }
    }

    // MARK: - Bindings

    private func binding<T>(_ keyPath: WritableKeyPath<TrackPointSettings, T>) -> Binding<T> {
        Binding(
            get: { store.trackPoint[keyPath: keyPath] },
            set: { newValue in store.updateTrackPoint { $0[keyPath: keyPath] = newValue } }
        )
    }

    /// Raw fraction stored 0–1, displayed 0–100 %.
    @ViewBuilder
    private func percentRow(_ keyPath: WritableKeyPath<TrackPointSettings, Float>,
                            label: String,
                            range: ClosedRange<Float>,
                            info: String) -> some View {
        let percent = Binding<Double>(
            get: { Double(store.trackPoint[keyPath: keyPath]) * 100 },
            set: { newValue in store.updateTrackPoint { $0[keyPath: keyPath] = Float(newValue / 100) } }
        )
        SliderRow(label: label, value: percent,
                  range: Double(range.lowerBound * 100)...Double(range.upperBound * 100),
                  format: "%.1f%%", info: info)
    }

    /// Maps a raw field onto a 0–1 slider, `left`/`right` being the values at the
    /// slider's ends (which may descend, so "more" always reads left to right).
    private func mapped(_ keyPath: WritableKeyPath<TrackPointSettings, Float>,
                        left: Float, right: Float) -> Binding<Double> {
        Binding<Double>(
            get: {
                let fraction = (store.trackPoint[keyPath: keyPath] - left) / (right - left)
                return Double(min(max(fraction, 0), 1))
            },
            set: { fraction in
                let value = left + (right - left) * Float(fraction)
                store.updateTrackPoint { $0[keyPath: keyPath] = value }
            }
        )
    }

    private func mapped(_ keyPath: WritableKeyPath<TrackPointSettings, Float>,
                        from range: ClosedRange<Float>) -> Binding<Double> {
        mapped(keyPath, left: range.lowerBound, right: range.upperBound)
    }

}

// ─────────────────────────────────────────────
// MARK: - TrackPointZonePicker
// ─────────────────────────────────────────────

/// Corner picker drawn as the trackpad itself, with the live zone size. Clicking
/// a corner selects it, so the control and the preview are the same object.
struct TrackPointZonePicker: View {
    let selection: TrackpadZone
    let reach: Double
    let onSelect: (TrackpadZone) -> Void

    var body: some View {
        GeometryReader { geo in
            let pad = padRect(in: geo.size)
            ZStack(alignment: .topLeading) {
                PadSurface()

                ForEach(TrackpadZone.cornerCases, id: \.self) { zone in
                    corner(zone, in: pad.size)
                }
            }
            .frame(width: pad.width, height: pad.height)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("TrackPoint corner", "小红点角落"))
    }

    @ViewBuilder
    private func corner(_ zone: TrackpadZone, in bounds: CGSize) -> some View {
        let size = CGSize(width: bounds.width * reach, height: bounds.height * reach)
        let active = zone == selection

        Button {
            onSelect(zone)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(active ? Color.accentColor : Color.primary.opacity(0.06))
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(active ? Color.clear : Color.secondary.opacity(0.35),
                                  style: StrokeStyle(lineWidth: 1, dash: active ? [] : [3, 3]))
                if active {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(zone.localizedName)
        .accessibilityLabel(zone.localizedName)
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .position(center(for: zone, in: bounds, zoneSize: size))
    }

    private func center(for zone: TrackpadZone, in bounds: CGSize, zoneSize: CGSize) -> CGPoint {
        let onLeft = zone == .topLeft || zone == .bottomLeft
        let onTop  = zone == .topLeft || zone == .topRight
        return CGPoint(x: onLeft ? zoneSize.width / 2 : bounds.width - zoneSize.width / 2,
                       y: onTop  ? zoneSize.height / 2 : bounds.height - zoneSize.height / 2)
    }

    /// Apple trackpads are roughly 1.6:1, and the picker only reads correctly if
    /// the drawing has the same proportions as the hardware.
    private func padRect(in available: CGSize) -> CGRect {
        let aspect: CGFloat = 1.6
        var width = available.width
        var height = width / aspect
        if height > available.height {
            height = available.height
            width = height * aspect
        }
        return CGRect(x: 0, y: 0, width: width, height: height)
    }
}
