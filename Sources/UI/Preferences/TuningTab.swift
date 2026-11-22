import SwiftUI

// ─────────────────────────────────────────────
// MARK: - TuningTab
//
// Two layers:
//  • Friendly controls — presets and 0–100% sliders in plain language that
//    map onto the raw GestureTuning fields underneath.
//  • Advanced disclosure — the raw values for power users. Same storage,
//    so the two stay in sync automatically.
// ─────────────────────────────────────────────

struct TuningTab: View {
    @EnvironmentObject var store: PreferencesStore
    @State private var showAdvanced = false

    var body: some View {
        let _ = store.language
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {

                presetsCard

                TuningSection(title: L("Swipes", "轻扫"), icon: "hand.draw") {
                    FriendlySlider(
                        title: L("Sensitivity", "灵敏度"),
                        subtitle: L("How far your fingers travel before a swipe counts.",
                                    "手指需要移动多远才判定为一次轻扫。"),
                        leftLabel: L("Deliberate", "沉稳"), rightLabel: L("Featherlight", "轻敏"),
                        value: mapped(\.initialThreshold, range: (0.035, 0.006))
                    )
                    Divider().padding(.horizontal, 12)
                    FriendlySlider(
                        title: L("Diagonal strictness", "方向严格度"),
                        subtitle: L("Stricter means a swipe must be clearly up, down, left, or right — sloppy diagonals are ignored.",
                                    "越严格则要求手势更接近正上下左右，斜向滑动会被忽略。"),
                        leftLabel: L("Easygoing", "宽松"), rightLabel: L("Strict", "严格"),
                        value: mapped(\.swipeAngleTolerance, range: (45, 25))
                    )
                    AngleToleranceCompass(angleDegrees: Double(store.tuning.swipeAngleTolerance))
                        .frame(height: 180)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }

                TuningSection(title: L("Accident Protection", "防误触保护"), icon: "hand.raised.slash") {
                    FriendlySlider(
                        title: L("Protection level", "防护等级"),
                        subtitle: L("Stops zooms, pinches, and resting fingers from being mistaken for swipes. Turn it up if gestures fire when you don't mean them to; turn it down if your real swipes get ignored.",
                                    "避免捏合缩放和手指停放被误判为轻扫。频繁误触请调高；正常轻扫容易丢失请调低。"),
                        leftLabel: L("Off-ish", "宽松"), rightLabel: L("Paranoid", "严格"),
                        value: protectionBinding
                    )
                }

                TuningSection(title: L("Swipe Speed", "轻扫速度分级"), icon: "speedometer") {
                    explainer(L("Only matters for gestures you've set to trigger on a Fast or Slow swipe.",
                                "仅对设置了“快速”或“慢速”触发条件的手势生效。"))
                    VStack(alignment: .leading, spacing: 4) {
                        Picker(L("Detection method", "判定算法"), selection: speedLogicBinding) {
                            Text(SpeedLogic.simple.localizedName).tag(SpeedLogic.simple)
                            Text(SpeedLogic.classic.localizedName).tag(SpeedLogic.classic)
                        }
                        .pickerStyle(.segmented)
                        Text(store.tuning.speedLogic == .simple
                             ? L("Simple: one average-speed reading decides the tier. Predictable and consistent.",
                                 "简洁模式：按触发距离内的平均速度判定，稳定且可预测。")
                             : L("Classic: reads peak speed, acceleration, and timing. Snappier flicks, more nuanced but less consistent.",
                                 "经典模式：综合峰值速度、加速度与耗时，轻弹更敏锐但略有波动。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    Divider().padding(.horizontal, 12)
                    FriendlySlider(
                        title: L("Flick detection", "快速轻弹判定"),
                        subtitle: L("How easily a quick flick counts as a “fast” swipe.",
                                    "调节快速轻扫被识别为“快速”档位的难易程度。"),
                        leftLabel: L("Needs a real flick", "需明显快滑"), rightLabel: L("Easily fast", "容易触发"),
                        value: mapped(\.fastVelocityThreshold, range: (0.016, 0.005))
                    )
                    Divider().padding(.horizontal, 12)
                    FriendlySlider(
                        title: L("Slow swipe detection", "慢速轻扫判定"),
                        subtitle: L("How gentle a swipe can be and still count as “slow”.",
                                    "调节轻缓滑动被识别为“慢速”档位的门槛。"),
                        leftLabel: L("Very gentle only", "仅极慢滑动"), rightLabel: L("Easily slow", "容易触发"),
                        value: mapped(\.slowVelocityThreshold, range: 0.002...0.007)
                    )
                }

                TuningSection(title: L("Repeating Gestures", "连续触发手势"), icon: "repeat") {
                    explainer(L("For continuous gestures — ones that keep firing while you hold and swipe, like volume or brightness.",
                                "适用于按住并持续滑动时反复触发的连续手势（例如音量或亮度调节）。"))
                    FriendlySlider(
                        title: L("Repeat rate", "重复频率"),
                        subtitle: L("How rapidly the action repeats as you keep swiping.",
                                    "持续滑动时动作重复执行的快慢。"),
                        leftLabel: L("Relaxed", "舒缓"), rightLabel: L("Rapid-fire", "高频"),
                        value: repeatRateBinding
                    )
                }

                TuningSection(title: L("Trackpad Regions", "触控板区域"), icon: "rectangle.inset.filled") {
                    Toggle(L("Ignore touches that start near the edges", "忽略从触控板边缘起始的误触"),
                           isOn: tuningBinding(\.edgeMarginEnabled))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)

                    if store.tuning.edgeMarginEnabled {
                        explainer(L("Helps when your palm or thumb brushes the trackpad rim. Fingers already inside keep working normally.",
                                    "防止掌心或拇指蹭到触控板边缘触发手势。已在中央区域的手指不受影响。"))
                        FriendlySlider(
                            title: L("Dead zone size", "防误触边缘宽度"),
                            subtitle: L("Set each edge separately under Advanced.",
                                        "可在下方“高级”中分别设置四条边的防误触范围。"),
                            leftLabel: L("Sliver", "窄"), rightLabel: L("Wide", "宽"),
                            value: edgeSizeBinding
                        )
                    }

                    Divider().padding(.horizontal, 12).padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("One-Finger Corner Zones", "单指角落热区（紫色框）"))
                            .font(.body.weight(.medium))
                        Text(L("Adjust the horizontal width and vertical height independently for 1-finger corner Tap, Hold, Click, and Force Click. Outlined in purple below.",
                               "可独立调整单指角落热区的水平宽度与垂直高度比例，适用于单指轻点、轻触长按、点按与用力按压。下图以紫色框显示。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)

                    marginSlider(
                        label: L("Corner Width", "角落宽度（水平）"),
                        keyPath: \.singleFingerCornerWidth,
                        range: 5...30,
                        hint: L("Horizontal reach of each single-finger corner.", "单指角落热区占触控板宽度的比例。")
                    )
                    marginSlider(
                        label: L("Corner Height", "角落高度（垂直）"),
                        keyPath: \.singleFingerCornerHeight,
                        range: 5...30,
                        hint: L("Vertical reach of each single-finger corner.", "单指角落热区占触控板高度的比例。")
                    )

                    Divider().padding(.horizontal, 12).padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("Multi-Finger Force Click Zones", "多指用力按压分区（蓝色区）"))
                            .font(.body.weight(.medium))
                        Text(L("Set the corner and edge reach for force-clicks with two or more fingers.",
                               "设置两指及以上“用力按压”的角落与边缘分区范围。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)

                    marginSlider(label: L("Left Zone", "左侧区域"),   keyPath: \.forceClickMargin.left, range: 15...45,
                                 hint: L("Left gesture zone reach.", "左侧分区覆盖比例。"))
                    marginSlider(label: L("Right Zone", "右侧区域"),  keyPath: \.forceClickMargin.right, range: 15...45,
                                 hint: L("Right gesture zone reach.", "右侧分区覆盖比例。"))
                    marginSlider(label: L("Top Zone", "顶部区域"),    keyPath: \.forceClickMargin.top, range: 15...45,
                                 hint: L("Top gesture zone reach.", "顶部分区覆盖比例。"))
                    marginSlider(label: L("Bottom Zone", "底部区域"), keyPath: \.forceClickMargin.bottom, range: 15...45,
                                 hint: L("Bottom gesture zone reach.", "底部分区覆盖比例。"))

                    TrackpadPreview(
                        singleCornerWidth:  Double(store.tuning.singleFingerCornerWidth),
                        singleCornerHeight: Double(store.tuning.singleFingerCornerHeight),
                        edgeLeft:   store.tuning.edgeMarginEnabled ? Double(store.tuning.edgeMargin.left) : 0,
                        edgeRight:  store.tuning.edgeMarginEnabled ? Double(store.tuning.edgeMargin.right) : 0,
                        edgeTop:    store.tuning.edgeMarginEnabled ? Double(store.tuning.edgeMargin.top) : 0,
                        edgeBottom: store.tuning.edgeMarginEnabled ? Double(store.tuning.edgeMargin.bottom) : 0,
                        forceLeft:  Double(store.tuning.forceClickMargin.left),
                        forceRight: Double(store.tuning.forceClickMargin.right),
                        forceTop:   Double(store.tuning.forceClickMargin.top),
                        forceBottom: Double(store.tuning.forceClickMargin.bottom)
                    )
                    .frame(height: 170)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }

                advancedSection

                HStack {
                    Spacer()
                    Button(L("Reset All to Defaults", "全部恢复默认")) {
                        withAnimation { store.resetTuning() }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding()
        }
    }

    // MARK: - Presets

    private struct Preset {
        let name: String
        let icon: String
        let blurb: String
        let apply: (inout GestureTuning) -> Void
        let matches: (GestureTuning) -> Bool
    }

    private var presets: [Preset] {
        [
            Preset(name: L("Relaxed", "轻松"), icon: "leaf",
                   blurb: L("Easy to trigger, forgiving of sloppy swipes.", "触发门槛低，容忍略微偏移的轻扫。"),
                   apply: { t in
                       t.initialThreshold = 0.010
                       t.swipeCoherenceThreshold = 0.20
                       t.pinchSpreadThreshold = 0.030
                       t.pinchFrameSpreadThreshold = 0.014
                       t.candidateFrames = 2
                       t.swipeAngleTolerance = 45
                   },
                   matches: { t in abs(t.initialThreshold - 0.010) < 0.0015 && t.candidateFrames == 2 }),
            Preset(name: L("Balanced", "均衡"), icon: "circle.lefthalf.filled",
                   blurb: L("The default. Works for most hands.", "默认推荐，适合大多数使用习惯。"),
                   apply: { t in
                       t.initialThreshold = 0.014
                       t.swipeCoherenceThreshold = 0.30
                       t.pinchSpreadThreshold = 0.015
                       t.pinchFrameSpreadThreshold = 0.008
                       t.candidateFrames = 3
                       t.swipeAngleTolerance = 45
                   },
                   matches: { t in abs(t.initialThreshold - 0.014) < 0.0015 && t.candidateFrames == 3 && abs(t.pinchSpreadThreshold - 0.015) < 0.004 }),
            Preset(name: L("Precise", "精准"), icon: "scope",
                   blurb: L("Only deliberate, clean gestures fire.", "仅在明确、标准的手势下触发。"),
                   apply: { t in
                       t.initialThreshold = 0.020
                       t.swipeCoherenceThreshold = 0.45
                       t.pinchSpreadThreshold = 0.010
                       t.pinchFrameSpreadThreshold = 0.006
                       t.candidateFrames = 4
                       t.swipeAngleTolerance = 35
                   },
                   matches: { t in abs(t.initialThreshold - 0.020) < 0.0015 && t.candidateFrames == 4 }),
        ]
    }

    private var presetsCard: some View {
        TuningSection(title: L("Quick Setup", "快速预设"), icon: "wand.and.stars") {
            HStack(spacing: 10) {
                ForEach(presets, id: \.name) { preset in
                    let active = preset.matches(store.tuning)
                    Button {
                        withAnimation { store.updateTuning(preset.apply) }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: preset.icon)
                                .font(.title3)
                            Text(preset.name)
                                .font(.headline)
                            Text(preset.blurb)
                                .font(.caption)
                                .foregroundStyle(active ? Color.white.opacity(0.85) : Color.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 96)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(active ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(.quaternary.opacity(0.5)))
                        )
                        .foregroundStyle(active ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
            Text(L("Pick a starting point — every slider below fine-tunes from there.",
                   "先选一个基础方案，再通过下方滑块微调细节。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
    }

    // MARK: - Bindings & mappings

    private func tuningBinding<T>(_ keyPath: WritableKeyPath<GestureTuning, T>) -> Binding<T> {
        Binding(
            get: { store.tuning[keyPath: keyPath] },
            set: { newValue in store.updateTuning { $0[keyPath: keyPath] = newValue } }
        )
    }

    private var speedLogicBinding: Binding<SpeedLogic> { tuningBinding(\.speedLogic) }

    /// Maps a raw field onto a 0–1 slider. `range` runs from the value at the
    /// slider's LEFT end to the value at its RIGHT end (may be descending).
    private func mapped(_ keyPath: WritableKeyPath<GestureTuning, Float>, range: ClosedRange<Float>) -> Binding<Double> {
        mappedValue(get: { $0[keyPath: keyPath] }, set: { $0[keyPath: keyPath] = $1 }, left: range.lowerBound, right: range.upperBound)
    }

    private func mapped(_ keyPath: WritableKeyPath<GestureTuning, Float>, range: (Float, Float)) -> Binding<Double> {
        mappedValue(get: { $0[keyPath: keyPath] }, set: { $0[keyPath: keyPath] = $1 }, left: range.0, right: range.1)
    }

    private func mappedValue(get: @escaping (GestureTuning) -> Float,
                             set: @escaping (inout GestureTuning, Float) -> Void,
                             left: Float, right: Float) -> Binding<Double> {
        Binding<Double>(
            get: {
                let v = get(store.tuning)
                let t = (v - left) / (right - left)
                return Double(min(max(t, 0), 1))
            },
            set: { t in
                let v = left + (right - left) * Float(t)
                store.updateTuning { set(&$0, v) }
            }
        )
    }

    /// One "protection" knob drives the whole veto family proportionally.
    /// Advanced users can still pull the individual fields apart below.
    private var protectionBinding: Binding<Double> {
        Binding<Double>(
            get: {
                // Canonical field: pinch spread threshold, 0.06 (loose) → 0.008 (strict)
                let t = (0.06 - Double(store.tuning.pinchSpreadThreshold)) / (0.06 - 0.008)
                return min(max(t, 0), 1)
            },
            set: { t in
                store.updateTuning { tuning in
                    tuning.pinchSpreadThreshold      = Float(0.06 - (0.06 - 0.008) * t)
                    tuning.pinchFrameSpreadThreshold = max(0.003, tuning.pinchSpreadThreshold * 0.55)
                    tuning.swipeCoherenceThreshold   = Float(0.12 + (0.50 - 0.12) * t)
                    tuning.candidateFrames           = Int((2.0 + 3.0 * t).rounded())
                }
            }
        )
    }

    /// Repeat rate drives both the distance and the pause between repeats.
    private var repeatRateBinding: Binding<Double> {
        Binding<Double>(
            get: {
                let t = (0.06 - Double(store.tuning.continuousStepThreshold)) / (0.06 - 0.012)
                return min(max(t, 0), 1)
            },
            set: { t in
                store.updateTuning { tuning in
                    tuning.continuousStepThreshold = Float(0.06 - (0.06 - 0.012) * t)
                    tuning.continuousDebounce      = 0.20 - (0.20 - 0.03) * t
                }
            }
        )
    }

    /// One size slider sets all four margins; per-edge control lives in Advanced.
    private var edgeSizeBinding: Binding<Double> {
        Binding<Double>(
            get: {
                let m = store.tuning.edgeMargin
                let maxMargin = max(max(m.left, m.right), max(m.top, m.bottom))
                return min(max(Double(maxMargin) / 0.20, 0), 1)
            },
            set: { t in
                let v = Float(0.20 * t)
                store.updateTuning { tuning in
                    tuning.edgeMargin.left = v; tuning.edgeMargin.right = v
                    tuning.edgeMargin.top = v;  tuning.edgeMargin.bottom = v
                }
            }
        )
    }

    @ViewBuilder
    private func explainer(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 8)
    }

    // MARK: - Advanced

    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $showAdvanced) {
            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    SliderRow(label: L("Initial Threshold", "触发距离阈值"), value: tuningBinding(\.initialThreshold),
                              range: 0.005...0.05, format: "%.3f",
                              hint: L("How far fingers must travel before registering as a swipe.", "判定为轻扫所需的最小位移。"))
                    SliderRow(label: L("Fast Velocity Threshold", "快速速度阈值"), value: tuningBinding(\.fastVelocityThreshold),
                              range: 0.004...0.02, format: "%.3f",
                              hint: L("Base threshold for flick intent.", "识别为快速轻弹的速度基准。"))
                    SliderRow(label: L("Slow Velocity Threshold", "慢速速度阈值"), value: tuningBinding(\.slowVelocityThreshold),
                              range: 0.001...0.008, format: "%.3f",
                              hint: L("Base threshold for controlled slow intent.", "识别为慢速滑动的速度基准。"))
                    SliderRow(label: L("Angle Tolerance", "方向角度容差"), value: tuningBinding(\.swipeAngleTolerance),
                              range: 20...45, format: "%.0f°",
                              hint: L("Half-width of the direction cone. Lower = stricter.", "方向扇区半角，数值越小越严格。"))
                    StepperRow(label: L("Candidate Frames", "候选采样帧数"), value: tuningBinding(\.candidateFrames),
                               range: 1...12, hint: L("Frames analyzed before committing to a swipe.", "提交轻扫前需要分析的触控帧数。"))
                    SliderRow(label: L("Pinch Spread Threshold", "捏合扩散阈值"), value: tuningBinding(\.pinchSpreadThreshold),
                              range: 0.005...0.2, format: "%.3f",
                              hint: L("Total finger-spread change that cancels a swipe as a pinch.", "指距总变化超过该值则判为捏合并取消轻扫。"))
                    SliderRow(label: L("Pinch Frame Spread", "单帧捏合变化"), value: tuningBinding(\.pinchFrameSpreadThreshold),
                              range: 0.003...0.1, format: "%.3f",
                              hint: L("Per-frame spread change that cancels instantly.", "单帧指距变化超过该值立即取消轻扫。"))
                    SliderRow(label: L("Swipe Coherence", "多指同向一致性"), value: tuningBinding(\.swipeCoherenceThreshold),
                              range: 0.1...1.0, format: "%.2f",
                              hint: L("How uniformly fingers must move. 1.0 = perfectly aligned.", "多指移动方向的一致程度，1.0 表示完全一致。"))
                    SliderRow(label: L("Tap & Hold Duration", "轻触长按时长"), value: tuningBinding(\.tapHoldDuration),
                              range: 0.3...3.0, format: "%.2fs",
                              hint: L("How long fingers must rest motionless to fire a Tap & Hold.", "手指静止停放多久后触发“轻触长按”。"))

                    SliderRow(label: L("Continuous Step", "连续步进距离"), value: tuningBinding(\.continuousStepThreshold),
                              range: 0.005...0.08, format: "%.3f",
                              hint: L("Distance per repeat of a continuous action.", "连续手势每重复一次所需的位移。"))
                    SliderRow(label: L("Continuous Debounce", "连续触发间隔"), value: tuningBinding(\.continuousDebounce),
                              range: 0.0...0.25, format: "%.2fs",
                              hint: L("Minimum time between repeats.", "连续重复触发之间的最短间隔时间。"))
                    if store.tuning.edgeMarginEnabled {
                        marginSlider(label: L("Left Edge", "左边缘防误触"),   keyPath: \.edgeMargin.left)
                        marginSlider(label: L("Right Edge", "右边缘防误触"),  keyPath: \.edgeMargin.right)
                        marginSlider(label: L("Top Edge", "上边缘防误触"),    keyPath: \.edgeMargin.top)
                        marginSlider(label: L("Bottom Edge", "下边缘防误触"), keyPath: \.edgeMargin.bottom)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        } label: {
            Label(L("Advanced — raw values", "高级 — 原始参数"), systemImage: "gearshape.2")
                .font(.headline)
        }
    }

    /// Margin stored as fraction 0.0–0.20, slider displays 0–20 %.
    @ViewBuilder
    private func marginSlider(label: String, keyPath: WritableKeyPath<GestureTuning, Float>, range: ClosedRange<Double> = 0...20, hint: String = "") -> some View {
        let resolvedHint = hint.isEmpty ? L("Ignore touches starting in this edge zone.", "忽略从该边缘区域开始的触碰。") : hint
        let percentBinding = Binding<Double>(
            get: { Double(store.tuning[keyPath: keyPath]) * 100 },
            set: { newValue in store.updateTuning { $0[keyPath: keyPath] = Float(newValue / 100) } }
        )
        SliderRow(
            label: label,
            value: percentBinding,
            range: range,
            format: "%.0f%%",
            hint: resolvedHint
        )
    }
}

// MARK: - Friendly Slider

/// Plain-language 0–1 slider: a title, one sentence of context, and words
/// instead of numbers at the ends.
struct FriendlySlider: View {
    let title: String
    let subtitle: String
    let leftLabel: String
    let rightLabel: String
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.body.weight(.medium))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Text(leftLabel)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: 90, alignment: .trailing)
                Slider(value: $value, in: 0...1)
                Text(rightLabel)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: 90, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

// MARK: - Tuning Section

struct TuningSection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.headline)
                .padding(.bottom, 2)

            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    content()
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: - Slider Row (advanced)

struct SliderRow<T: BinaryFloatingPoint>: View {
    let label: String
    @Binding var value: T
    let range: ClosedRange<T>
    let format: String
    let hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                    .frame(width: 190, alignment: .leading)
                Slider(value: Binding(get: { Double(value) }, set: { value = T($0) }), in: Double(range.lowerBound)...Double(range.upperBound))
                    .frame(maxWidth: 260)
                Text(String(format: format, Double(value)))
                    .monospacedDigit()
                    .frame(width: 75, alignment: .trailing)
            }
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 194)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

// MARK: - Stepper Row (advanced)

struct StepperRow: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                    .frame(width: 190, alignment: .leading)
                Stepper(value: $value, in: range) {
                    Text("\(value)")
                        .monospacedDigit()
                        .frame(width: 30)
                }
            }
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 194)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

// MARK: - Angle Tolerance Compass

struct AngleToleranceCompass: View {
    let angleDegrees: Double   // half-width of each cone (20–45)

    private struct DirectionInfo {
        let angle: Double   // math angle in radians (0=right, CCW positive)
        let label: String
        let color: Color
    }

    private var directions: [DirectionInfo] {
        [
            DirectionInfo(angle:  .pi / 2, label: L("Up", "上"),    color: .blue),
            DirectionInfo(angle: -.pi / 2, label: L("Down", "下"),  color: .purple),
            DirectionInfo(angle:  .pi,     label: L("Left", "左"),  color: .green),
            DirectionInfo(angle:  0,       label: L("Right", "右"), color: .orange),
        ]
    }

    var body: some View {
        GeometryReader { geo in
            let size   = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = size * 0.40
            let rad    = angleDegrees * .pi / 180
            let halfDead = (.pi / 2 - 2 * rad) / 2   // dead zone half-arc per diagonal

            ZStack {
                // Outer circle background
                Circle()
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                    .frame(width: size * 0.84, height: size * 0.84)

                // Direction cones
                ForEach(Array(directions.enumerated()), id: \.offset) { _, dir in
                    coneSlice(center: center, radius: radius,
                              midAngle: dir.angle, halfArc: rad,
                              color: dir.color.opacity(0.30))
                }

                // Dead zone diagonals
                if halfDead > 0.01 {
                    let diagonals: [Double] = [45, 135, -45, -135].map { $0 * .pi / 180 }
                    ForEach(diagonals, id: \.self) { mid in
                        coneSlice(center: center, radius: radius,
                                  midAngle: mid, halfArc: halfDead,
                                  color: Color.secondary.opacity(0.10))
                    }
                }

                // Crosshair
                Path { p in
                    p.move(to: CGPoint(x: center.x - radius, y: center.y))
                    p.addLine(to: CGPoint(x: center.x + radius, y: center.y))
                    p.move(to: CGPoint(x: center.x, y: center.y - radius))
                    p.addLine(to: CGPoint(x: center.x, y: center.y + radius))
                }
                .stroke(Color.secondary.opacity(0.35), lineWidth: 0.5)

                // Cone boundary arc lines
                ForEach(Array(directions.enumerated()), id: \.offset) { _, dir in
                    Path { p in
                        let a1 = dir.angle - rad
                        let a2 = dir.angle + rad
                        let p1 = CGPoint(x: center.x + radius * cos(a1), y: center.y - radius * sin(a1))
                        let p2 = CGPoint(x: center.x + radius * cos(a2), y: center.y - radius * sin(a2))
                        p.move(to: center); p.addLine(to: p1)
                        p.move(to: center); p.addLine(to: p2)
                    }
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 0.5)
                }

                // Direction labels
                ForEach(Array(directions.enumerated()), id: \.offset) { _, dir in
                    let labelR = radius + 16.0
                    Text(dir.label)
                        .font(.caption2.bold())
                        .foregroundStyle(dir.color)
                        .position(
                            x: center.x + labelR * cos(dir.angle),
                            y: center.y - labelR * sin(dir.angle)
                        )
                }

                // "Dead Zone" text in top-right diagonal if there's room
                if halfDead > 0.06 {
                    let dzAngle = 45.0 * .pi / 180
                    let dzR = radius * 0.62
                    Text(L("Dead\nZone", "盲区"))
                        .font(.system(size: 8))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .position(
                            x: center.x + dzR * cos(dzAngle),
                            y: center.y - dzR * sin(dzAngle)
                        )
                }

                // Center dot
                Circle()
                    .fill(Color.primary.opacity(0.55))
                    .frame(width: 5, height: 5)
                    .position(center)
            }
            .animation(.easeInOut(duration: 0.2), value: angleDegrees)
        }
    }

    @ViewBuilder
    private func coneSlice(center: CGPoint, radius: Double, midAngle: Double, halfArc: Double, color: Color) -> some View {
        // SwiftUI canvas angles: 0 = right, clockwise positive; math: CCW positive, so negate
        let start = -(midAngle + halfArc)
        let end   = -(midAngle - halfArc)
        Path { path in
            path.move(to: center)
            path.addArc(center: center, radius: radius,
                        startAngle: .radians(start),
                        endAngle:   .radians(end),
                        clockwise: false)
            path.closeSubpath()
        }
        .fill(color)
    }
}

// MARK: - Trackpad Preview

struct TrackpadPreview: View {
    let singleCornerWidth, singleCornerHeight: Double
    let edgeLeft, edgeRight, edgeTop, edgeBottom: Double
    let forceLeft, forceRight, forceTop, forceBottom: Double

    @State private var dotPosition: CGPoint? = nil

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            let cw = w * singleCornerWidth
            let ch = h * singleCornerHeight

            let el = w * edgeLeft
            let er = w * edgeRight
            let et = h * edgeTop
            let eb = h * edgeBottom

            let fl = w * forceLeft
            let fr = w * forceRight
            let ft = h * forceTop
            let fb = h * forceBottom

            ZStack {
                // Trackpad body — mimics a real glass trackpad
                RoundedRectangle(cornerRadius: 14)
                    .fill(
                        LinearGradient(
                            colors: [Color(nsColor: .windowBackgroundColor).opacity(0.7),
                                     Color(nsColor: .controlBackgroundColor)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.35), lineWidth: 1))

                // Force Click margin zones
                if fl > 0 {
                    Rectangle()
                        .fill(Color.blue.opacity(0.12))
                        .frame(width: fl)
                        .frame(maxHeight: .infinity)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(Rectangle().fill(Color.blue.opacity(0.4)).frame(width: 1).frame(maxHeight: .infinity), alignment: .trailing)
                }
                if fr > 0 {
                    Rectangle()
                        .fill(Color.blue.opacity(0.12))
                        .frame(width: fr)
                        .frame(maxHeight: .infinity)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .overlay(Rectangle().fill(Color.blue.opacity(0.4)).frame(width: 1).frame(maxHeight: .infinity), alignment: .leading)
                }
                if ft > 0 {
                    Rectangle()
                        .fill(Color.blue.opacity(0.12))
                        .frame(height: ft)
                        .frame(maxWidth: .infinity)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .overlay(Rectangle().fill(Color.blue.opacity(0.4)).frame(height: 1).frame(maxWidth: .infinity), alignment: .bottom)
                }
                if fb > 0 {
                    Rectangle()
                        .fill(Color.blue.opacity(0.12))
                        .frame(height: fb)
                        .frame(maxWidth: .infinity)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .overlay(Rectangle().fill(Color.blue.opacity(0.4)).frame(height: 1).frame(maxWidth: .infinity), alignment: .top)
                }

                // Edge margin zones (drawn over force click zones)
                if el > 0 {
                    Rectangle()
                        .fill(Color.orange.opacity(0.18))
                        .frame(width: el)
                        .frame(maxHeight: .infinity)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(Rectangle().fill(Color.orange.opacity(0.6)).frame(width: 1).frame(maxHeight: .infinity), alignment: .trailing)
                }
                if er > 0 {
                    Rectangle()
                        .fill(Color.orange.opacity(0.18))
                        .frame(width: er)
                        .frame(maxHeight: .infinity)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .overlay(Rectangle().fill(Color.orange.opacity(0.6)).frame(width: 1).frame(maxHeight: .infinity), alignment: .leading)
                }
                if et > 0 {
                    Rectangle()
                        .fill(Color.orange.opacity(0.18))
                        .frame(height: et)
                        .frame(maxWidth: .infinity)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .overlay(Rectangle().fill(Color.orange.opacity(0.6)).frame(height: 1).frame(maxWidth: .infinity), alignment: .bottom)
                }
                if eb > 0 {
                    Rectangle()
                        .fill(Color.orange.opacity(0.18))
                        .frame(height: eb)
                        .frame(maxWidth: .infinity)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .overlay(Rectangle().fill(Color.orange.opacity(0.6)).frame(height: 1).frame(maxWidth: .infinity), alignment: .top)
                }

                // Single-finger corner boxes (independent horizontal width & vertical height)
                ForEach(TrackpadZone.cornerCases, id: \.self) { corner in
                    let left = corner == .topLeft || corner == .bottomLeft
                    let top = corner == .topLeft || corner == .topRight
                    Rectangle()
                        .fill(Color.purple.opacity(0.10))
                        .overlay(Rectangle().strokeBorder(Color.purple, lineWidth: 1.5))
                        .frame(width: cw, height: ch)
                        .position(x: left ? cw / 2 : w - cw / 2,
                                  y: top ? ch / 2 : h - ch / 2)
                }

                // Hover dot
                if let pos = dotPosition {
                    let inSingleCorner = (pos.x < cw || pos.x > w - cw) && (pos.y < ch || pos.y > h - ch)
                    let inEdgeMargin = pos.x < el || pos.x > w - er || pos.y < et || pos.y > h - eb
                    let inForceZone = pos.x < fl || pos.x > w - fr || pos.y < ft || pos.y > h - fb

                    let dotColor: Color = inSingleCorner
                        ? .purple
                        : (inEdgeMargin ? .orange : (inForceZone ? .blue : .green))

                    Circle()
                        .fill(dotColor)
                        .shadow(color: dotColor.opacity(0.5), radius: 4)
                        .frame(width: 12, height: 12)
                        .offset(x: pos.x - w / 2, y: pos.y - h / 2)
                        .animation(.easeOut(duration: 0.05), value: pos)
                }

                // Margin labels
                Group {
                    if el > 24 { Text(String(format: "%.0f%%", edgeLeft * 100))
                        .font(.system(size: 9)).foregroundStyle(.orange.opacity(0.8))
                        .frame(maxHeight: .infinity, alignment: .center)
                        .frame(width: el)
                        .frame(maxWidth: .infinity, alignment: .leading) }
                    if er > 24 { Text(String(format: "%.0f%%", edgeRight * 100))
                        .font(.system(size: 9)).foregroundStyle(.orange.opacity(0.8))
                        .frame(maxHeight: .infinity, alignment: .center)
                        .frame(width: er)
                        .frame(maxWidth: .infinity, alignment: .trailing) }
                }

                // Helper label at bottom
                VStack {
                    Spacer()
                    Text(L("Move cursor here to preview", "将指针移至此处预览分区"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc): dotPosition = loc
                case .ended:           dotPosition = nil
                }
            }
        }
    }
}
