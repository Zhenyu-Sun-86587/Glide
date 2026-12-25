import SwiftUI

struct StrokeRecordingButton: View {
    @Binding var rule: GestureRule
    @ViewState private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            Label(rule.recordedStroke == nil ? L("Record Stroke…", "录制轨迹…") : L("Record Again…", "重新录制…"),
                  systemImage: "scribble")
        }
        .sheet(isPresented: $presented) {
            StrokeRecordingView(fingers: rule.fingers) { stroke in
                rule.recordedStroke = stroke
            }
        }
    }
}

private struct StrokeRecordingView: View {
    let fingers: Int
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
            Label(recorder.message, systemImage: recorder.sampling ? "record.circle" :
                    (recorder.verified ? "checkmark.circle.fill" : "info.circle"))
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
                Button(L("Save", "保存")) {
                    if let stroke = recorder.template { save(stroke); dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(recorder.sampling || recorder.template == nil)
            }
        }
        .frame(width: 430).padding(24)
        .onAppear { recorder.arm(fingers: fingers, test: false) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            recorder.cancel()
        }
        .onDisappear { recorder.cancel() }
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
