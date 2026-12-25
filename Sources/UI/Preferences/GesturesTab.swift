import SwiftUI

// ─────────────────────────────────────────────
// MARK: - GesturesTab
//
// Every trigger → action binding in one place: trackpad gestures grouped by
// finger count, then global keyboard shortcuts. Searchable from the toolbar,
// filterable by finger count; the editor sits on the right.
// ─────────────────────────────────────────────

/// What the gesture list shows.
private enum RuleFilter: Hashable {
    case all, fingers(Int), keyboard
}

struct GesturesTab: View {
    @EnvironmentObject var store: PreferencesStore
    @ViewState private var selectedRule: GestureRule.ID? = nil
    @ViewState private var searchText = ""
    @ViewState private var filter: RuleFilter = .all
    @ViewState private var renameTarget: GestureRule.ID? = nil
    @ViewState private var renameText = ""

    private func matches(_ rule: GestureRule) -> Bool {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        return rule.localizedDisplayName.lowercased().contains(q)
            || rule.action.localizedName.lowercased().contains(q)
            || rule.direction.localizedName.lowercased().contains(q)
            || rule.displayName.lowercased().contains(q)
            || rule.action.rawValue.lowercased().contains(q)
            || rule.direction.rawValue.lowercased().contains(q)
            || (rule.direction == .polyline && (rule.polylineCode.lowercased() == q ||
                StrokePattern.arrows(rule.polylineCode).contains(q)))
            || (rule.triggerShortcut?.displayString.lowercased().contains(q) ?? false)
    }

    private var visibleGroups: [(fingers: Int, rules: [GestureRule])] {
        if filter == .keyboard { return [] }
        return store.rulesGroupedByFingers().compactMap { group in
            if case .fingers(let f) = filter, group.fingers != f { return nil }
            let rules = group.rules.filter(matches)
            return rules.isEmpty ? nil : (fingers: group.fingers, rules: rules)
        }
    }

    private var visibleKeyboardRules: [GestureRule] {
        switch filter {
        case .all, .keyboard: return store.keyboardRules.filter(matches)
        case .fingers:        return []
        }
    }

    private var isEmpty: Bool { visibleGroups.isEmpty && visibleKeyboardRules.isEmpty }

