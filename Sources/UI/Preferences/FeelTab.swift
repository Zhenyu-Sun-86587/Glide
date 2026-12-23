import SwiftUI

// ─────────────────────────────────────────────
// MARK: - FeelTab
//
// Preferences tab for Surface Feel — tactile trackpad textures and procedural audio.
// Built from PreferencesKit like every other page.
// ─────────────────────────────────────────────

struct FeelTab: View {
    @EnvironmentObject var store: PreferencesStore
    @ViewState private var showAdvanced = false

    private var settings: SurfaceFeelSettings { store.surfaceFeel }
    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    var body: some View {
        PreferencesPage(symbol: "waveform",
                        title: L("Surface Feel", "表面触感"),
                        summary: L("Feel a texture as your finger moves.", "手指移动时感受表面纹理。"),
                        isOn: binding(\.enabled)) {
            materialSection
            scopeSection
            outputChannelsSection
            hapticSection
            if settings.soundEnabled {
                audioSection
            }
            advancedSection
            ResetSection(title: L("Reset Surface Feel to Defaults", "恢复表面触感默认设置")) { store.resetSurfaceFeel() }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: settings.enabled)
    }

    // MARK: - Scope Section

    private var scopeSection: some View {
        Section {
            Picker(L("Active for", "生效范围"), selection: binding(\.contactScope)) {
                ForEach(SurfaceFeelContactScope.allCases, id: \.self) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text(L("Where You Feel It", "触感区域"))
        } footer: {
            Hint(scopeExplainer)
        }
    }

    private var scopeExplainer: String {
        switch settings.contactScope {
        case .both:
            return L("Pointer and scrolling.", "移动指针和滚动时。")
        case .cursor:
            return L("Pointer only.", "仅移动指针时。")
        case .scroll:
            return L("Scrolling only — like a notched wheel.", "仅滚动时，类似有刻度的滚轮。")
        }
    }

    // MARK: - Output Channels

    private var outputChannelsSection: some View {
        Section(L("Output", "输出")) {
            if !store.hapticFeedbackEnabled {
                soundOnlyNote
            }
            Toggle(isOn: binding(\.soundEnabled)) {
                RowLabel(title: L("Texture sound", "纹理声音"),
                         info: L("Tiny sound grains that match the surface relief. Works with haptics, or alone.", "用细小的声音模拟表面起伏，可单独使用或搭配触感。"))
            }
        }
    }

    private var soundOnlyNote: some View {
        HStack(alignment: .top, spacing: 10) {
            StatusLabel(text: L("Haptics are off, so you'll only hear it.", "触感已关闭，仅播放声音。"), kind: .warning)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(L("Turn On", "开启")) { store.updateHapticFeedback(true) }
        }
    }

    // MARK: - Material Section

    private var materialSection: some View {
        Section {
            VStack(spacing: 8) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                    GridItem(.flexible(), spacing: 10)],
                          spacing: 10) {
                    ForEach(Material.presets, id: \.name) { preset in
                        materialTile(name: preset.name,
                                     isSelected: settings.material.lowercased() == preset.name)
                    }
                }
            }
            .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 12) {
                ResponseMapView(materialKey: settings.material.lowercased(),
                                specLine: specLine) { normX, normY in
                    let (h, _) = HapticField.sample(material: settings.material, x: normX, y: normY)
                    let strength: HapticStrength = (h >= 0.85) ? .strong : (h >= 0.40 ? .medium : .weak)
                    if store.hapticFeedbackEnabled {
                        HapticEngine.shared.pulse(strength)
                    }
                    if store.surfaceFeel.soundEnabled {
                        TextureSound.shared.play(strength: strength, h: Double(h))
                    } else {
                        TextureSound.shared.preview(materialKey: settings.material)
                    }
                }
            }
        } header: {
            Text(L("Material", "材质"))
        } footer: {
            Hint(L("Click to feel it. Drag across the map to explore.", "点按体验触感，拖动探索纹理。"))
        }
    }

    private func materialTile(name: String, isSelected: Bool) -> some View {
        Button {
            store.updateSurfaceFeel { $0.material = name }
            auditionMaterial(name)
        } label: {
            HStack(spacing: 10) {
                Group {
                    if let img = TextureArt.image(for: name) {
                        Image(nsImage: img)
                            .interpolation(.none)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Color.secondary.opacity(0.15)
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(Material.displayName(for: name))
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundColor(.primary)
                        Spacer()
                        if isSelected {
                            Image(systemName: "speaker.wave.2.fill")
                                .foregroundStyle(Color.accentColor.opacity(0.8))
                                .font(.caption2)
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                                .font(.subheadline)
                        }
                    }
                    Text(TextureArt.subtitle(for: name))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(8)
            .background(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var specLine: String {
        let mat = Material.preset(named: settings.material) ?? .felt
        return String(format: L("grain %.1f mm · ≤%.0f ticks/s", "纹理间距 %.1f mm · 每秒最多 %.0f 次"), mat.toothMM, mat.maxTickRate)
    }

    private func auditionMaterial(_ name: String) {
        let mat = Material.preset(named: name) ?? .felt
        let hapticsOn = store.hapticFeedbackEnabled
        let soundOn = store.surfaceFeel.soundEnabled
        // Coordinated 5-tick physical swipe simulation (accelerating then decelerating)
        let intervals: [Double] = [0.0, 0.045, 0.095, 0.155, 0.225]
        let strengths = mat.effectiveStrengths
        for (i, t) in intervals.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak store] in
                guard store != nil else { return }
                let s = strengths[i % strengths.count]
                if hapticsOn {
                    HapticEngine.shared.pulse(s)
                }
                if soundOn {
                    TextureSound.shared.play(strength: s, h: Double(i) / Double(intervals.count - 1))
                }
            }
        }
        if !soundOn {
            TextureSound.shared.preview(materialKey: name)
        }
    }

    // MARK: - Haptic Section

    private var hapticSection: some View {
        Section(L("Feel", "手感调校")) {
            FriendlySlider(
                title: L("Texture intensity", "纹理力度"),
                info: L("Strength ceiling for surface pulses across the trackpad.", "触控板表面反馈的最大力度。"),
                leftLabel: L("Subtle", "细微"),
                rightLabel: L("Pronounced", "明显"),
                value: binding(\.intensity)
            )

            FriendlySlider(
                title: L("Surface roughness", "粗糙度"),
                info: L("Amplitude of relief peaks and surface grain.", "表面峰值和颗粒的起伏幅度。"),
                leftLabel: L("Smooth", "平滑"),
                rightLabel: L("Rough", "粗糙"),
                value: binding(\.roughness)
            )

            FriendlySlider(
                title: L("Pattern spacing", "纹理间距"),
                info: L("Density of the surface grain spacing.", "调整表面颗粒之间的距离。"),
                leftLabel: L("Dense", "密集"),
                rightLabel: L("Spaced", "稀疏"),
                value: mappedPatternSpacing
            )

            Toggle(L("Scale strength with finger pressure", "根据手指压力调整强度"), isOn: binding(\.pressSizeScaling))
        }
    }

    private var mappedPatternSpacing: Binding<Double> {
        Binding(
            get: { (settings.patternSpacing - 0.5) / 1.5 },
            set: { norm in
                let val = 0.5 + norm * 1.5
                store.updateSurfaceFeel { $0.patternSpacing = val }
            }
        )
    }

    // MARK: - Audio Section

    private var audioSection: some View {
        Section(L("Sound", "声音")) {
                Picker(L("Audio Profile", "音色方案"), selection: Binding(
                    get: { settings.resolvedAudioProfile },
                    set: { profile in
                        store.updateSurfaceFeel { $0.audioProfile = profile.rawValue }
                        TextureSound.shared.preview(materialKey: settings.material)
                    }
                )) {
                    ForEach(SoundProfile.allCases, id: \.self) { prof in
                        Text(prof.displayName).tag(prof)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 12) {
                    WaveformThumb(profile: settings.resolvedAudioProfile)
                        .frame(width: 80, height: 36)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(settings.resolvedAudioProfile.blurb)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                    FriendlySlider(
                    title: L("Sound volume", "音量"),
                    info: L("Master acoustic level for surface audio ticks.", "表面纹理的整体音量。"),
                    leftLabel: L("Quiet", "轻"),
                    rightLabel: L("Loud", "响"),
                    value: binding(\.soundVolume)
                )

                    FriendlySlider(
                    title: L("Tone color", "音色"),
                    info: L("Lowpass filtering from warm body to crisp transient attack.", "调整声音的明亮程度。"),
                    leftLabel: L("Mellow", "柔和"),
                    rightLabel: L("Bright", "明亮"),
                    value: binding(\.tone)
                )
        }
    }

    // MARK: - Advanced Section

    private var advancedSection: some View {
        FineTuneSection(isExpanded: $showAdvanced) {
                    FriendlySlider(
                        title: L("Soft response", "柔化响应"),
                        info: L("Temporal smoothing of the relief signal (crisp transients vs soft body).", "平滑表面起伏，调整瞬间反馈的锐利程度。"),
                        leftLabel: L("Crisp", "清脆"),
                        rightLabel: L("Soft", "柔和"),
                        value: binding(\.softResponse)
                    )

                            FriendlySlider(
                        title: L("Minimum force", "最小压力"),
                        info: L("App force units — relief below this stays silent.", "低于该阈值时不提供反馈。"),
                        leftLabel: L("Low threshold", "低阈值"),
                        rightLabel: L("High threshold", "高阈值"),
                        value: mappedMinForce
                    )

                            FriendlySlider(
                        title: L("Maximum force", "最大压力"),
                        info: L("App force reference for full-scale strength.", "达到最大触感强度所需的压力。"),
                        leftLabel: L("Sensitive", "灵敏"),
                        rightLabel: L("Firm", "较重"),
                        value: mappedMaxForce
                    )
        }
    }

    private var mappedMinForce: Binding<Double> {
        Binding(
            get: { (settings.minForce - 0.10) / 18.90 },
            set: { norm in
                let val = 0.10 + norm * 18.90
                store.updateSurfaceFeel { $0.minForce = val }
            }
        )
    }

    private var mappedMaxForce: Binding<Double> {
        Binding(
            get: { (settings.maxForce - 0.10) / 18.90 },
            set: { norm in
                let val = 0.10 + norm * 18.90
                store.updateSurfaceFeel { $0.maxForce = val }
            }
        )
    }

    // MARK: - Helpers

    private func binding<T>(_ keyPath: WritableKeyPath<SurfaceFeelSettings, T>) -> Binding<T> {
        Binding(
            get: { store.surfaceFeel[keyPath: keyPath] },
            set: { val in store.updateSurfaceFeel { $0[keyPath: keyPath] = val } }
        )
    }

}

// ─────────────────────────────────────────────
// MARK: - ResponseMapView
// ─────────────────────────────────────────────

/// The haptic response map: the material's relief field rendered as the
/// renderer sees it. Brightness is force, pale bloom is softness, orange
/// marks Strong Tap-eligible relief (h ≥ 0.85).
/// Matches Feel My Mac's tactile canvas and interactive touch auditioning.
private struct ResponseMapView: View {
    let materialKey: String
    let specLine: String
    var onAuditionCell: ((Float, Float) -> Void)? = nil

    @ViewState private var hoverPoint: CGPoint? = nil
    @ViewState private var isTouching = false
    @ViewState private var lastCell: (Int, Int)? = nil
    @ViewState private var lastAuditionTime: CFAbsoluteTime = 0
    @ViewState private var lastAuditionLocation: CGPoint? = nil

    private let canvasDimension: CGFloat = 300

    private var displayName: String {
        Material.displayName(for: materialKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header: Name + Subtitle on left, "Haptic response map" pill on right
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(displayName)
                            .font(.title2.weight(.semibold))
                        InfoButton(text: TextureArt.specCaption(for: materialKey) + "\n\n" + specLine)
                    }
                        .foregroundColor(.primary)
                    Text(TextureArt.subtitle(for: materialKey))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                    Text(L("Haptic response map", "触感分布图"))
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.12))
                .clipShape(Capsule())
            }

            // Interactive Texture Area Canvas (Centered 1:1 Square)
            HStack {
                Spacer()
                ZStack {
                    if let img = TextureArt.image(for: materialKey) {
                        Image(nsImage: img)
                            .interpolation(.none)
                            .resizable()
                            .aspectRatio(1, contentMode: .fit)
                    } else {
                        Color(red: 0.12, green: 0.13, blue: 0.18)
                    }

                    // Touch bloom halo overlay tracking finger or cursor
                    if let p = hoverPoint {
                        Circle()
                            .fill(
                                RadialGradient(
                                    gradient: Gradient(colors: [
                                        Color.white.opacity(0.55),
                                        Color.white.opacity(0.20),
                                        Color.clear
                                    ]),
                                    center: .center,
                                    startRadius: 0,
                                    endRadius: canvasDimension * 0.14
                                )
                            )
                            .frame(width: canvasDimension * 0.28, height: canvasDimension * 0.28)
                            .position(p)
                            .allowsHitTesting(false)
                            .blendMode(.plusLighter)
                    }
                }
                .frame(width: canvasDimension, height: canvasDimension)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            isTouching = true
                            let p = val.location
                            let clampedX = min(max(p.x, 0), canvasDimension)
                            let clampedY = min(max(p.y, 0), canvasDimension)
                            hoverPoint = CGPoint(x: clampedX, y: clampedY)

                            let now = CFAbsoluteTimeGetCurrent()
                            let dist: CGFloat
                            if let lastLoc = lastAuditionLocation {
                                dist = hypot(clampedX - lastLoc.x, clampedY - lastLoc.y)
                            } else {
                                dist = 999
                            }

                            let cellX = Int(clampedX / canvasDimension * 48)
                            let cellY = Int(clampedY / canvasDimension * 48)
                            let cellChanged = (lastCell?.0 != cellX || lastCell?.1 != cellY)

                            // Rate limit auditions to smooth musical cadence (at least 38ms between notes, or ~8pt travel)
                            if cellChanged && (dist >= 7.0 || now - lastAuditionTime >= 0.040) {
                                lastCell = (cellX, cellY)
                                lastAuditionLocation = CGPoint(x: clampedX, y: clampedY)
                                lastAuditionTime = now
                                let normX = Float(clampedX / canvasDimension)
                                let normY = Float(clampedY / canvasDimension)
                                onAuditionCell?(normX, normY)
                            }
                        }
                        .onEnded { _ in
                            isTouching = false
                            withAnimation(.easeOut(duration: 0.25)) {
                                hoverPoint = nil
                            }
                            lastCell = nil
                            lastAuditionLocation = nil
                        }
                )
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        let clampedX = min(max(location.x, 0), canvasDimension)
                        let clampedY = min(max(location.y, 0), canvasDimension)
                        hoverPoint = CGPoint(x: clampedX, y: clampedY)
                    case .ended:
                        if !isTouching {
                            hoverPoint = nil
                        }
                    }
                }
                Spacer()
            }


        }
        .padding(.vertical, 8)
    }
}

