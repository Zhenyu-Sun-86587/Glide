import SwiftUI

// ─────────────────────────────────────────────
// MARK: - TrackPointTab
//
// Same two-layer shape as TuningTab: plain-language sliders over the raw
// TrackPointSettings fields, with the exact numbers under Advanced.
// ─────────────────────────────────────────────

struct TrackPointTab: View {
    @EnvironmentObject var store: PreferencesStore
    @State private var showAdvanced = false

    private var settings: TrackPointSettings { store.trackPoint }

    var body: some View {
        let _ = store.language
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {

                introCard

                if settings.enabled {
                    activationModeSection
                    if settings.activationMode == .cornerZone {
                        anchorSection
                    }
                    feelSection
                    scrollSection
                    engageSection
                    advancedSection

                    HStack {
                        Spacer()
                        Button(L("Reset TrackPoint to Defaults", "恢复小红点默认设置")) {
                            withAnimation { store.resetTrackPoint() }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding()
            .animation(.easeInOut(duration: 0.2), value: settings.enabled)
        }
    }

    // MARK: - Intro

    private var introCard: some View {
        TuningSection(title: L("TrackPoint", "小红点指针"), icon: "dot.circle.and.hand.point.up.left.fill") {
            Toggle(L("Use the trackpad as a pointing stick", "将触控板模拟为指点杆（小红点）"), isOn: binding(\.enabled))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

            explainer(L("Displacement maps to cursor speed instead of position — so you can cross the whole screen from a single spot on the pad without ever lifting your finger.\n\nPress the trackpad to click as usual.",
                        "手指相对落点的偏移会映射为光标速度，只需在原地轻推就能跨越整块屏幕，无需反复抬手。\n\n按下触控板仍可正常点击。"))
        }
    }

    // MARK: - Activation

    private var activationModeSection: some View {
        TuningSection(title: L("Activation", "激活方式"), icon: "hand.tap") {
            VStack(alignment: .leading, spacing: 10) {
                Picker(L("Activation Method", "激活模式"), selection: binding(\.activationMode)) {
                    ForEach(TrackPointActivationMode.allCases, id: \.self) { mode in
                        Text(mode.localizedName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.top, 8)

                switch settings.activationMode {
                case .twoFingerHold:
                    explainer(L("Rest two fingers still anywhere on the trackpad. You'll feel a subtle tick when armed — lift either finger, and the remaining finger becomes the pointing stick.",
                                "双指在触控板任意位置静止停放，感到轻微震动提示就绪后，抬起任意一指，留下来的手指即可作为指点杆推动光标。"))
                case .cornerZone:
                    explainer(L("Rest one finger in the designated corner, hold for a moment, then push.",
                                "单指停放在指定角落片刻，激活后向任意方向轻推即可移动光标。"))
                case .anywhere:
                    explainer(L("Rest one finger still anywhere on the trackpad, hold for a moment, then push.",
                                "单指在触控板任意位置静止片刻，激活后轻推即可移动光标。"))
                case .doubleTapHold:
                    explainer(L("Tap once with one finger, then tap again and keep it down. Hold still for a moment and that finger becomes the pointing stick — then push.\n\nIf you have tap-to-click switched on in System Settings, the two taps still register as a double-click.",
                                "单指轻点一次，迅速再次落指并保持静止片刻即可激活指点杆，随后轻推移动光标。\n\n若系统开启了“轻点来点按”，这两次轻点仍可能触发双击。"))
                }
            }
        }
    }

    // MARK: - Anchor

    private var anchorSection: some View {
        TuningSection(title: L("Anchor", "锚点角落"), icon: "square.dashed.inset.filled") {
            explainer(L("Pick the corner. Leave a little room between your finger and the rim so you can push in every direction.",
                        "选择激活角落。落指时稍微远离最边缘，方便向四个方向推动。"))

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
            .padding(.horizontal, 12)
            .padding(.top, 4)

            FriendlySlider(
                title: L("Zone size", "角落范围"),
                subtitle: L("How much of the corner counts. Bigger is easier to find; smaller leaves more of the trackpad for normal use.",
                            "角落触发区域大小。越大越容易按中，越小则保留更多普通操作面积。"),
                leftLabel: L("Snug", "紧凑"), rightLabel: L("Generous", "宽大"),
                value: mapped(\.zoneSize, from: TrackPointSettings.zoneSizeRange)
            )
        }
    }

    // MARK: - Feel

    private var feelSection: some View {
        TuningSection(title: L("Feel", "手感调校"), icon: "speedometer") {
            FriendlySlider(
                title: L("Top speed", "最高速度"),
                subtitle: L("How fast the cursor travels at full push.", "推到底时指针的最大移动速度。"),
                leftLabel: L("Strolling", "缓慢"), rightLabel: L("Flying", "极速"),
                value: mapped(\.maxSpeed, from: TrackPointSettings.maxSpeedRange)
            )
            Divider().padding(.horizontal, 12)
            FriendlySlider(
                title: L("Push distance", "满速推程"),
                subtitle: L("How far your finger travels to reach top speed.", "手指偏移多远即可达到最高速度。"),
                leftLabel: L("Long push", "长推程"), rightLabel: L("Slight nudge", "轻推即满"),
                value: mapped(\.pushRange, left: 0.12, right: 0.025)
            )
            Divider().padding(.horizontal, 12)
            FriendlySlider(
                title: L("Fine control", "精细控制曲线"),
                subtitle: L("Higher keeps small pushes slow, so you can land on a pixel and still reach top speed when you lean into it.",
                            "数值越高，小幅推动越细腻（方便精准点选），同时大幅推动仍可达到高速。"),
                leftLabel: L("Even", "线性"), rightLabel: L("Delicate", "细腻"),
                value: mapped(\.acceleration, from: TrackPointSettings.accelerationRange)
            )
            Divider().padding(.horizontal, 12)
            FriendlySlider(
                title: L("Steadiness", "中心死区"),
                subtitle: L("Push this small is ignored, so a resting finger doesn't drift.", "忽略锚点附近的微小抖动，防止停放时指针漂移。"),
                leftLabel: L("Twitchy", "灵敏"), rightLabel: L("Planted", "沉稳"),
                value: mapped(\.deadZone, from: TrackPointSettings.deadZoneRange)
            )
            Divider().padding(.horizontal, 12)
            FriendlySlider(
                title: L("Smoothing", "防抖平滑"),
                subtitle: L("Eases finger tremor out of the push. Smoothing trades a little immediacy for a cursor that goes where you point it.",
                            "滤除指尖微小颤动，让指向更稳定顺滑；设为 0 可关闭平滑。"),
                leftLabel: L("Immediate", "即时"), rightLabel: L("Glassy", "顺滑"),
                value: mapped(\.smoothing, from: TrackPointSettings.smoothingRange)
            )
        }
    }

    // MARK: - Scrolling

    private var scrollSection: some View {
        TuningSection(title: L("Scrolling", "指点杆滚动"), icon: "arrow.up.and.down") {
            Toggle(L("Rest a second finger on the pad to scroll", "激活后放上第二根手指切换为滚动"), isOn: binding(\.scrollEnabled))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

            if settings.scrollEnabled {
                explainer(L("With the stick engaged, put a second finger down anywhere on the trackpad — the same push now scrolls instead of moving the pointer. Lift it and you're back to pointing. You'll feel a tick each time it switches.",
                            "在小红点已激活时，将第二根手指轻放触控板任意处，推动即可转为页面滚动；抬起第二根手指即恢复指针移动。"))

                FriendlySlider(
                    title: L("Scroll speed", "滚动速度"),
                    subtitle: L("How fast the page moves at full push.", "推到底时页面的滚动速度。"),
                    leftLabel: L("Measured", "舒缓"), rightLabel: L("Racing", "快速"),
                    value: mapped(\.scrollSpeed, from: TrackPointSettings.scrollSpeedRange)
                )

                Divider().padding(.horizontal, 12)

                Toggle(L("Reverse scroll direction", "反转滚动方向"), isOn: binding(\.invertScroll))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                explainer(settings.invertScroll
                          ? L("Pushing up moves down the page, matching how dragging content feels.", "向上推使页面向下滚动（类似拖拽内容）。")
                          : L("Pushing up moves up the page, the way a scrollbar or arrow key does.", "向上推使页面向上滚动（类似方向键/滚动条）。"))
            }
        }
    }

    // MARK: - Engaging

    private var engageSection: some View {
        TuningSection(title: L("Engaging", "激活判定"), icon: "timer") {
            switch settings.activationMode {
            case .twoFingerHold:
                explainer(L("Hold two fingers motionless until armed. Moving earlier leaves the touch to macOS as an ordinary two-finger scroll.",
                            "双指静止按住直到触发就绪提示；若在此之前滑动，则会交回 macOS 作为普通双指滚动。"))
            case .cornerZone, .anywhere:
                explainer(L("A short hold is what separates the stick from an ordinary drag. Move before the hold is up and Glide steps aside, letting macOS handle the touch normally.",
                            "短暂静止用于区分小红点与普通移动指针。在延迟结束前移动手指会直接交回系统处理。"))
            case .doubleTapHold:
                explainer(L("The double tap is the deliberate part, so the hold that follows can be short. Move before the hold is up and Glide steps aside, letting macOS handle the touch normally.",
                            "双击动作本身已足够明确，因此第二次落指后的静止等待可调得更短。"))
            }

            SliderRow(
                label: L("Hold to engage", "按住激活延迟"),
                value: binding(\.activationDelay),
                range: TrackPointSettings.activationDelayRange,
                format: "%.2f s",
                hint: settings.activationMode == .twoFingerHold
                    ? L("Time both fingers must rest still before lifting one to engage.", "双指需保持静止多久才进入就绪状态。")
                    : L("Zero engages instantly; longer leaves normal drags or swipes alone.", "设为 0 可立即激活；调大可减少对普通拖动的干扰。")
            )

            if settings.activationMode == .doubleTapHold {
                Divider().padding(.horizontal, 12)

                SliderRow(
                    label: L("Double-tap window", "双击间隔窗口"),
                    value: binding(\.doubleTapWindow),
                    range: TrackPointSettings.doubleTapWindowRange,
                    format: "%.2f s",
                    hint: L("Longest pause between the two taps. Shorter is harder to trigger by accident.", "两次轻点之间允许的最大间隔，越小越不易误触。")
                )
            }

            Divider().padding(.horizontal, 12)

            Toggle(L("Tap the Taptic Engine when the stick engages and releases", "激活与释放时给予触感震动提示"), isOn: binding(\.hapticFeedback))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    // MARK: - Advanced

    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 0) {
                percentRow(\.zoneSize, label: L("Zone Size", "角落尺寸"),
                           range: TrackPointSettings.zoneSizeRange,
                           hint: L("Zone depth along each axis, as a share of the trackpad.", "角落区域占各轴的比例。"))
                percentRow(\.pushRange, label: L("Push Range", "推程范围"),
                           range: TrackPointSettings.pushRangeRange,
                           hint: L("Finger travel that maps to top speed.", "达到最高速度所需的手指偏移比例。"))
                percentRow(\.deadZone, label: L("Dead Zone", "中心死区"),
                           range: TrackPointSettings.deadZoneRange,
                           hint: L("Push ignored around the anchor. Capped at 60% of the push range.", "锚点周围忽略的微移范围（上限为推程的 60%）。"))
                percentRow(\.activationMovement, label: L("Activation Movement", "静止容差"),
                           range: 0.004...0.05,
                           hint: L("Push that cancels engagement during the hold.", "按住等待期间超过该位移则取消激活。"))
                SliderRow(label: L("Max Speed", "最大速度"), value: binding(\.maxSpeed),
                          range: TrackPointSettings.maxSpeedRange,
                          format: "%.0f pt/s",
                          hint: L("Cursor speed at full push.", "满推程下的指针速度。"))
                SliderRow(label: L("Scroll Speed", "滚动速度"), value: binding(\.scrollSpeed),
                          range: TrackPointSettings.scrollSpeedRange,
                          format: "%.0f pt/s",
                          hint: L("Scroll speed at full push, with a second finger down.", "双指滚动模式下的满速滚动速度。"))
                SliderRow(label: L("Smoothing", "平滑时间常数"), value: binding(\.smoothing),
                          range: TrackPointSettings.smoothingRange,
                          format: "%.3f s",
                          hint: L("Time constant for easing the push. 0 disables it.", "滤波时间常数，0 表示禁用。"))
                SliderRow(label: L("Acceleration Curve", "加速曲线指数"), value: binding(\.acceleration),
                          range: TrackPointSettings.accelerationRange,
                          format: "%.2f",
                          hint: L("Exponent applied to the push. 1.00 is linear.", "推动响应指数，1.00 为线性。"))
            }
        } label: {
            Label(L("Advanced", "高级参数"), systemImage: "slider.horizontal.below.rectangle")
                .font(.headline)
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
                            hint: String) -> some View {
        let percent = Binding<Double>(
            get: { Double(store.trackPoint[keyPath: keyPath]) * 100 },
            set: { newValue in store.updateTrackPoint { $0[keyPath: keyPath] = Float(newValue / 100) } }
        )
        SliderRow(label: label, value: percent,
                  range: Double(range.lowerBound * 100)...Double(range.upperBound * 100),
                  format: "%.1f%%", hint: hint)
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

    private func explainer(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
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
                RoundedRectangle(cornerRadius: 14)
                    .fill(.quaternary.opacity(0.4))
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.tertiary, lineWidth: 1)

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
                    .fill(active ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(.quaternary.opacity(0.7)))
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(active ? Color.clear : Color.secondary.opacity(0.35),
                                  style: StrokeStyle(lineWidth: 1, dash: active ? [] : [3, 3]))
                if active {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: min(size.width, size.height) * 0.42))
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