    var body: some View {
        HSplitView {
            // ── Left: rule list ──
            VStack(spacing: 0) {
                Picker(L("Show", "显示"), selection: $filter) {
                    Text(L("All", "全部")).tag(RuleFilter.all)
                    ForEach(1...5, id: \.self) { n in
                        Text("\(n)").tag(RuleFilter.fingers(n))
                            .help(L("\(n)-finger gestures", "\(n) 指手势"))
                    }
                    Image(systemName: "keyboard").tag(RuleFilter.keyboard)
                        .help(L("Keyboard shortcuts", "键盘快捷键"))
                        .accessibilityLabel(L("Keyboard shortcuts", "键盘快捷键"))
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(10)

                List(selection: $selectedRule) {
                    ForEach(visibleGroups, id: \.fingers) { group in
                        Section(L("\(group.fingers) Fingers", "\(group.fingers) 指")) {
                            ForEach(group.rules) { rule in
                                RuleRow(rule: rule)
                                    .tag(rule.id)
                                    .contextMenu { contextMenu(for: rule) }
                            }
                        }
                    }
                    if !visibleKeyboardRules.isEmpty {
                        Section(L("Keyboard Shortcuts", "键盘快捷键")) {
                            ForEach(visibleKeyboardRules) { rule in
                                RuleRow(rule: rule)
                                    .tag(rule.id)
                                    .contextMenu { contextMenu(for: rule) }
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .overlay {
                    if isEmpty { listEmptyState }
                }

                Divider()

                HStack {
                    addMenu
                    Spacer()
                    Text(L("\(store.rules.filter(\.isActive).count) active · \(store.rules.filter { !$0.isDraft }.count) total", "已启用 \(store.rules.filter(\.isActive).count) 条，共 \(store.rules.filter { !$0.isDraft }.count) 条"))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                        .monospacedDigit()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .frame(minWidth: 300, idealWidth: 340, maxWidth: 420)

            // ── Right: rule editor ──
            Group {
                if let id = selectedRule,
                   let idx = store.rules.firstIndex(where: { $0.id == id }) {
                    RuleEditor(rule: $store.rules[idx], onDelete: {
                        selectedRule = nil
                        store.removeRule(id)
                    }, onDuplicate: {
                        if let newID = store.duplicateRule(id) { selectedRule = newID }
                    })
                    .id(id)
                } else {
                    EmptyHint(symbol: "hand.draw",
                              title: L("No Gesture Selected", "未选择手势"),
                              message: L("Pick a gesture or shortcut on the left, or add a new one.", "从左侧选择手势或快捷键，或添加新规则。"))
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: L("Search gestures", "搜索手势"))
        .alert(L("Rename Gesture", "重命名手势"), isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField(L("Name", "名称"), text: $renameText)
            Button(L("Rename", "确定")) {
                if let id = renameTarget { store.renameRule(id, to: renameText) }
                renameTarget = nil
            }
            Button(L("Cancel", "取消"), role: .cancel) { renameTarget = nil }
        } message: {
            Text(L("Give this gesture a name you'll recognize, like “Zoom out in Photos”. Leave empty to go back to the automatic name.", "为手势起一个易记的名字（如“在照片中缩小”），留空则恢复自动名称。"))
        }
    }

    private var addMenu: some View {
        Menu {
            Button(L("Trackpad Gesture", "触控板手势")) { addGesture() }
            Button(L("Keyboard Shortcut", "键盘快捷键")) { addShortcut() }
        } label: {
            Label(filter == .keyboard ? L("Add Shortcut", "添加快捷键") : L("Add Gesture", "添加手势"), systemImage: "plus")
        } primaryAction: {
            if filter == .keyboard { addShortcut() } else { addGesture() }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func addGesture() {
        let id = store.addRule()
        searchText = ""; filter = .all
        selectedRule = id
    }

    private func addShortcut() {
        searchText = ""
        selectedRule = store.addHotkey()
    }

    @ViewBuilder
    private func contextMenu(for rule: GestureRule) -> some View {
        Button(L("Rename…", "重命名…")) { beginRename(rule) }
        Button(L("Duplicate", "复制")) {
            if let newID = store.duplicateRule(rule.id) { selectedRule = newID }
        }
        Divider()
        Button(L("Delete", "删除"), role: .destructive) {
            if selectedRule == rule.id { selectedRule = nil }
            store.removeRule(rule.id)
        }
    }

    private func beginRename(_ rule: GestureRule) {
        renameText = rule.name ?? ""
        renameTarget = rule.id
    }

    private var listEmptyState: some View {
        Group {
            if !searchText.isEmpty {
                EmptyHint(symbol: "magnifyingglass", title: L("No Matches", "没有匹配的规则"),
                          message: L("Try a different search or filter.", "请尝试更换关键词或指数组筛选。"))
            } else if filter == .keyboard {
                EmptyHint(symbol: "keyboard", title: L("No Keyboard Shortcuts", "暂无全局快捷键"),
                          message: L("Add a global shortcut to run any Glide action from anywhere.", "添加全局快捷键，在任何应用中执行 Glide 操作。"))
            } else {
                EmptyHint(symbol: "hand.draw", title: L("No Gestures Yet", "尚无手势"),
                          message: L("Click Add Gesture to create your first one.", "点击左下角“添加手势”创建第一条规则。"))
            }
        }
    }
}

// MARK: - Rule Row

struct RuleRow: View {
    let rule: GestureRule
    @EnvironmentObject var store: PreferencesStore

    private var modifierSymbol: String? {
        switch rule.modifierFilter {
        case .shiftHeld:   return "⇧"
        case .controlHeld: return "⌃"
        case .optionHeld:  return "⌥"
        case .commandHeld: return "⌘"
        default:           return nil
        }
    }

    /// "⇧ Swipe Up · Fast · Safari" — the whole trigger in one readable line.
    private var triggerLine: String {
        var parts: [String] = []
        if rule.isKeyboardBinding {
            parts.append(rule.triggerShortcut?.displayString ?? L("No shortcut set", "未设置快捷键"))
        } else {
            parts.append([modifierSymbol, rule.direction.localizedName].compactMap { $0 }.joined(separator: " "))
            if rule.direction == .polyline { parts.append(StrokePattern.arrows(rule.polylineCode)) }
            if rule.direction.supportsZone(forFingers: rule.fingers) && rule.zone != .any { parts.append(rule.zone.localizedName) }
            if rule.direction.hasSpeed && rule.speed != .any { parts.append(rule.speed.localizedName) }
        }
        if rule.appFilter != nil { parts.append(store.appFilterLabel(for: rule.appFilter)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: rule.action.iconName)
                .font(.body.weight(.medium))
                .foregroundStyle(rule.isActive ? Color.accentColor : Color.secondary)
                .frame(width: 28, height: 28)
                .background((rule.isActive ? Color.accentColor : Color.secondary).opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(rule.localizedDisplayName)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 4) {
                    if !rule.isKeyboardBinding {
                        Image(systemName: rule.direction.iconName)
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                    Text(triggerLine)
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                if store.isRuleShadowed(rule) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                        .help(L("Overridden by another gesture with the same trigger", "被同触发条件的另一条规则覆盖"))
                }
                if !rule.isActive {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                        .help(rule.isDraft ? L("Not configured yet", "尚未配置完成") : (!rule.isEnabled ? L("Disabled", "已停用") : L("Inactive", "未生效")))
                }

                Toggle("", isOn: Binding(
                    get: { rule.isEnabled },
                    set: { newValue in
                        var updated = rule
                        updated.isEnabled = newValue
                        store.updateRule(updated)
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .help(rule.isEnabled ? L("Disable gesture", "停用手势") : L("Enable gesture", "启用手势"))
            }
        }
        .padding(.vertical, 4)
        .opacity(rule.isActive ? 1 : 0.6)
    }
}


// MARK: - Rule Editor

struct RuleEditor: View {
    @Binding var rule: GestureRule
    var onDelete: () -> Void = {}
    var onDuplicate: () -> Void = {}
    @EnvironmentObject var store: PreferencesStore
    @ViewState private var showMenuPicker = false
    @ViewState private var showConditions = false

    private var autoName: String {
        var copy = rule
        copy.name = nil
        return copy.localizedDisplayName
    }

    private static let categorizedActions = GestureAction.catalog.map { category, actions in
        (category, actions.filter { !Settings.isAppSwitcherAction($0) })
    }

    private static let continuousActions: [(String, [GestureAction])] = categorizedActions.compactMap { category, actions in
        let filtered = actions.filter {
            $0 != .openApp && $0 != .customMenuItem
                && $0 != .runShortcut && $0 != .runShellCommand && $0 != .runAppleScript
        }
        return filtered.isEmpty ? nil : (category, filtered)
    }

    private var supportsContinuousGestures: Bool {
        rule.direction == .swipeLeftRight || rule.direction == .swipeUpDown
    }

    private var reservedBanner: String? {
        guard store.appSwitcher.enabled else { return nil }
        return L("Plain 3-finger swipes left/right are reserved for App Switcher. Use a modifier key (e.g. Shift) here to assign a different action on the same swipe.",
                 "无修饰键的三指左右轻扫已保留给应用切换器。如需复用该方向，请搭配修饰键（如 Shift）。")
    }

    private static func reconcileZone(on rule: inout GestureRule) {
        if !rule.direction.supportsZone(forFingers: rule.fingers) {
            rule.zone = .any
        } else {
            let zones = rule.direction.availableZones(forFingers: rule.fingers)
            if !zones.contains(rule.zone), let fallback = zones.first {
                rule.zone = fallback
            }
        }
    }

    var body: some View {
        let _ = store.language
        VStack(spacing: 0) {

            // ── Header toolbar ──
            HStack(spacing: 12) {
                Image(systemName: rule.action.iconName)
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26)

                VStack(alignment: .leading, spacing: 1) {
                    TextField(autoName, text: Binding(
                        get: { rule.name ?? "" },
                        set: { newValue in
                            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
                            rule.name = trimmed.isEmpty ? nil : newValue
                        }
                    ))
                    .textFieldStyle(.plain)
                    .font(.headline)

                    Text(rule.name == nil ? L("Type to name this gesture", "输入以自定义名称") : autoName)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                if store.isRuleShadowed(rule) {
                    Label(L("Overridden", "已被覆盖"), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Toggle(rule.isEnabled ? L("Enabled", "已启用") : L("Disabled", "已停用"), isOn: $rule.isEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help(rule.isEnabled ? L("Disable gesture", "停用手势") : L("Enable gesture", "启用手势"))

                Button { onDuplicate() } label: {
                    Image(systemName: "square.on.square")
                }
                .buttonStyle(.borderless)
                .help(L("Duplicate gesture", "复制手势"))

                Button(role: .destructive) { onDelete() } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help(L("Delete gesture", "删除手势"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            // ── Reserved banner ──
            if let banner = reservedBanner,
               store.isDirectionReservedByAppSwitcher(fingers: rule.fingers, direction: rule.direction,
                                                      modifierFilter: rule.modifierFilter) {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.2.swap").foregroundStyle(.orange)
                    Text(banner).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.07))
                Divider()
            }

            // ── Trackpad gesture animation preview ──
            if !rule.isKeyboardBinding {
                VStack(spacing: 0) {
                    GestureAnimationView(rule: rule)
                        .padding(.vertical, 12)
                }
                .frame(maxWidth: .infinity)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
                Divider()
            }

            // ── Main form ──
            Form {

                // WHEN
                Section {
                    if rule.isKeyboardBinding {
                        LabeledContent(L("Shortcut", "快捷键")) {
                            VStack(alignment: .leading, spacing: 5) {
                                ShortcutRecorderView(shortcut: $rule.triggerShortcut)
                                if rule.triggerShortcut != nil && !rule.triggerIsRegisterable {
                                    Text(L("Include at least one modifier key (⌘ ⌥ ⌃ ⇧).", "请至少包含一个修饰键（⌘ ⌥ ⌃ ⇧）。"))
                                        .font(.caption).foregroundStyle(.orange)
                                } else {
                                    Text(L("Captured globally — avoid combos other apps rely on.", "全局生效，请避开其他应用常用的组合键。"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onChange(of: rule.triggerShortcut) {
                            if rule.triggerIsRegisterable && rule.action != .doNothing {
                                store.markRuleConfigured(rule.id)
                            }
                        }
                        .id(rule.id)
                    } else {
                        let availableDirections = GestureDirection.supportedDirections(forFingers: rule.fingers).filter {
                            !store.isDirectionReservedByAppSwitcher(fingers: rule.fingers, direction: $0,
                                                                    modifierFilter: rule.modifierFilter)
                        }

                        Picker(L("Fingers", "手指数"), selection: Binding(
                            get: { rule.fingers },
                            set: { newFingers in
                                var updated = rule
                                updated.fingers = newFingers
                                let validDirections = GestureDirection.supportedDirections(forFingers: newFingers).filter {
                                    !store.isDirectionReservedByAppSwitcher(fingers: newFingers, direction: $0,
                                                                            modifierFilter: updated.modifierFilter)
                                }
                                if !validDirections.contains(updated.direction), let fallback = validDirections.first {
                                    updated.direction = fallback
                                }
                                Self.reconcileZone(on: &updated)
                                if !(updated.direction == .swipeLeftRight || updated.direction == .swipeUpDown) {
                                    updated.continuous = false
                                }
                                rule = updated
                            }
                        )) {
                            if ![1, 2, 3, 4, 5].contains(rule.fingers) {
                                Text(L("\(rule.fingers) (unsupported)", "\(rule.fingers)（不支持）")).tag(rule.fingers).disabled(true)
                            }
                            ForEach([1, 2, 3, 4, 5], id: \.self) { f in Text("\(f)").tag(f) }
                        }
                        .pickerStyle(.segmented)

                        Picker(L("Gesture", "手势类型"), selection: Binding(
                            get: { rule.direction },
                            set: { newDirection in
                                var updated = rule
                                updated.direction = newDirection
                                if !(newDirection == .swipeLeftRight || newDirection == .swipeUpDown) {
                                    updated.continuous = false
                                }
                                Self.reconcileZone(on: &updated)
                                rule = updated
                            }
                        )) {
                            if !availableDirections.contains(rule.direction) {
                                Text(L("\(rule.direction.localizedName) (unavailable)", "\(rule.direction.localizedName)（不可用）"))
                                    .tag(rule.direction).disabled(true)
                            }
                            ForEach(availableDirections, id: \.self) { dir in
                                Label(dir.localizedName, systemImage: dir.iconName).tag(dir)
                            }
                        }

                        if rule.direction == .polyline {
                            StrokeEditor(code: Binding(get: { rule.polylineCode }, set: { rule.strokeCode = $0 }))
                        } else if rule.direction == .recorded {
                            StrokeRecordingButton(rule: $rule).id(rule.id)
                        }

                        Picker(L("Modifier", "修饰键"), selection: Binding(
                            get: { rule.modifierFilter },
                            set: { modifier in
                                var updated = rule
                                updated.modifierFilter = modifier
                                @MainActor func isReserved(_ direction: GestureDirection) -> Bool {
                                    store.isDirectionReservedByAppSwitcher(fingers: updated.fingers,
                                        direction: direction, modifierFilter: modifier)
                                }
                                if isReserved(updated.direction),
                                   let fallback = GestureDirection.supportedDirections(forFingers: updated.fingers)
                                    .first(where: { !isReserved($0) }) {
                                    updated.direction = fallback
                                    Self.reconcileZone(on: &updated)
                                }
                                rule = updated
                            }
                        )) {
                            ForEach(ModifierFilter.allCases, id: \.self) { m in
                                Text(m.localizedName).tag(m)
                            }
                        }

                        if rule.direction.hasSpeed {
                            Picker(L("Speed", "速度"), selection: $rule.speed) {
                                ForEach(GestureSpeed.allCases, id: \.self) { s in
                                    Text(s.localizedName).tag(s)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        if rule.direction.supportsZone(forFingers: rule.fingers) {
                            let zones = rule.direction.availableZones(forFingers: rule.fingers)
                            Picker(rule.fingers == 1 ? L("Trackpad Corner", "触控板角落") : L("Trackpad Zone", "触控板区域"), selection: $rule.zone) {
                                if !zones.contains(rule.zone) {
                                    Text(L("Choose a corner", "请选择角落")).tag(rule.zone).disabled(true)
                                }
                                ForEach(zones, id: \.self) { z in
                                    Text(z.localizedName).tag(z)
                                }
                            }
                            if rule.fingers == 1 {
                                let hint: String = {
                                    switch rule.direction {
                                    case .tap:
                                        return L("Tap to Click can also click the item under the pointer. Choose Tap & Hold for a deliberate corner action.",
                                                 "开启“轻点来点按”时可能会同时触发原生点击。若希望更稳妥，建议使用“轻触长按”。")
                                    case .click:
                                        return L("Physical press and release in this corner (observes without blocking native clicks). Tap to Click does not trigger Click. Adjust Corner Width / Height in Tuning.",
                                                 "在该角落物理按压并松开触发（仅观察不拦截原生点击，轻点不会误触发）。可在“灵敏度调校”中调整角落宽高。")
                                    case .forceClick:
                                        return L("Deep press (Force Touch stage 2) in this corner. Observes without blocking native Look Up or Force Click. Adjust Corner Width / Height in Tuning.",
                                                 "在该角落二段用力按压触发（仅观察不拦截原生查找或用力点按）。可在“灵敏度调校”中调整角落宽高。")
                                    default:
                                        return L("Rest one finger lightly in this corner. Adjust Tap & Hold Duration and Corner Width / Height in Tuning.",
                                                 "单指轻放在该角落不动即可触发。可在“灵敏度调校”中调整长按时长与角落宽高。")
                                    }
                                }()
                                Text(hint)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if store.trackPoint.enabled && store.trackPoint.activationMode == .doubleTapHold && rule.direction == .tap {
                                    Text(L("TrackPoint’s Double Tap & Hold reserves the first tap. Choose another TrackPoint activation mode to use this binding.",
                                           "小红点指针的“双击并按住”会保留第一次轻点。如需使用单指轻点，请更换小红点激活方式。"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else if rule.fingers == 2 && rule.direction == .forceClick {
                                Text(L("Land two fingers together and deep press. The selected zone uses their midpoint. On Force Touch trackpads with Secondary Click enabled, Glide uses real hardware pressure + Taptic detent.",
                                       "双指同时落指并用力按压（按双指中点判定分区）。在开启系统双指右键的 Force Touch 触控板上，Glide 会自动读取硬件真实压力并给出清脆二段震感。"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else if rule.direction.isDrawing {
                            VStack(alignment: .leading, spacing: 4) {
                                if rule.direction == .polyline {
                                    Text(L("Draw 2–5 straight segments with right-angle turns. Lift at the end.",
                                           "连续画 2 至 5 段直线，每次转直角，画完抬手。"))
                                } else if rule.direction == .recorded {
                                    Text(L("Repeat the stroke from the same end and in the same direction. Size and speed may vary.",
                                           "从同一端起笔，按录制方向画一笔。大小和速度可以变化。"))
                                } else {
                                    Text(L("Draw a circle about 2–3 cm across. Slight ovals and small gaps are fine.",
                                           "画一个直径约 2 至 3 厘米的圈，稍微椭圆或首尾留有间隙也可以。"))
                                }
                                Text(rule.fingers == 2
                                    ? L("Move both fingers together without twisting. Scrolling stays on. Use a modifier to avoid accidental triggers.",
                                        "两指保持间距一起移动，避免原地旋转。系统滚动仍然有效，建议搭配修饰键防误触。")
                                    : L("Start away from edge sliders. The pointer still moves. Use a modifier to avoid accidental triggers.",
                                        "请避开边缘滑条起笔。指针仍会移动，建议搭配修饰键防误触。"))
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        } else if rule.fingers == 2 && rule.direction == .tapHold && store.trackPoint.enabled && store.trackPoint.activationMode == .twoFingerHold {
                            Text(L("TrackPoint uses this hold. Choose another TrackPoint activation to use this binding.", "小红点指针已占用双指长按。更改小红点激活方式即可使用此绑定。"))
                                .font(.caption).foregroundStyle(.secondary)
                        } else if rule.fingers == 3 && (rule.direction == .tap || rule.direction == .doubleTap) {
                            Text(L("When Accessibility trackpad zoom is enabled, macOS reserves three-finger taps.", "启用辅助功能的触控板缩放后，三指轻点由 macOS 使用。"))
                                .font(.caption).foregroundStyle(.secondary)
                        } else if rule.direction == .pinch || rule.direction == .spread {
                            Text(rule.fingers == 2
                                 ? L("Pinch two fingers together or spread them apart anywhere on the trackpad (one-shot trigger; observes without blocking native zoom or scroll).",
                                     "在触控板任意位置双指捏合或张开触发（单次触发；仅观察，不拦截原生缩放或滚动）。")
                                 : L("Bring the fingers together or spread them apart to trigger once.",
                                     "将手指捏合或张开，触发一次。"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(L("When", "触发条件"))
                }

                // DO
                Section {
                    if rule.continuous && supportsContinuousGestures {
                        LabeledContent(L("Action", "执行动作")) {
                            Text(L("See Continuous Gestures below", "请在下方“连续手势”中配置")).foregroundStyle(.secondary)
                        }
                    } else {
                        primaryActionRows
                    }

                    HapticRow(
                        title: L("Haptic", "触感反馈"),
                        info: L("Overrides this gesture's haptic from Tuning › Haptics.", "仅为这条手势单独设置触感，覆盖调校中的默认值。"),
                        automaticLabel: L("From Tuning", "跟随调校设置"),
                        pattern: $rule.hapticPattern,
                        level: Binding(get: { Haptic.levelForRule(rule) },
                                       set: { rule.hapticIntensity = $0 }),
                        resolved: { Haptic.patternForRule(rule) })
                    if rule.hapticIntensity != nil {
                        HStack {
                            Spacer()
                            Button(L("Use Tuning intensity", "使用调校中的力度")) { rule.hapticIntensity = nil }
                                .controlSize(.small)
                        }
                    }

                    if supportsContinuousGestures {
                        Toggle(L("Continuous Gestures", "连续手势"), isOn: Binding(
                            get: { rule.continuous },
                            set: { enabled in
                                rule.continuous = enabled
                                if enabled { rule.reciprocalEnabled = false; rule.reciprocalAction = nil }
                            }
                        ))
                    }
                } header: {
                    Text(L("Do", "执行动作"))
                }

                // CONTINUOUS detail (only when toggled on)
                if rule.continuous && supportsContinuousGestures {
                    Section {
                        primaryActionRows

                        phaseActionRow(label: L("Swiping Forward", "正向滑动"),
                                       action: $rule.continuousPositiveAction,
                                       shortcut: $rule.continuousPositiveShortcut,
                                       keyboard: $rule.continuousPositiveKeyboard)

                        phaseActionRow(label: L("Swiping Back", "反向滑动"),
                                       action: $rule.continuousNegativeAction,
                                       shortcut: $rule.continuousNegativeShortcut,
                                       keyboard: $rule.continuousNegativeKeyboard)

                        phaseActionRow(label: L("On Release", "松开手指时"),
                                       action: $rule.continuousEndAction,
                                       shortcut: $rule.continuousEndShortcut,
                                       keyboard: $rule.continuousEndKeyboard)
                    } header: {
                        Text(L("Continuous Gestures", "连续手势"))
                    }
                }

                // CONDITIONS (collapsed by default)
                Section {
                    DisclosureGroup(L("Conditions", "生效条件"), isExpanded: $showConditions) {
                        Picker(L("App", "限定应用"), selection: $rule.appFilter) {
                            Text(L("Any App", "任意应用")).tag(String?.none)
                            Divider()
                            ForEach(store.runningApps()) { app in
                                Text(app.name).tag(String?.some(app.bundleID))
                            }
                        }

                        Picker(L("Window State", "窗口状态"), selection: $rule.windowStateFilter) {
                            ForEach(WindowStateFilter.allCases, id: \.self) { w in
                                Text(w.localizedName).tag(w)
                            }
                        }

                        if rule.direction.hasSpeed && !rule.continuous {
                            Toggle(L("Reverse Gesture Undoes Action", "反方向轻扫撤销动作"), isOn: $rule.reciprocalEnabled)

                            if rule.reciprocalEnabled {
                                Picker(L("Reverse Action", "反向动作"), selection: Binding<GestureAction>(
                                    get: { rule.reciprocalAction ?? rule.action.inverseAction ?? .doNothing },
                                    set: { rule.reciprocalAction = $0 }
                                )) {
                                    ForEach(Self.categorizedActions, id: \.0) { cat, actions in
                                        Section(GestureAction.localizedCategory(cat)) {
                                            ForEach(actions, id: \.self) { action in
                                                Label(action.localizedName, systemImage: action.iconName).tag(action)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

            }
            .formStyle(.grouped)
        }
        .onChange(of: rule.id) {
            showMenuPicker = false
            showConditions = false
        }
    }

    // MARK: - Action sub-editors

    private func selectAction(_ newValue: GestureAction) {
        guard newValue != rule.action else { return }
        rule.action = newValue
        if newValue == .customMenuItem  { rule.menuItemPath = nil }
        if newValue == .customShortcut  { rule.customShortcut = nil }
        if newValue == .advancedKeyboard { rule.advancedKeyboard = [] }
        if newValue == .runShortcut     { rule.shortcutName = nil }
        if newValue == .runShellCommand || newValue == .runAppleScript { rule.script = nil }
        if rule.isDraft && newValue != .doNothing
            && newValue != .customMenuItem && newValue != .customShortcut
            && newValue != .advancedKeyboard && newValue != .runShortcut
            && newValue != .runShellCommand && newValue != .runAppleScript {
            store.markRuleConfigured(rule.id)
        }
    }

    @ViewBuilder
    private var primaryActionRows: some View {
        Picker(L("Action", "动作"), selection: Binding(get: { rule.action }, set: selectAction)) {
            ForEach(Self.categorizedActions, id: \.0) { cat, actions in
                Section(GestureAction.localizedCategory(cat)) {
                    ForEach(actions, id: \.self) { action in
                        Label(action.localizedName, systemImage: action.iconName).tag(action)
                    }
                }
            }
        }

        if rule.action == .nativeZoom {
            Text(L("Attempts macOS native Window Zoom (via Window › Zoom or an explicit Zoom button; never enters fullscreen or manually writes window frames). Behavior varies by app; unsupported, minimized, or fullscreen windows safely do nothing.",
                   "尝试触发 macOS 原生窗口缩放（通过“窗口 › 缩放”菜单或专用缩放按钮，绝不切入全屏或手动改写窗口尺寸）。具体行为因应用而异，不支持、已最小化或已全屏的窗口将安全保持原状。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if rule.action == .customMenuItem {
            Picker(L("Target App", "目标应用"), selection: Binding<String?>(
                get: { rule.appFilter }, set: { rule.appFilter = $0 }
            )) {
                Text(L("Frontmost App", "当前前台应用")).tag(String?.none)
                Divider()
                ForEach(store.runningApps()) { app in
                    Text(app.name).tag(String?.some(app.bundleID))
                }
            }

            LabeledContent(L("Menu Item", "菜单项")) {
                HStack {
                    Text(rule.menuItemLabel ?? L("Not selected", "未选择"))
                        .foregroundStyle(rule.menuItemPath == nil ? .secondary : .primary)
                    Button(L("Choose…", "选择…")) { showMenuPicker = true }
                        .buttonStyle(.link)
                }
            }
            .sheet(isPresented: $showMenuPicker) {
                MenuItemPickerSheet(
                    bundleID: rule.appFilter,
                    targetLabel: store.menuItemTargetLabel(bundleID: rule.appFilter),
                    selectedPath: $rule.menuItemPath
                )
                .onDisappear { if rule.menuItemPath != nil { store.markRuleConfigured(rule.id) } }
            }
        }

        if rule.action == .openApp {
            LabeledContent(L("App", "应用")) {
                HStack {
                    Text(store.appLabel(for: rule.appPath))
                        .foregroundStyle(rule.appPath == nil ? .secondary : .primary)
                    Button(L("Choose…", "选择…")) { store.chooseApp(for: rule.id) }
                        .buttonStyle(.link)
                }
            }
        }

        if rule.action == .customShortcut {
            LabeledContent(L("Shortcut", "快捷键")) {
                VStack(alignment: .leading, spacing: 5) {
                    ShortcutRecorderView(shortcut: $rule.customShortcut)
                    Text(L("Records the key combination Glide sends when this gesture fires.", "录制手势触发时由 Glide 发送的键盘组合键。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: rule.customShortcut) {
                if rule.customShortcut?.isValid == true { store.markRuleConfigured(rule.id) }
            }
            .id(rule.id)
        }

        if rule.action == .advancedKeyboard {
            LabeledContent(L("Keyboard Steps", "按键序列")) {
                KeyboardSequenceEditor(steps: $rule.advancedKeyboard)
            }
        }

        if rule.action == .runShortcut {
            LabeledContent(L("Shortcut Name", "快捷指令名称")) {
                VStack(alignment: .leading, spacing: 5) {
                    TextField(L("Exact name from Shortcuts.app", "输入“快捷指令”App 中的准确名称"), text: Binding(
                        get: { rule.shortcutName ?? "" },
                        set: { rule.shortcutName = $0.isEmpty ? nil : $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if rule.shortcutName != nil { store.markRuleConfigured(rule.id) } }
                    Text(L("Runs the shortcut via Shortcuts.app when the gesture fires.", "触发手势时通过系统“快捷指令”运行。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: rule.shortcutName) {
                if !(rule.shortcutName ?? "").isEmpty { store.markRuleConfigured(rule.id) }
            }
            .id(rule.id)
        }

        if rule.action == .runShellCommand || rule.action == .runAppleScript {
            LabeledContent(rule.action == .runShellCommand ? L("Command", "命令") : L("Script", "脚本")) {
                VStack(alignment: .leading, spacing: 5) {
                    TextEditor(text: Binding(
                        get: { rule.script ?? "" },
                        set: { rule.script = $0.isEmpty ? nil : $0 }
                    ))
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 60, maxHeight: 120)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                    Text(rule.action == .runShellCommand
                         ? L("Runs with /bin/zsh -c in the background.", "在后台通过 /bin/zsh -c 执行。")
                         : L("Runs with osascript in the background.", "在后台通过 osascript 执行。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: rule.script) {
                if !(rule.script ?? "").isEmpty { store.markRuleConfigured(rule.id) }
            }
            .id(rule.id)
        }
    }

    @ViewBuilder
    private func phaseActionRow(
        label: String,
        action: Binding<GestureAction>,
        shortcut: Binding<KeyboardShortcut?>,
        keyboard: Binding<[KeyboardInputStep]>
    ) -> some View {
        Picker(label, selection: action) {
            ForEach(Self.continuousActions, id: \.0) { cat, actions in
                Section(GestureAction.localizedCategory(cat)) {
                    ForEach(actions, id: \.self) { a in
                        Label(a.localizedName, systemImage: a.iconName).tag(a)
                    }
                }
            }
        }
        if action.wrappedValue == .customShortcut {
            LabeledContent(L("\(label) Shortcut", "\(label)快捷键")) {
                ShortcutRecorderView(shortcut: shortcut)
                    .id(rule.id)
            }
        }
        if action.wrappedValue == .advancedKeyboard {
            LabeledContent(L("\(label) Keys", "\(label)按键序列")) {
                KeyboardSequenceEditor(steps: keyboard)
            }
        }
    }
}

// MARK: - Keyboard Sequence Editor

struct KeyboardSequenceEditor: View {
    @Binding var steps: [KeyboardInputStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if steps.isEmpty {
                Text(L("No keyboard input", "未添加按键步骤"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach($steps) { $step in
                    KeyboardStepRow(step: $step) {
                        steps.removeAll { $0.id == step.id }
                    }
                }
            }

            Button {
                steps.append(KeyboardInputStep())
            } label: {
                Label(L("Add Keyboard Step", "添加按键步骤"), systemImage: "plus")
            }
            .buttonStyle(.borderless)
        }
    }
}

struct KeyboardStepRow: View {
    @Binding var step: KeyboardInputStep
    let onDelete: () -> Void

    private var shortcutBinding: Binding<KeyboardShortcut?> {
        Binding(
            get: {
                KeyboardShortcut(
                    keyCode: step.keyCode,
                    command: step.event == .tap && step.command,
                    shift: step.event == .tap && step.shift,
                    control: step.event == .tap && step.control,
                    option: step.event == .tap && step.option
                )
            },
            set: { shortcut in
                guard let shortcut else { return }
                step.keyCode = shortcut.keyCode
                if step.event == .tap {
                    step.command = shortcut.command
                    step.shift = shortcut.shift
                    step.control = shortcut.control
                    step.option = shortcut.option
                } else {
                    step.command = false
                    step.shift = false
                    step.control = false
                    step.option = false
                }
            }
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            Picker("", selection: $step.event) {
                ForEach(KeyboardInputEvent.allCases, id: \.self) { event in
                    Text(event.label).tag(event)
                }
            }
            .frame(width: 92)

            ShortcutRecorderView(shortcut: shortcutBinding)

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
        }
        .font(.caption)
    }
}

// MARK: - Menu Item Picker

struct MenuItemPickerSheet: View {
    let bundleID: String?
    let targetLabel: String
    @Binding var selectedPath: [String]?
    @Environment(\.dismiss) private var dismiss

    @ViewState private var searchText = ""
    @ViewState private var options: [MenuItemOption] = []
    @ViewState private var failureReason: String?
    @ViewState private var didLoad = false

    private var filtered: [MenuItemOption] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return options }
        return options.filter { $0.displayTitle.lowercased().contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Choose Menu Item", "选择菜单项"))
                .font(.headline)

            Text(L("Target: \(targetLabel)", "目标应用：\(targetLabel)"))
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField(L("Search", "搜索"), text: $searchText)
                .textFieldStyle(.roundedBorder)

            if !didLoad {
                ProgressView(L("Loading menus…", "正在读取菜单…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if options.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(L("No Menu Items Found", "未找到菜单项"))
                        .font(.headline)
                    Text(failureReason ?? L("Open \(targetLabel) and try again.", "请先打开 \(targetLabel) 后重试。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 400)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filtered) { option in
                    Button {
                        selectedPath = option.path
                        dismiss()
                    } label: {
                        Text(option.displayTitle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Button(L("Refresh", "刷新")) { reload() }
                Spacer()
                Button(L("Cancel", "取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .frame(width: 520, height: 440)
        .onAppear { reload() }
    }

    private func reload() {
        didLoad = false
        failureReason = nil
        let bundle = bundleID
        Task {
            let result = await MenuItemCatalog.scanAsync(bundleID: bundle)
            options = result.options
            failureReason = result.failureReason
            didLoad = true
        }
    }
}


// Add an extension for icon names based on GestureAction.
extension GestureAction {
    var iconName: String {
        switch self {
        // App control
        case .quitApp:            return "power"
        case .forceQuitApp:       return "xmark.octagon"
        case .quitFrontmost:      return "stop.circle"
        case .hideApp:            return "eye.slash"
        case .hideOthers:         return "eye.slash.fill"
        case .openApp:            return "app"
        case .appSwitcherNext:    return "arrow.right.square"
        case .appSwitcherPrev:    return "arrow.left.square"
        case .switchAppNext:      return "chevron.right.circle"
        case .switchAppPrev:      return "chevron.left.circle"
        case .customMenuItem:     return "list.bullet.rectangle"
        case .customShortcut:     return "keyboard"
        case .advancedKeyboard:   return "keyboard.badge.ellipsis"
        case .runShortcut:        return "square.2.layers.3d"
        case .runShellCommand:    return "terminal"
        case .runAppleScript:     return "applescript"
        // Window management
        case .minimizeWindow:     return "minus.square"
        case .minimizeAllApps:    return "minus.square.fill"
        case .restoreMinimizedApps: return "square.stack"
        case .maximizeWindow:     return "plus.square"
        case .restoreWindow:      return "arrow.down.right.and.arrow.up.left"
        case .nativeZoom:         return "plus.rectangle"
        case .closeWindow:        return "xmark.square"
        case .enterFullscreen:    return "arrow.up.backward.and.arrow.down.forward"
        case .exitFullscreen:     return "arrow.down.right.and.arrow.up.left.square"
        case .toggleFullscreen:   return "arrow.up.left.and.arrow.down.right"
        case .cycleWindows:       return "rectangle.on.rectangle"
        case .snapLeft:           return "rectangle.lefthalf.inset.filled"
        case .snapRight:          return "rectangle.righthalf.inset.filled"
        case .snapTopLeft:        return "rectangle.leadingthird.inset.filled"
        case .snapTopRight:       return "rectangle.trailingthird.inset.filled"
        case .snapBottomLeft:     return "square.bottomthird.inset.filled"
        case .snapBottomRight:    return "square.leadingthird.inset.filled"
        case .centerWindow:       return "square.center.inset.filled"
        case .moveNextDisplay:    return "display.2"
        // Mission Control
        case .missionControl:     return "rectangle.3.group"
        case .appExpose:          return "uiwindow.split.2x1"
        case .showDesktop:        return "macwindow"
        case .launchpad:          return "square.grid.3x3"
        // Screenshots
        case .screenshotArea:           return "viewfinder"
        case .screenshotFull:           return "camera"
        case .screenshotAreaClipboard:  return "viewfinder.circle"
        case .screenshotFullClipboard:  return "camera.fill"
        case .screenshotToolbar:        return "camera.viewfinder"
        // Media & display
        case .playPause:      return "playpause"
        case .nextTrack:      return "forward.end"
        case .previousTrack:  return "backward.end"
        case .volumeUp:       return "speaker.wave.3"
        case .volumeDown:     return "speaker.wave.1"
        case .muteToggle:     return "speaker.slash"
        case .brightnessUp:   return "sun.max"
        case .brightnessDown: return "sun.min"
        // System
        case .spotlight:    return "magnifyingglass.circle"
        case .notifCenter:  return "bell"
        case .lockScreen:   return "lock"
        case .sleep:        return "moon"
        case .emptyTrash:   return "trash"
        case .openFinder:   return "folder"
        case .openDownloads: return "arrow.down.circle"
        // Other
        case .middleClick: return "computermouse"
        case .doNothing:    return "slash.circle"
        }
    }
}
extension GestureDirection {
    var iconName: String {
        switch self {
        case .tap: return "hand.tap"
        case .click: return "hand.point.up.left"
        case .forceClick: return "hand.point.up.left.fill"
        case .tapHold: return "hand.tap.fill"
        case .doubleTap: return "hand.tap"
        case .tipTapLeft: return "hand.point.left"
        case .tipTapRight: return "hand.point.right"
        case .circleClockwise: return "arrow.clockwise.circle"
        case .circleCounterclockwise: return "arrow.counterclockwise.circle"
        case .polyline: return "point.topleft.down.to.point.bottomright.curvepath"
        case .recorded: return "scribble"
        case .rotateLeft: return "rotate.left"
        case .rotateRight: return "rotate.right"
        case .pinch: return "arrow.down.right.and.arrow.up.left"
        case .spread: return "arrow.up.left.and.arrow.down.right"
        case .swipeLeftRight: return "arrow.left.and.right"
        case .swipeUpDown: return "arrow.up.and.down"
        case .swipeLeft: return "arrow.left"
        case .swipeRight: return "arrow.right"
        case .swipeUp: return "arrow.up"
        case .swipeDown: return "arrow.down"
        }
    }
}


/// Keep every edit a complete, bindable path. Changing the first axis rotates
/// the remaining legs with it, preserving the user's sequence of turns.
private struct StrokeEditor: View {
    @Binding var code: String

    private func choices(at index: Int) -> [String] {
        if index == 0 { return ["U", "R", "D", "L"] }
        let previous = Array(code)[index - 1]
        return "UD".contains(previous) ? ["L", "R"] : ["U", "D"]
    }

    private func select(_ letter: String, at index: Int) {
        var steps = Array(code)
        guard steps.indices.contains(index), let next = letter.first else { return }
        if index == 0 && "UD".contains(next) != "UD".contains(steps[0]) {
            let order = Array("URDL")
            if let old = order.firstIndex(of: steps[0]), let new = order.firstIndex(of: next) {
                steps = steps.map { order[((order.firstIndex(of: $0) ?? 0) + new - old + 4) % 4] }
            }
        }
        steps[index] = next
        code = String(steps)
    }

    var body: some View {
        LabeledContent(L("Path", "折线路径")) {
            HStack(spacing: 4) {
                ForEach(Array(code.enumerated()), id: \.offset) { index, step in
                    Menu {
                        ForEach(choices(at: index), id: \.self) { option in
                            Button(StrokePattern.arrows(option)) { select(option, at: index) }
                        }
                    } label: {
                        Text(StrokePattern.arrows(String(step))).font(.title3.weight(.medium))
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 38)
                    .accessibilityLabel(L("Segment \(index + 1)", "第 \(index + 1) 段"))
                    .accessibilityValue(StrokePattern.arrows(String(step)))
                }
                ControlGroup {
                    Button { code = String(code.dropLast()) } label: {
                        Label(L("Remove segment", "移除末段"), systemImage: "minus")
                    }.disabled(code.count <= StrokePattern.segmentCount.lowerBound)
                    Button { code += choices(at: code.count)[0] } label: {
                        Label(L("Add segment", "添加一段"), systemImage: "plus")
                    }.disabled(code.count >= StrokePattern.segmentCount.upperBound)
                }
                .labelStyle(.iconOnly)
                .fixedSize()
            }
        }
    }
}
