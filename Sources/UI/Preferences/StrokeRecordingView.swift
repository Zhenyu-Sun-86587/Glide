import SwiftUI

struct StrokeRecordingButton: View {
    @Binding var rule: GestureRule
    @ViewState private var presented = false
    @ViewState private var trySaved = false
    @ViewState private var saveFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    trySaved = false
                    presented = true
                } label: {
                    Label(rule.recordedStroke == nil ? L("Record Stroke…", "录制轨迹…") : L("Record Again…", "重新录制…"),
                          systemImage: "scribble")
                }
                if rule.recordedStroke != nil {
                    Button(L("Try Saved Stroke", "试画已保存轨迹")) {
                        trySaved = true
                        presented = true
                    }
                }
            }
            if saveFailed {
                Text(L("Could not write the configuration. Check the config folder.",
                       "配置写入失败，请检查配置目录。")).foregroundStyle(.red)
            } else if rule.recordedStroke != nil {
                Label(status, systemImage: rule.isActive ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(rule.isActive ? Color.secondary : Color.orange)
            }
        }
        .sheet(isPresented: $presented) {
            StrokeRecordingView(rule: rule, trySaved: trySaved) { stroke in
                var edited = rule
                edited.recordedStroke = stroke
                if edited.action != .doNothing { edited.isDraft = false }
                rule = edited
                saveFailed = !GlideConfigStore.shared.save()
            }
        }
    }

    private var status: String {
        if !rule.isEnabled { return L("Rule disabled. Enable it to use this stroke.", "规则已停用，请先启用。") }
        if !rule.isActive { return L("Stroke saved. Configure an action below to activate it.", "轨迹已保存，请在下方配置动作后再使用。") }
        var parts = [L("Active", "已启用"), rule.action.localizedName]
        if rule.modifierFilter != .any { parts.append(rule.modifierFilter.localizedName) }
        if rule.appFilter != nil { parts.append(L("App filter", "限定应用")) }
        if rule.windowStateFilter != .any { parts.append(rule.windowStateFilter.localizedName) }
        return parts.joined(separator: " · ")
    }
}

private struct StrokeRecordingView: View {
    let rule: GestureRule
    let trySaved: Bool
    private var fingers: Int { rule.fingers }
    let save: (RecordedStroke) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recorder = StrokeRecorder()

    var body: some View {
        VStack(spacing: 14) {
            Text(fingers == 1 ? L("One-finger stroke", "录制单指轨迹") : L("Two-finger stroke", "录制双指轨迹"))
                .font(.title2.bold())
            Text(fingers == 1
                 ? L("Draw a curve or a check mark in one stroke.", "在触控板上一笔画出曲线或对勾等形状。")
                 : L("Move both fingers together without twisting.", "两指一起移动，保持间距，避免旋转。"))
                .foregroundStyle(.secondary)
            surface
            Label(feedback, systemImage: recorder.sampling ? "record.circle" :
                    (recorder.verified && feedback == recorder.message ? "checkmark.circle.fill" : "info.circle"))
                .multilineTextAlignment(.center).frame(height: 40)
            Text(L("Glide actions pause during capture and testing. The pointer can still move.",
                   "采集和试画期间暂停 Glide 手势动作，系统指针仍可移动。"))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(L("Cancel", "取消")) { recorder.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Record Again", "重新录制")) { recorder.arm(fingers: fingers, test: false) }
                    .disabled(recorder.sampling)
                Button(L("Try It", "试画")) { recorder.arm(fingers: fingers, test: true) }
                    .disabled(recorder.sampling || recorder.template == nil)
                Button(L("Save Stroke", "保存轨迹")) {
                    if let stroke = recorder.template { save(stroke); dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(recorder.sampling || recorder.template == nil)
            }
        }
        .frame(width: 430).padding(24)
        .onAppear { recorder.arm(fingers: fingers, test: trySaved, saved: rule.recordedStroke) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            recorder.cancel()
        }
        .onDisappear { recorder.cancel() }
    }

    private var feedback: String {
        guard recorder.verified, let trace = recorder.attempted, let template = recorder.template else {
            return recorder.message
        }
        // Warn about competing bindings in the same scope without dispatching
        // actions or querying another app's accessibility tree from the sheet.
        let others = Settings.shared.rules.filter {
            $0.id != rule.id && $0.isActive && !$0.isKeyboardBinding && $0.fingers == fingers &&
            ($0.modifierFilter == .any || $0.modifierFilter == rule.modifierFilter) &&
            ($0.appFilter == nil || $0.appFilter == rule.appFilter) &&
            ($0.windowStateFilter == .any || $0.windowStateFilter == rule.windowStateFilter)
        }
        if let builtIn = recorder.builtIn, others.contains(where: { StrokePattern($0) == builtIn }) {
            return L("Shape matched, but a built-in gesture takes priority. Check its binding.",
                     "形状匹配，但已有内置手势优先。请检查对应的画圈或折线规则。")
        }
        let rivals = others.filter { $0.direction == .recorded }.compactMap(\.recordedStroke)
        if rivals.contains(template) || trace.closest(in: rivals + [template]) != template {
            return L("Another stroke is too similar. Use distinct modifiers or shapes.",
                     "另一条轨迹过于相似，请分配不同的修饰键或换个形状。")
        }
        if !rule.isEnabled { return L("Shape matched. The rule is disabled.", "形状匹配，规则已停用。") }
        if rule.action == .doNothing {
            return L("Shape matched. Save and choose an action below the recorder.",
                     "形状匹配，请保存轨迹并在下方选择动作。")
        }
        return recorder.message
    }

    private var surface: some View {
        let points = recorder.sampling ? recorder.preview : recorder.template?.points ?? []
        let live = recorder.sampling
        let ratio = CGFloat(recorder.scale)
        return Canvas { context, size in
            for x in stride(from: 15.0, to: size.width, by: 20) {
                for y in stride(from: 10.0, to: size.height, by: 20) {
                    context.fill(Path(ellipseIn: CGRect(x: x-1, y: y-1, width: 2, height: 2)),
                                 with: .color(.secondary.opacity(0.24)))
                }
            }
            let scale = live ? min(size.width - 18, (size.height - 18) / ratio) : size.height * 0.8
            let line = points.map { CGPoint(x: size.width / 2 + CGFloat($0.x) * scale,
                                           y: size.height / 2 - CGFloat($0.y) * scale) }
            guard let first = line.first, let last = line.last else { return }
            var path = Path()
            path.addLines(line)
            context.stroke(path, with: .color(.accentColor),
                           style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            context.stroke(Path(ellipseIn: CGRect(x: first.x-6, y: first.y-6, width: 12, height: 12)),
                           with: .color(.accentColor), lineWidth: 2)
            context.fill(Path(ellipseIn: CGRect(x: last.x-5, y: last.y-5, width: 10, height: 10)),
                         with: .color(.accentColor))
        }
        .frame(height: 260)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.secondary.opacity(0.25)))
        .accessibilityLabel(L("Stroke preview", "轨迹预览"))
    }
}