// ─────────────────────────────────────────────
// MARK: - WaveformThumb
// ─────────────────────────────────────────────

/// Stylized waveform thumbnail for a sound profile card.
private struct WaveformThumb: View {
    let profile: SoundProfile

    var body: some View {
        Canvas { ctx, size in
            let n = 72
            var path = Path()
            for i in 0..<n {
                let t = Double(i) / Double(n - 1)
                let v = sample(t)
                let p = CGPoint(x: t * size.width,
                                y: size.height / 2 - v * size.height * 0.42)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            ctx.stroke(path, with: .color(Color.accentColor), lineWidth: 1.5)
        }
    }

    private func sample(_ t: Double) -> Double {
        switch profile {
        case .tactile:
            return (lcgNoise(Int(t * 1000), seed: 3) * 0.9) * exp(-t * 7)
        case .tonal:
            return sin(t * 22 * .pi) * exp(-t * 3.5)
        case .rounded:
            let attack = smoothstep(0, 0.3, t)
            return sin(t * 14 * .pi) * attack * exp(-t * 3)
        case .melodic:
            let attack = smoothstep(0, 0.22, t)
            let decay = exp(-t * 2.2)
            let freq = 12.0 + 3.5 * t
            return sin(t * freq * .pi) * attack * decay * 0.85
        }
    }

    private func lcgNoise(_ i: Int, seed: Int) -> Double {
        var s = UInt64(i &* 1103515245 &+ seed &+ 12345)
        s = s &* 6364136223846793005 &+ 1442695040888963407
        let w = UInt32(truncatingIfNeeded: s >> 32)
        return Double(w) / Double(UInt32.max) * 2 - 1
    }

    private func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(max((x - e0) / (e1 - e0), 0), 1)
        return t * t * (3 - 2 * t)
    }
}
